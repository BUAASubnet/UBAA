package cn.edu.ubaa.ubaa_flutter.widgets

// 绘制结构来自冻结 UBAA 旧版，MIT 许可。

import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.util.TypedValue
import androidx.core.graphics.ColorUtils
import cn.edu.ubaa.ubaa_flutter.R
import java.time.LocalDate
import kotlin.math.ceil
import kotlin.math.roundToInt
import kotlin.math.sqrt

internal const val WEEK_BITMAP_PIXEL_LIMIT = 1_500_000
internal const val WEEK_HEADER_PIXEL_LIMIT = 80_000
internal const val WEEK_ROW_PIXEL_LIMIT = 160_000

private val weekdays = listOf("一", "二", "三", "四", "五", "六", "日")

/** 表头与每节切片使用相同的实际像素坐标。 */
internal class WeekGrid(context: Context, widthDp: Int) {
    private val resources = context.resources
    private val density = resources.displayMetrics.density
    private val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
        Configuration.UI_MODE_NIGHT_YES
    private val width = ((widthDp * density).roundToInt() -
        2 * resources.getDimensionPixelSize(R.dimen.widget_week_padding)).coerceAtLeast(8)
    private val gap = density
    private val axis = textPaint(10f, context.getColor(R.color.widget_ink)).apply {
        textAlign = Paint.Align.CENTER
    }
    private val courseText = textPaint(
        11f, if (dark) Color.rgb(245, 247, 250) else Color.rgb(31, 41, 56),
    )
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val left = (axis.measureText("00:00") + 6 * gap).coerceAtMost(width / 3f)
    private val column = (width - left) / 7f
    private val lineHeight = ceil(axis.fontSpacing)
    internal val rowHeight = ceil(maxOf(52 * density, 3 * lineHeight + 4 * gap)).toInt()

