package cn.edu.ubaa.ubaa_flutter.widgets

import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WeekTimelineTest {
    private val week = WidgetWeek(
        1, "第一周", "2026-11-16", "2026-11-22", emptyList(),
        listOf(WidgetTime(6, "14:00", "14:45"), WidgetTime(1, "8:00", "08:40"), WidgetTime(2, "08:50", "09:30")),
    )

    private fun timeline(utc: String, selected: WidgetWeek = week) =
        selected.timeline(Instant.parse(utc).atZone(widgetCampusZone))

    @Test
    fun interpolatesByCampusMinuteInSortedRows() {
        val start = timeline("2026-11-16T00:00:00Z")
        val middle = timeline("2026-11-16T00:20:59Z")
        assertEquals(WeekTimeMarker(1, 0f), start.marker)
        assertEquals(WeekTimeMarker(1, 0.5f), middle.marker)
        assertEquals(Instant.parse("2026-11-16T00:21:00Z").epochSecond, middle.nextRefresh)
    }

    @Test
    fun holdsAtTheNextRowDuringBreaks() {
        val end = timeline("2026-11-16T00:40:00Z")
        val breakTime = timeline("2026-11-16T00:47:00Z")
        assertEquals(WeekTimeMarker(1, 1f), end.marker)
        assertEquals(end.marker, breakTime.marker)
        assertEquals(Instant.parse("2026-11-16T00:51:00Z").epochSecond, breakTime.nextRefresh)
        val lunch = timeline("2026-11-16T04:00:00Z")
        assertEquals(WeekTimeMarker(1, 2f), lunch.marker)
        assertEquals(Instant.parse("2026-11-16T06:01:00Z").epochSecond, lunch.nextRefresh)
    }

    @Test
    fun appearsAtFirstStartAndDisappearsAfterLastEndMinute() {
        val before = timeline("2026-11-15T23:59:59Z")
        assertNull(before.marker)
        assertEquals(Instant.parse("2026-11-16T00:00:00Z").epochSecond, before.nextRefresh)
        val end = timeline("2026-11-16T06:45:59Z")
        assertEquals(WeekTimeMarker(1, 3f), end.marker)
        assertEquals(Instant.parse("2026-11-16T06:46:00Z").epochSecond, end.nextRefresh)
        val after = timeline("2026-11-16T06:46:00Z")
        assertNull(after.marker)
        assertEquals(Instant.parse("2026-11-16T16:00:00Z").epochSecond, after.nextRefresh)
    }

    @Test
    fun showsOnlyOnTheSelectedWeeksCampusDates() {
        assertNull(timeline("2026-11-09T00:20:00Z").marker)
        assertEquals(WeekTimeMarker(7, 0.5f), timeline("2026-11-22T00:20:00Z").marker)
        val following = timeline("2026-11-22T16:00:00Z")
        assertNull(following.marker)
        assertEquals(Instant.parse("2026-11-23T16:00:00Z").epochSecond, following.nextRefresh)
    }

    @Test
    fun untimedExtraRowsDoNotExtendTheTimeLine() {
        val extra = week.copy(times = week.times + WidgetTime(7, "15:00", null))
        assertEquals(WeekTimeMarker(1, 3f), timeline("2026-11-16T06:45:00Z", extra).marker)
        assertNull(timeline("2026-11-16T07:00:00Z", extra).marker)
    }
}
