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
import java.time.LocalDate
import java.time.ZoneId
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
        if (instances(context, AppWidgetManager.getInstance(context)).isEmpty()) {
            setRefresh(context, null)
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_REFRESH -> runAsync { refreshAll(context) }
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
        private const val REFRESH_REQUEST = 0
        private const val REFRESH_WINDOW_MS = 10 * 60 * 1_000L
        private val campusZone = ZoneId.of("Asia/Shanghai")
        private val renderedWeeks = mutableMapOf<Int, WeekRenderState>()
        private val providers = listOf(
            ScheduleWidgetProvider::class.java,
            TodayScheduleWidgetProvider::class.java,
            UpcomingScheduleWidgetProvider::class.java,
            TodoWidgetProvider::class.java,
        )

        private fun instances(context: Context, manager: AppWidgetManager): IntArray =
            providers.flatMap { manager.getAppWidgetIds(ComponentName(context, it)).asList() }.toIntArray()

        internal fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            redraw(context, manager, instances(context, manager))
        }

        private fun setRefresh(context: Context, next: Long?) {
            val intent = Intent(context, ScheduleWidgetProvider::class.java).setAction(ACTION_REFRESH)
            val alarm = context.getSystemService(AlarmManager::class.java)
            val pending = PendingIntent.getBroadcast(
                context, REFRESH_REQUEST, intent,
                PendingIntent.FLAG_IMMUTABLE or
                    if (next == null) PendingIntent.FLAG_NO_CREATE else PendingIntent.FLAG_UPDATE_CURRENT,
            ) ?: return
            if (next == null) alarm.cancel(pending)
            else alarm.setWindow(AlarmManager.RTC, next * 1_000, REFRESH_WINDOW_MS, pending)
        }

        private fun redraw(
            context: Context,
            manager: AppWidgetManager,
            ids: IntArray,
            step: Int? = null,
            options: Bundle? = null,
        ) {
            if (ids.isEmpty()) {
                setRefresh(context, null)
                return
            }
            val publication = WidgetStore.publication(context)
            val now = Instant.now().epochSecond
            val date = Instant.ofEpochSecond(now).atZone(campusZone).toLocalDate()
            ids.forEach { id ->
                val provider = manager.getAppWidgetInfo(id)?.provider ?: return@forEach
                val size = options ?: manager.getAppWidgetOptions(id)
                if (provider.className == ScheduleWidgetProvider::class.java.name) {
                    updateWeek(context, manager, publication, date, id, size, step)
                } else {
                    val views = renderResponsiveCard(context, provider.className, id, publication, now, size) ?: return@forEach
                    manager.updateAppWidget(id, views)
                }
            }
            val next = (publication as? WidgetPublication.Available)?.snapshot?.nextRefresh(now)
            setRefresh(context, next)
        }

        @Suppress("DEPRECATION") // RemoteViewsService 按需发送位图行。
        private fun updateWeek(
            context: Context,
            manager: AppWidgetManager,
            publication: WidgetPublication,
            date: LocalDate,
            id: Int,
            options: Bundle,
            step: Int?,
        ) {
            val available = publication as? WidgetPublication.Available
            val snapshot = available?.snapshot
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
            val state = WeekRenderState(
                snapshot?.owner?.takeIf { selected != null }, selected?.semester?.termCode, selected?.semester?.name,
                selected?.week, selected?.adjacent(-1) != null, selected?.adjacent(1) != null, currentEnabled,
                weekWidth(options, false), weekWidth(options, true), Configuration(context.resources.configuration),
                displayPublication == WidgetPublication.Missing,
            )
            val previous = renderedWeeks[id]
            if (previous == state && !resetScroll) return
            val differentWeek = previous?.week != null && state.week != null &&
                (previous.owner != state.owner || previous.term != state.term ||
                    previous.week.serialNumber != state.week.serialNumber)
            manager.updateAppWidget(id, renderWeeklyLayouts(
                context, displayPublication, selected, id, options, currentEnabled, resetScroll || differentWeek,
            ))
            if (Build.VERSION.SDK_INT < 35 && (previous == null || previous.owner != state.owner || previous.term != state.term ||
                previous.week != state.week || previous.portraitWidth != state.portraitWidth ||
                previous.landscapeWidth != state.landscapeWidth || previous.configuration != state.configuration)
            ) {
                manager.notifyAppWidgetViewDataChanged(id, R.id.widget_grid)
            }
            renderedWeeks[id] = state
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
): RemoteViews {
    val portraitWidth = weekWidth(options, false)
    val landscapeWidth = weekWidth(options, true)
    val twoLayouts = selected != null && portraitWidth != landscapeWidth
    val bitmapLimit = weekBitmapLimit(context) / if (twoLayouts) 2 else 1
    val portrait = renderWeek(context, id, publication, selected, portraitWidth, currentEnabled,
        resetScroll = resetScroll, bitmapLimit = bitmapLimit)
    if (!twoLayouts) return portrait
    val landscape = renderWeek(context, id, publication, selected, landscapeWidth, currentEnabled,
        landscape = true, resetScroll = resetScroll, bitmapLimit = bitmapLimit)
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