    private fun textPaint(sp: Float, ink: Int) = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = ink
        textSize = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, resources.displayMetrics)
    }

    private fun image(height: Int, pixelLimit: Int, sampleHeight: Boolean = false, draw: (Canvas) -> Unit): Bitmap {
        val reduction = sqrt(pixelLimit / (width.toDouble() * height)).coerceAtMost(1.0)
        val outputHeight = if (sampleHeight) (height * reduction).toInt().coerceAtLeast(1) else height
        val sampleWidth = minOf(width, pixelLimit / outputHeight).coerceAtLeast(1)
        val outputWidth = if (sampleHeight) minOf(sampleWidth, (width * reduction).toInt().coerceAtLeast(1)) else sampleWidth
        val bitmap = Bitmap.createBitmap(outputWidth, outputHeight, Bitmap.Config.ARGB_8888)
        bitmap.density = Bitmap.DENSITY_NONE
        val canvas = Canvas(bitmap)
        canvas.scale(bitmap.width.toFloat() / width, bitmap.height.toFloat() / height)
        draw(canvas)
        return bitmap
    }

    private fun labels(canvas: Canvas, values: List<String>, x: Float, top: Float) {
        values.forEachIndexed { index, value ->
            canvas.drawText(value, x, top - axis.ascent() + index * lineHeight, axis)
        }
    }

    fun header(week: WidgetWeek, pixelLimit: Int = WEEK_HEADER_PIXEL_LIMIT): Bitmap {
        val monday = LocalDate.parse(week.startDate)
        val dates = weekdays.indices.map { monday.plusDays(it.toLong()) }
        val fullDates = dates.map { "${it.monthValue}/${it.dayOfMonth}" }
        val compact = fullDates.any { axis.measureText(it) > column - gap }
        val months = if (dates.last().month == monday.month) "${monday.monthValue}月"
            else "${monday.monthValue}/${dates.last().monthValue}"
        val height = ceil(2 * lineHeight + 3 * gap).toInt()
        return image(height, pixelLimit) { canvas ->
            labels(canvas, if (compact) listOf("时间", months) else listOf("时间"), left / 2f, gap)
            dates.forEachIndexed { day, date ->
                val dayLabel = "周${weekdays[day]}".let {
                    if (axis.measureText(it) <= column - gap) it else weekdays[day]
                }
                val dateLabel = if (compact) date.dayOfMonth.toString() else fullDates[day]
                labels(canvas, listOf(dayLabel, dateLabel), left + (day + 0.5f) * column, gap)
            }
        }
    }

    inner class Rows(week: WidgetWeek, private val marker: WeekTimeMarker? = null) {
        private val times = week.times.sortedBy { it.section }
        private val courses = List(times.size) { mutableListOf<CourseCard>() }
        val count: Int get() = times.size
        val height: Int get() = rowHeight

        init {
            week.arrangedList.filter { (it.dayOfWeek ?: 0) in 1..7 }.groupBy { it.dayOfWeek!! }.forEach { (day, items) ->
                val spans = items.map(::span).sortedBy { it.first }
                var index = 0
                while (index < spans.size) {
                    val lanes = mutableListOf<Int>()
                    val placed = mutableListOf<Pair<Span, Int>>()
                    var groupEnd = spans[index].last
                    while (index < spans.size && spans[index].first <= groupEnd) {
                        val span = spans[index++]
                        val available = lanes.indexOfFirst { it < span.first }
                        val lane = if (available < 0) lanes.size.also { lanes.add(span.last) } else available
                        lanes[lane] = span.last
                        groupEnd = maxOf(groupEnd, span.last)
                        placed.add(span to lane)
                    }
                    val laneWidth = column / lanes.size
                    placed.forEach { (span, lane) ->
                        val x = left + (day - 1) * column + lane * laneWidth
                        val inset = minOf(gap, laneWidth / 6f)
                        val rect = RectF(
                            x + inset, span.first * rowHeight + gap,
                            x + laneWidth - inset, (span.last + 1) * rowHeight - gap,
                        )
                        val card = CourseCard(span.course, rect)
                        for (row in span.first..span.last) courses[row].add(card)
                    }
                }
            }
        }

        private fun span(course: WidgetCourse): Span {
            val first = course.beginSection ?: course.beginTime?.let { begin ->
                times.firstOrNull { it.start?.trimStart('0') == begin.trimStart('0') }?.section
            } ?: times.first().section
            val last = course.endSection ?: course.endTime?.let { end ->
                times.lastOrNull { it.end?.trimStart('0') == end.trimStart('0') }?.section
            } ?: first
            val from = times.indexOfFirst { it.section >= first }.let { if (it < 0) times.lastIndex else it }
            val to = times.indexOfLast { it.section <= last }.coerceAtLeast(from)
            return Span(course, from, to)
        }

        fun section(position: Int): Int = times[position].section

        fun description(position: Int): String {
            val slot = times[position]
            return buildString {
                append("第${slot.section}节 ${slot.start ?: "--:--"} 至 ${slot.end ?: "--:--"}")
                courses[position].forEach { card ->
                    if (length >= 1024) return@buildString
                    val course = card.course
                    append("；周${weekdays[course.dayOfWeek!! - 1]} ${course.courseName.take(120)}")
                    course.placeName?.let { append(" ${it.take(80)}") }
                }
            }
        }

        fun bitmap(position: Int, collectionPixelLimit: Int? = null): Bitmap {
            val slot = times[position]
            return image(rowHeight, collectionPixelLimit ?: WEEK_ROW_PIXEL_LIMIT, sampleHeight = collectionPixelLimit != null) { canvas ->
                labels(canvas, listOf("第${slot.section}节", slot.start ?: "--:--", slot.end ?: "--:--"),
                    left / 2f, (rowHeight - 3 * lineHeight) / 2f)
                canvas.translate(0f, -position.toFloat() * rowHeight)
                courses[position].forEach { card ->
                    val rect = card.rect
                    fill.color = card.tint
                    canvas.drawRoundRect(rect, 4 * gap, 4 * gap, fill)
                    canvas.save()
                    canvas.clipRect(rect)
                    canvas.translate(rect.left + gap, rect.top + gap)
                    card.label.draw(canvas)
                    canvas.restore()
                }
                marker?.let { drawTimeMarker(canvas, position, it) }
            }
        }

        private fun drawTimeMarker(canvas: Canvas, position: Int, marker: WeekTimeMarker) {
            val radius = minOf(3 * gap, column / 6)
            // Adjacent bitmaps clip their own part of the same marker at a row boundary.
            val y = (marker.rowOffset * rowHeight).coerceIn(radius, count * rowHeight - radius)
            if (y + radius <= position * rowHeight || y - radius >= (position + 1) * rowHeight) return
            val x = left + (marker.day - 1) * column
            val halfStroke = minOf(gap, radius)
            fill.color = if (dark) Color.rgb(255, 180, 171) else Color.rgb(186, 26, 26)
            canvas.drawRect(x + radius, y - halfStroke, x + column, y + halfStroke, fill)
            canvas.drawCircle(x + radius, y, radius, fill)
        }
    }

    private data class Span(val course: WidgetCourse, val first: Int, val last: Int)

    private inner class CourseCard(val course: WidgetCourse, val rect: RectF) {
        val tint = courseTint(course.courseName, dark)
        val label: StaticLayout by lazy {
            val label = listOfNotNull(course.courseName, course.beginTime, course.placeName)
                .filter { it.isNotBlank() }.joinToString("\n")
            val lines = ((rect.height() - 2 * gap) / courseText.fontSpacing).toInt().coerceAtLeast(1)
            val width = (rect.width() - 2 * gap).toInt().coerceAtLeast(1)
            StaticLayout.Builder.obtain(label, 0, label.length, courseText, width)
                .setAlignment(Layout.Alignment.ALIGN_CENTER)
                .setIncludePad(false)
                .setMaxLines(lines)
                .setEllipsize(TextUtils.TruncateAt.END)
                .build()
        }
    }
}

private val courseHues = floatArrayOf(
    210f, 25f, 155f, 285f, 55f, 335f, 185f, 95f, 255f, 5f,
    130f, 310f, 235f, 75f, 175f, 45f, 270f, 355f, 115f, 195f,
)

private fun courseTint(name: String, dark: Boolean): Int {
    val seed = name.trim().codePoints().reduce(0) { result, scalar -> (result * 31 + scalar) and Int.MAX_VALUE }
    val hue = courseHues[seed % courseHues.size]
    return ColorUtils.HSLToColor(if (dark) floatArrayOf(hue, 0.42f, 0.30f) else floatArrayOf(hue, 0.62f, 0.82f))
}
