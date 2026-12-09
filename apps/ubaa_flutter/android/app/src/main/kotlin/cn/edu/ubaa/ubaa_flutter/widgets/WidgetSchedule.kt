package cn.edu.ubaa.ubaa_flutter.widgets

import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import org.json.JSONObject

internal data class WidgetCourse(
    val courseName: String,
    val dayOfWeek: Int?,
    val beginSection: Int?,
    val endSection: Int?,
    val beginTime: String?,
    val endTime: String?,
    val placeName: String?,
    val weeksAndTeachers: String? = null,
)

internal data class WidgetTime(val section: Int, val start: String?, val end: String?)

internal data class WidgetWeek(
    val serialNumber: Int,
    val name: String,
    val startDate: String,
    val endDate: String,
    val arrangedList: List<WidgetCourse>,
    val times: List<WidgetTime>,
    val launchLink: String? = null,
)

internal val widgetCampusZone = ZoneId.of("Asia/Shanghai")

internal data class WeekTimeMarker(val day: Int, val rowOffset: Float)

internal data class WeekTimeline(val marker: WeekTimeMarker?, val nextRefresh: Long)

internal fun WidgetWeek.timeline(now: ZonedDateTime): WeekTimeline {
    val today = now.toLocalDate()
    val day = today.dayOfWeek.value
    val midnight = today.atStartOfDay(widgetCampusZone)
    val overnight = WeekTimeline(null, midnight.plusDays(1).toEpochSecond())
    if (today.toString() !in startDate..endDate) return overnight

    val minute = now.hour * 60 + now.minute
    var afterFirst = false
    for ((index, time) in times.sortedBy { it.section }.withIndex()) {
        val start = minutes(time.start) ?: continue
        val end = minutes(time.end)?.takeIf { it > start } ?: continue
        if (minute < start) {
            val marker = if (afterFirst) WeekTimeMarker(day, index.toFloat()) else null
            // At the next bell the marker is still at the row's top.
            val next = start + if (marker == null) 0 else 1
            return WeekTimeline(marker, midnight.plusMinutes(next.toLong()).toEpochSecond())
        }
        if (minute <= end) {
            val offset = index + (minute - start).toFloat() / (end - start)
            return WeekTimeline(WeekTimeMarker(day, offset), midnight.plusMinutes(minute + 1L).toEpochSecond())
        }
        afterFirst = true
    }
    return overnight
}

private val widgetTimePattern = Regex("^([0-9]{1,2}):([0-9]{2})(?::[0-9]{2})?$")

private fun minutes(value: String?): Int? {
    val match = widgetTimePattern.matchEntire(value ?: return null) ?: return null
    val hour = match.groupValues[1].toInt()
    val minute = match.groupValues[2].toInt()
    return if (hour in 0..23 && minute in 0..59) hour * 60 + minute else null
}

internal data class WidgetSemester(
    val termCode: String,
    val updatedAt: String,
    val weeks: List<WidgetWeek>,
    val name: String = termCode,
)

internal data class WidgetSnapshot(
    val owner: String,
    val semesters: List<WidgetSemester>,
    val horizonEnd: Long? = null,
    val upNext: List<UpNextSegment>? = null,
    val today: List<TodaySegment>? = null,
    val todo: List<TodoSegment>? = null,
) {
    fun <Segment : CardSegment> segment(table: List<Segment>?, now: Long): Segment? =
        if (horizonEnd == null || now >= horizonEnd) null
        else table?.lastOrNull { it.from <= now } ?: table?.firstOrNull()

    fun nextRefresh(now: Long): Long? {
        val end = horizonEnd?.takeIf { it > now } ?: return null
        return listOfNotNull(
            upNext?.firstOrNull { it.from > now }?.from,
            today?.firstOrNull { it.from > now }?.from,
            todo?.firstOrNull { it.from > now }?.from,
            end,
        ).minOrNull()
    }
}

internal data class SelectedWeek(val semester: WidgetSemester, val week: WidgetWeek) {
    fun adjacent(step: Int): WidgetWeek? {
        val start = LocalDate.parse(week.startDate).plusWeeks(step.toLong()).toString()
        return semester.weeks.firstOrNull {
            it.serialNumber == week.serialNumber + step && it.startDate == start
        }
    }

    fun containing(date: LocalDate): WidgetWeek? =
        semester.weeks.firstOrNull { date.toString() in it.startDate..it.endDate }
}

