package cn.edu.ubaa.ubaa_flutter.widgets

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.widget.RemoteViews
import cn.edu.ubaa.ubaa_flutter.R
import java.time.Instant
import java.time.ZonedDateTime
import java.util.concurrent.Executors
import org.json.JSONObject

open class ScheduleWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) = runAsync {
        redraw(context, manager, ids)
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        manager: AppWidgetManager,
        id: Int,
        options: Bundle,
    ) = runAsync { redraw(context, manager, intArrayOf(id), options = options) }

    override fun onDeleted(context: Context, ids: IntArray) = runAsync {
        if (javaClass == ScheduleWidgetProvider::class.java) {
            ids.forEach { renderedWeeks.remove(it) }
            runCatching { WidgetStore.remove(context, ids) }
        }
    }

    override fun onDisabled(context: Context) = runAsync {
        val manager = AppWidgetManager.getInstance(context)
        if (weekInstances(context, manager).isEmpty()) setRefresh(context, ACTION_TIMELINE, null)
        if (instances(context, manager).isEmpty()) setRefresh(context, ACTION_REFRESH, null)
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_REFRESH, Intent.ACTION_TIME_CHANGED -> runAsync { refreshAll(context) }
            ACTION_TIMELINE -> runAsync {
                refreshWeeks(
                    context, AppWidgetManager.getInstance(context), WidgetStore.publication(context),
                    Instant.now().atZone(widgetCampusZone),
                )
            }
            ACTION_WEEK -> {
                val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, -1)
                val step = intent.getIntExtra("step", Int.MAX_VALUE)
                if (id >= 0 && step in -1..1) runAsync {
                    redraw(context, AppWidgetManager.getInstance(context), intArrayOf(id), step)
                }
            }
            else -> super.onReceive(context, intent)
        }
    }

    private fun runAsync(action: () -> Unit) {
        val pending = goAsync()
        executor.execute {
            try {
                action()
            } finally {
                pending?.finish()
            }
        }
    }

    companion object {
        internal val executor = Executors.newSingleThreadExecutor()
        internal const val ACTION_WEEK = "cn.edu.ubaa.ubaa_flutter.widgets.WEEK"
        private const val ACTION_REFRESH = "cn.edu.ubaa.widget.REFRESH"
        private const val ACTION_TIMELINE = "cn.edu.ubaa.widget.TIMELINE"
        private const val REFRESH_REQUEST = 0
        private const val REFRESH_WINDOW_MS = 10 * 60 * 1_000L
        private val renderedWeeks = mutableMapOf<Int, WeekRenderState>()
        private val providers = listOf(
            ScheduleWidgetProvider::class.java,
            TodayScheduleWidgetProvider::class.java,
            UpcomingScheduleWidgetProvider::class.java,
            TodoWidgetProvider::class.java,
        )

        private fun instances(context: Context, manager: AppWidgetManager): IntArray =
            providers.flatMap { manager.getAppWidgetIds(ComponentName(context, it)).asList() }.toIntArray()

        private fun weekInstances(context: Context, manager: AppWidgetManager): IntArray =
            manager.getAppWidgetIds(ComponentName(context, ScheduleWidgetProvider::class.java))

        internal fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            redraw(context, manager, instances(context, manager))
        }

        private fun setRefresh(context: Context, action: String, next: Long?) {
            val intent = Intent(context, ScheduleWidgetProvider::class.java).setAction(action)
            val alarm = context.getSystemService(AlarmManager::class.java)
            val pending = PendingIntent.getBroadcast(
                context, REFRESH_REQUEST, intent,
                PendingIntent.FLAG_IMMUTABLE or
                    if (next == null) PendingIntent.FLAG_NO_CREATE else PendingIntent.FLAG_UPDATE_CURRENT,
            ) ?: return
            if (next == null) alarm.cancel(pending)
            else if (action == ACTION_TIMELINE) alarm.set(AlarmManager.RTC, next * 1_000, pending)
            else alarm.setWindow(AlarmManager.RTC, next * 1_000, REFRESH_WINDOW_MS, pending)
        }

        private fun refreshWeeks(
            context: Context,
            manager: AppWidgetManager,
            publication: WidgetPublication,
            now: ZonedDateTime,
            changedIds: IntArray = intArrayOf(),
            step: Int? = null,
            options: Bundle? = null,
        ) {
            val next = weekInstances(context, manager).map { id ->
                val targeted = id in changedIds
                val size = options?.takeIf { targeted } ?: manager.getAppWidgetOptions(id)
                updateWeek(context, manager, publication, now, id, size, step?.takeIf { targeted })
            }.filterNotNull().minOrNull()
            setRefresh(context, ACTION_TIMELINE, next)
        }

        private fun redraw(
            context: Context,
            manager: AppWidgetManager,
            ids: IntArray,
            step: Int? = null,
            options: Bundle? = null,
        ) {
            if (ids.isEmpty()) {
                setRefresh(context, ACTION_REFRESH, null)
                setRefresh(context, ACTION_TIMELINE, null)
                return
            }
            val publication = WidgetStore.publication(context)
            val now = Instant.now().atZone(widgetCampusZone)
            refreshWeeks(context, manager, publication, now, ids, step, options)
            ids.forEach { id ->
                val provider = manager.getAppWidgetInfo(id)?.provider ?: return@forEach
                if (provider.className == ScheduleWidgetProvider::class.java.name) return@forEach
                val size = options ?: manager.getAppWidgetOptions(id)
                val views = renderResponsiveCard(context, provider.className, id, publication, now.toEpochSecond(), size)
                    ?: return@forEach
                manager.updateAppWidget(id, views)
            }
            val next = (publication as? WidgetPublication.Available)?.snapshot?.nextRefresh(now.toEpochSecond())
            setRefresh(context, ACTION_REFRESH, next)
        }

        @Suppress("DEPRECATION") // RemoteViewsService 按需发送位图行。
        private fun updateWeek(
            context: Context,
            manager: AppWidgetManager,
            publication: WidgetPublication,
            now: ZonedDateTime,
            id: Int,
            options: Bundle,
            step: Int?,
        ): Long? {
            val available = publication as? WidgetPublication.Available
            val snapshot = available?.snapshot
            val date = now.toLocalDate()
            val anchor = date.minusDays(date.dayOfWeek.value - 1L).toString()
            val choice = available?.choices?.optJSONObject(id.toString())
            val saved = choice?.takeIf { it.optString("anchor") == anchor }
            val base = selectSavedScheduleWeek(
                snapshot?.semesters.orEmpty(), date, saved?.optString("term"), saved?.optInt("week"),
            )
            val destination = when (step) {
                0 -> base?.containing(date)
                -1 -> base?.adjacent(-1)
                1 -> base?.adjacent(1)
                else -> null
            }
            var selected = base?.let { if (destination == null) it else it.copy(week = destination) }
            var displayPublication = publication
            if (selected != null && snapshot != null && (
                    saved?.optString("term") != selected.semester.termCode ||
                        saved?.optInt("week") != selected.week.serialNumber)
            ) {
                val selection = selected
                val write = runCatching {
                    WidgetStore.select(context, id, snapshot.owner, anchor, selection.semester.termCode, selection.week.serialNumber)
                }
                if (write.isFailure) {
                    displayPublication = WidgetPublication.Unreadable
                    selected = null
                }
            }
            val currentEnabled = selected?.containing(date) != null
            val resetScroll = step != null && destination != null
            val timeline = selected?.week?.timeline(now)
            val state = WeekRenderState(
                snapshot?.owner?.takeIf { selected != null }, selected?.semester?.termCode, selected?.semester?.name,
                selected?.week, selected?.adjacent(-1) != null, selected?.adjacent(1) != null, currentEnabled,
                weekWidth(options, false), weekWidth(options, true), Configuration(context.resources.configuration),
                displayPublication == WidgetPublication.Missing, timeline?.marker,
            )
            val previous = renderedWeeks[id]
            if (previous == state && !resetScroll) return timeline?.nextRefresh
            val differentWeek = previous?.week != null && state.week != null &&
                (previous.owner != state.owner || previous.term != state.term ||
                    previous.week.serialNumber != state.week.serialNumber)
            if (Build.VERSION.SDK_INT >= 35 || resetScroll || previous?.copy(marker = state.marker) != state) {
                manager.updateAppWidget(id, renderWeeklyLayouts(
                    context, displayPublication, selected, id, options, currentEnabled, resetScroll || differentWeek,
                    state.marker,
                ))
            }
            if (Build.VERSION.SDK_INT < 35 && (previous == null || previous.owner != state.owner || previous.term != state.term ||
                previous.week != state.week || previous.portraitWidth != state.portraitWidth ||
                previous.landscapeWidth != state.landscapeWidth || previous.configuration != state.configuration ||
                previous.marker != state.marker)
            ) {
                manager.notifyAppWidgetViewDataChanged(id, R.id.widget_grid)
            }
            renderedWeeks[id] = state
            return timeline?.nextRefresh
        }

        private data class WeekRenderState(
            val owner: String?,
            val term: String?,
            val semester: String?,
            val week: WidgetWeek?,
            val hasPrevious: Boolean,
            val hasNext: Boolean,
            val hasCurrent: Boolean,
            val portraitWidth: Int,
            val landscapeWidth: Int,
            val configuration: Configuration,
            val missing: Boolean,
            val marker: WeekTimeMarker?,
        )
    }
}

