package cn.edu.ubaa.ubaa_flutter.widgets

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.TypedValue
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import cn.edu.ubaa.ubaa_flutter.R
import java.time.Instant

internal fun weekWidth(options: Bundle, landscape: Boolean): Int {
    val portrait = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).takeIf { it > 0 } ?: 250
    return if (landscape) options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH)
        .takeIf { it > 0 } ?: portrait else portrait
}

internal fun weekRowsIntent(context: Context, id: Int, landscape: Boolean): Intent =
    Intent(context, ScheduleWeekService::class.java)
        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
        .setData(Uri.Builder().scheme("ubaa-widget").authority("week-rows")
            .appendPath(id.toString()).appendPath(if (landscape) "landscape" else "portrait").build())

internal fun renderWeekRow(
    context: Context, rows: WeekGrid.Rows, position: Int, link: String, collectionPixelLimit: Int? = null,
): RemoteViews =
    RemoteViews(context.packageName, R.layout.schedule_week_row).apply {
        val bitmap = rows.bitmap(position, collectionPixelLimit)
        setImageViewBitmap(R.id.widget_week_row, bitmap)
        if (Build.VERSION.SDK_INT >= 31 && collectionPixelLimit != null) {
            setViewLayoutHeight(R.id.widget_week_row, rows.height.toFloat(), TypedValue.COMPLEX_UNIT_PX)
        }
        setContentDescription(R.id.widget_week_row, rows.description(position))
        setOnClickFillInIntent(R.id.widget_week_row, Intent().putExtra(WIDGET_LINK, link))
    }

// 延续 UBAA2 按节次提供 RemoteViews 的结构，课程几何共享，位图只在取行时生成。
class ScheduleWeekService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = WeekFactory(intent)

    private data class WeekRows(val rows: WeekGrid.Rows, val link: String, val accountGeneration: Any)

    private inner class WeekFactory(intent: Intent) : RemoteViewsFactory {
        private val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        private val data = intent.data
        private var current: WeekRows? = null

        override fun onCreate() = Unit

        override fun onDataSetChanged() {
            current = null
            val generation = WidgetStore.accountGeneration
            val context = this@ScheduleWeekService
            val available = WidgetStore.publication(context) as? WidgetPublication.Available ?: return
            val snapshot = available.snapshot
            val choice = available.choices?.optJSONObject(id.toString()) ?: return
            val term = snapshot.semesters.firstOrNull { it.termCode == choice.optString("term") } ?: return
            val week = term.weeks.firstOrNull { it.serialNumber == choice.optInt("week") } ?: return
            val options = AppWidgetManager.getInstance(context).getAppWidgetOptions(id)
            val marker = week.timeline(Instant.now().atZone(widgetCampusZone)).marker
            current = WeekRows(
                WeekGrid(context, weekWidth(options, data?.lastPathSegment == "landscape")).Rows(week, marker),
                weekWidgetLink(snapshot.owner, term.termCode, week),
                generation,
            )
        }

        override fun onDestroy() {
            current = null
        }

        private fun activeRows(): WeekRows? {
            val selected = current
            if (selected?.accountGeneration === WidgetStore.accountGeneration) return selected
            current = null
            return null
        }

        override fun getCount(): Int = activeRows()?.rows?.count ?: 0

        override fun getViewAt(position: Int): RemoteViews? {
            val selected = activeRows() ?: return null
            if (position !in 0 until selected.rows.count) return null
            val row = renderWeekRow(this@ScheduleWeekService, selected.rows, position, selected.link)
            // 注销或切号可能与 Launcher 取行同时发生。
            return row.takeIf { activeRows() === selected }
        }

        override fun getLoadingView(): RemoteViews? = null
        override fun getViewTypeCount(): Int = 1
        override fun getItemId(position: Int): Long = activeRows()?.rows?.takeIf { position in 0 until it.count }
            ?.section(position)?.toLong() ?: -1
        override fun hasStableIds(): Boolean = true
    }
}