internal fun parseWidgetSnapshot(raw: JSONObject): WidgetSnapshot {
    val version = raw.opt("version")
    require(version == 1 || version == 2)
    val owner = raw.getString("owner")
    require(owner.isNotBlank() && owner.length <= 128)
    val terms = raw.getJSONArray("semesters")
    require(terms.length() <= 32)
    val semesters =
        (0 until terms.length()).map { i ->
            val term = terms.getJSONObject(i)
            val termCode = term.getString("term")
            require(termCode.isNotBlank() && termCode.length <= 128)
            val weeks = term.getJSONArray("weeks")
            require(weeks.length() in 1..80)
            val rows =
                (0 until weeks.length())
                    .map { j ->
                        val week = weeks.getJSONObject(j)
                        val number = week.getInt("number")
                        val start = LocalDate.parse(week.getString("start"))
                        val end = LocalDate.parse(week.getString("end"))
                        require(
                            number > 0 && start.dayOfWeek.value == 1 && start.plusDays(6) == end
                        )
                        val courses = week.getJSONArray("courses")
                        require(courses.length() <= 512)
                        val classes =
                            (0 until courses.length()).map { k ->
                                val c = courses.getJSONObject(k)
                                val day = c.getInt("day")
                                require(day in 1..7)
                                val begin = c.optionalInt("begin")
                                val finish = c.optionalInt("end")
                                require(begin == null || begin in 1..32)
                                require(finish == null || finish in (begin ?: 1)..32)
                                WidgetCourse(
                                    c.getString("name").also { require(it.length <= 2048) },
                                    day,
                                    begin,
                                    finish,
                                    c.optionalString("startTime"),
                                    c.optionalString("endTime"),
                                    c.optionalString("place"),
                                    c.optionalString("weeksAndTeachers"),
                                )
                            }
                        val times = week.getJSONArray("times")
                        require(times.length() in 1..32)
                        val slots =
                            (0 until times.length()).map { k ->
                                val t = times.getJSONObject(k)
                                WidgetTime(
                                    t.getInt("section").also { require(it in 1..32) },
                                    t.optionalString("start"),
                                    t.optionalString("end"),
                                )
                            }
                        require(slots.map { it.section }.distinct().size == slots.size)
                        WidgetWeek(
                            number,
                            week.getString("name"),
                            start.toString(),
                            end.toString(),
                            classes,
                            slots,
                            (week.opt("link") as? String)?.takeIf {
                                it.length <= 4096 && it.startsWith(WIDGET_LINK_PREFIX)
                            },
                        )
                    }
                    .sortedBy { it.serialNumber }
            require(rows.map { it.serialNumber }.distinct().size == rows.size)
            WidgetSemester(
                termCode,
                term.getString("updatedAt"),
                rows,
                term.optionalString("name") ?: termCode,
            )
        }
    require(semesters.map { it.termCode }.distinct().size == semesters.size)
    val horizon = if (version == 2) raw.epochSeconds("horizonEnd") else null
    return WidgetSnapshot(
        owner, semesters, horizon,
        raw.cardTable("upNext", horizon, ::parseUpNext),
        raw.cardTable("today", horizon, ::parseToday),
        raw.cardTable("todo", horizon, ::parseTodo),
    )
}

private fun JSONObject.optionalInt(key: String): Int? = if (isNull(key)) null else getInt(key)

private fun JSONObject.optionalString(key: String): String? =
    if (isNull(key)) null else getString(key).also { require(it.length <= 2048) }

/** 与冻结旧版同序：指定学期、本日覆盖的最新学期、起始日期最新学期。 */
internal fun selectSavedScheduleWeek(
    semesters: List<WidgetSemester>,
    today: LocalDate,
    term: String? = null,
    number: Int? = null,
): SelectedWeek? {
    val date = today.toString()
    val available = semesters.filter { it.weeks.isNotEmpty() }
    val semester =
        available.firstOrNull { it.termCode == term }
            ?: available
                .filter { it.weeks.any { w -> date in w.startDate..w.endDate } }
                .maxByOrNull { it.weeks.minOf { w -> w.startDate } }
            ?: available.maxByOrNull { it.weeks.minOf { w -> w.startDate } }
            ?: return null
    val weeks = semester.weeks.sortedBy { it.serialNumber }
    val week =
        weeks.firstOrNull { semester.termCode == term && it.serialNumber == number }
            ?: weeks.firstOrNull { date in it.startDate..it.endDate }
            ?: if (date < weeks.first().startDate) weeks.first() else weeks.last()
    return SelectedWeek(semester, week)
}