internal fun renderResponsiveCard(
    context: Context, provider: String, id: Int, publication: WidgetPublication, now: Long, options: Bundle,
    sdkInt: Int = Build.VERSION.SDK_INT,
): RemoteViews? {
    fun responsive(small: SizeF, large: SizeF, byWidth: Boolean = false, render: (Boolean) -> RemoteViews): RemoteViews {
        if (sdkInt >= 31) return RemoteViews(mapOf(small to render(true), large to render(false)))
        val minWidth = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, small.width.toInt())
        val maxWidth = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, minWidth)
        val maxHeight = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, large.height.toInt())
        val minHeight = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, maxHeight)
        fun layout(width: Int, height: Int) = render(if (byWidth) width < large.width else height < large.height)
        return RemoteViews(layout(maxWidth, minHeight), layout(minWidth, maxHeight))
    }

    return when (provider) {
        TodayScheduleWidgetProvider::class.java.name -> responsive(
            SizeF(110f, 110f), SizeF(110f, 140f),
        ) { compact -> renderUpNext(context, id, publication, now, compact) }
        UpcomingScheduleWidgetProvider::class.java.name -> responsive(
            SizeF(250f, 110f), SizeF(250f, 160f),
        ) { compact -> renderToday(context, id, publication, now, if (compact) 2 else 3) }
        TodoWidgetProvider::class.java.name -> responsive(
            SizeF(110f, 80f), SizeF(250f, 80f), byWidth = true,
        ) { small -> renderTodo(context, id, publication, now, small) }
        else -> null
    }
}

internal fun renderWeeklyLayouts(
    context: Context, publication: WidgetPublication, selected: SelectedWeek?, id: Int, options: Bundle,
    currentEnabled: Boolean = false, resetScroll: Boolean = false,
    marker: WeekTimeMarker? = null,
): RemoteViews {
    val portraitWidth = weekWidth(options, false)
    val landscapeWidth = weekWidth(options, true)
    val twoLayouts = selected != null && portraitWidth != landscapeWidth
    val bitmapLimit = weekBitmapLimit(context) / if (twoLayouts) 2 else 1
    val portrait = renderWeek(context, id, publication, selected, portraitWidth, currentEnabled,
        resetScroll = resetScroll, bitmapLimit = bitmapLimit, marker = marker)
    if (!twoLayouts) return portrait
    val landscape = renderWeek(context, id, publication, selected, landscapeWidth, currentEnabled,
        landscape = true, resetScroll = resetScroll, bitmapLimit = bitmapLimit, marker = marker)
    return RemoteViews(landscape, portrait)
}

internal sealed interface WidgetPublication {
    data object Missing : WidgetPublication
    data object Unreadable : WidgetPublication
    data class Available(val snapshot: WidgetSnapshot, val choices: JSONObject? = null) : WidgetPublication
}

class TodayScheduleWidgetProvider : ScheduleWidgetProvider()
class UpcomingScheduleWidgetProvider : ScheduleWidgetProvider()
class TodoWidgetProvider : ScheduleWidgetProvider()
