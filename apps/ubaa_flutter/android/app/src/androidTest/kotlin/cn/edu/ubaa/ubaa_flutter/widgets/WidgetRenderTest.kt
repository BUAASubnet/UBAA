package cn.edu.ubaa.ubaa_flutter.widgets

import android.app.PendingIntent
import android.appwidget.AppWidgetHostView
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.drawable.BitmapDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcel
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.ListView
import android.widget.RemoteViews
import android.widget.TextView
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.AndroidJUnit4
import cn.edu.ubaa.ubaa_flutter.MainActivity
import cn.edu.ubaa.ubaa_flutter.R
import java.io.File
import java.time.Instant
import java.time.LocalDate
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class WidgetRenderTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val target = instrumentation.targetContext
    private val date = LocalDate.of(2026, 11, 16)

    private data class Scenario(val name: String, val now: Long, val publication: WidgetPublication)

    private data class Layout(
        val component: String,
        val name: String,
        val width: Int,
        val height: Int,
        val render: (Context, Scenario) -> RemoteViews,
    )

    private fun fixture() = instrumentation.context.assets.open("snapshot_v2.json")
        .bufferedReader().use { JSONObject(it.readText()) }

    private fun context(dark: Boolean, fontScale: Float = 1f): Context {
        val config = Configuration(target.resources.configuration)
        config.uiMode = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
            if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        config.fontScale = fontScale
        return target.createConfigurationContext(config)
    }

    private fun inflate(context: Context, views: RemoteViews, width: Int, height: Int): FrameLayout {
        val frame = if (Build.VERSION.SDK_INT >= 35) AppWidgetHostView(context) else FrameLayout(context)
        frame.addView(views.apply(context, frame), FrameLayout.LayoutParams(-1, -1))
        layoutFrame(frame, width, height)
        return frame
    }

    private fun layoutFrame(frame: FrameLayout, width: Int, height: Int) {
        val density = frame.resources.displayMetrics.density
        val widthPx = (width * density).roundToInt()
        val heightPx = (height * density).roundToInt()
        frame.measure(
            View.MeasureSpec.makeMeasureSpec(widthPx, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(heightPx, View.MeasureSpec.EXACTLY),
        )
        frame.layout(0, 0, widthPx, heightPx)
    }

    private fun visibleLabels(view: View): List<String> = when {
        view.visibility != View.VISIBLE -> emptyList()
        view is TextView -> {
            assertFalse(view.includeFontPadding)
            listOf(view.text.toString())
        }
        view is ViewGroup -> (0 until view.childCount).flatMap { visibleLabels(view.getChildAt(it)) }
        else -> emptyList()
    }

    private fun orientationContext(orientation: Int, fontScale: Float = 1f): Context = target.createConfigurationContext(
        Configuration(target.resources.configuration).apply {
            this.orientation = orientation
            this.fontScale = fontScale
        },
    )

    @Test
    fun 四乘二周课表只在表头下方滚动() {
        val context = context(false)
        val snapshot = parseWidgetSnapshot(fixture())
        val selected = selectSavedScheduleWeek(snapshot.semesters, date)!!
        val week = selected.week.copy(times = selected.week.times + (3..14).map { WidgetTime(it, "21:30", "22:15") })
        val grid = WeekGrid(context, 250)
        val rows = grid.Rows(week)
        val publication = WidgetPublication.Available(snapshot)
        val displayed = selected.copy(week = week)
        val frame = inflate(context, renderWeek(context, 42, publication, displayed, 250), 250, 110)
        val list = frame.findViewById<ListView>(R.id.widget_grid)
        val header = frame.findViewById<View>(R.id.widget_week_dates)
        val title = frame.findViewById<View>(R.id.widget_title)
        val headerTop = header.top
        assertEquals(0, list.dividerHeight)
        assertTrue(list.height > 0)
        assertTrue(title.bottom <= headerTop)
        assertEquals(header.bottom, frame.findViewById<View>(R.id.widget_week_body).top + list.top)
        val link = weekWidgetLink(snapshot.owner, selected.semester.termCode, week)
        if (Build.VERSION.SDK_INT < 35) fillWeekRows(list, rows, link)
        layoutFrame(frame, 250, 110)
        assertEquals(0, list.firstVisiblePosition)
        assertTrue(list.canScrollVertically(1))
        list.setSelection(13)
        layoutFrame(frame, 250, 110)
        assertEquals(13, list.lastVisiblePosition)
        val last = list.getChildAt(list.childCount - 1).findViewById<View>(R.id.widget_week_row)
        assertEquals("第14节 21:30 至 22:15", last.contentDescription)
        assertEquals(grid.rowHeight, last.height)
        assertEquals(header.width, last.width)
        assertEquals(headerTop, header.top)

        renderWeek(context, 42, publication, displayed, 250, resetScroll = true).reapply(context, frame.getChildAt(0))
        val reset = frame.findViewById<ListView>(R.id.widget_grid)
        assertNotSame(list, reset)
        if (Build.VERSION.SDK_INT < 35) fillWeekRows(reset, rows, link)
        layoutFrame(frame, 250, 110)
        assertEquals(0, reset.firstVisiblePosition)
        assertEquals(0, reset.getChildAt(0).top)

        reset.setSelection(13)
        layoutFrame(frame, 250, 110)
        assertEquals(13, reset.lastVisiblePosition)
        renderWeek(context, 42, WidgetPublication.Missing, null, 250).reapply(context, frame.getChildAt(0))
        val signedOut = frame.findViewById<ListView>(R.id.widget_grid)
        assertNotSame(reset, signedOut)
        assertEquals(View.GONE, signedOut.visibility)
        assertEquals(0, signedOut.adapter?.count ?: 0)

        renderWeek(context, 42, publication, displayed, 250).reapply(context, frame.getChildAt(0))
        val restored = frame.findViewById<ListView>(R.id.widget_grid)
        assertEquals(View.VISIBLE, restored.visibility)
        if (Build.VERSION.SDK_INT < 35) fillWeekRows(restored, rows, link)
        layoutFrame(frame, 250, 110)
        assertEquals(0, restored.firstVisiblePosition)
        assertEquals(0, restored.getChildAt(0).top)
        assertEquals(rows.description(0), restored.getChildAt(0).findViewById<View>(R.id.widget_week_row).contentDescription)
    }

    private fun fillWeekRows(list: ListView, rows: WeekGrid.Rows, link: String) {
        list.adapter = object : BaseAdapter() {
            override fun getCount(): Int = rows.count
            override fun getItem(position: Int): Int = rows.section(position)
            override fun getItemId(position: Int): Long = getItem(position).toLong()
            override fun hasStableIds(): Boolean = true
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View =
                renderWeekRow(parent.context, rows, position, link).apply(parent.context, parent)
        }
    }

    @Test
    fun 当前时间线跨节边界连续且最后一节结束时仍可见() {
        val week = WidgetWeek(
            1, "第一周", date.toString(), date.plusDays(6).toString(), emptyList(),
            listOf(WidgetTime(1, "08:00", "08:45"), WidgetTime(2, "08:50", "09:35"), WidgetTime(3, "14:00", "14:45")),
        )
        val grid = WeekGrid(context(false), 250)
        fun rows(utc: String) = grid.Rows(week, week.timeline(Instant.parse(utc).atZone(widgetCampusZone)).marker)
        val red = Color.rgb(186, 26, 26)
        val lunch = rows("2026-11-18T04:00:00Z")
        val before = lunch.bitmap(1)
        val after = lunch.bitmap(2)
        val seam = (0 until before.width).filter { x ->
            before.getPixel(x, before.height - 1) == red && after.getPixel(x, 0) == red
        }
        assertTrue(seam.isNotEmpty())
        assertTrue(seam.all { it in before.width * 2 / 7 until before.width * 5 / 7 })
        assertTrue(lunch.bitmap(0).sameAs(grid.Rows(week).bitmap(0)))

        val end = rows("2026-11-18T06:45:00Z").bitmap(2)
        assertTrue((0 until end.width).any { x ->
            (end.height * 3 / 4 until end.height).any { y -> end.getPixel(x, y) == red }
        })
        assertTrue(rows("2026-11-18T06:46:00Z").bitmap(2).sameAs(grid.Rows(week).bitmap(2)))
    }

    @Test
    fun 横竖周课表分别限制表头和每节位图尺寸() {
        val portrait = orientationContext(Configuration.ORIENTATION_PORTRAIT)
        val landscape = orientationContext(Configuration.ORIENTATION_LANDSCAPE)
        val snapshot = parseWidgetSnapshot(fixture())
        val selected = selectSavedScheduleWeek(snapshot.semesters, date)!!
        val options = Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 640)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 900)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 1000)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 400)
        }
        val views = renderWeeklyLayouts(portrait, WidgetPublication.Available(snapshot), selected, 42, options)
        for ((context, width) in listOf(portrait to 640, landscape to 1000)) {
            val header = views.apply(context, FrameLayout(context)).findViewById<ImageView>(R.id.widget_week_dates)
            assertEquals(ImageView.ScaleType.FIT_XY, header.scaleType)
            val bitmap = (header.drawable as BitmapDrawable).bitmap
            val limit = if (Build.VERSION.SDK_INT >= 35) minOf(WEEK_HEADER_PIXEL_LIMIT, weekBitmapLimit(portrait) / 8)
                else WEEK_HEADER_PIXEL_LIMIT
            val expected = WeekGrid(context, width).header(selected.week, limit)
            assertTrue(expected.sameAs(bitmap))
            assertTrue(bitmap.width * bitmap.height <= WEEK_HEADER_PIXEL_LIMIT)
            val rows = WeekGrid(context, width).Rows(selected.week)
            val row = rows.bitmap(0)
            assertTrue(row.width * row.height <= WEEK_ROW_PIXEL_LIMIT)
        }
    }

    @Test
    fun 新版集合在两种字号和横竖布局都传输完整三十二节() {
        if (Build.VERSION.SDK_INT < 35) return
        val snapshot = parseWidgetSnapshot(fixture())
        val selected = selectSavedScheduleWeek(snapshot.semesters, date)!!
        val times = (1..32).map { WidgetTime(it, "08:00", "08:45") }
        val displayed = selected.copy(week = selected.week.copy(times = times))
        val publication = WidgetPublication.Available(snapshot)
        val options = Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 250)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 500)
        }
        for (fontScale in listOf(1f, 2f)) {
            val portrait = orientationContext(Configuration.ORIENTATION_PORTRAIT, fontScale)
            val landscape = orientationContext(Configuration.ORIENTATION_LANDSCAPE, fontScale)
            val views = renderWeeklyLayouts(portrait, publication, displayed, 42, options)
            val parcel = Parcel.obtain()
            val copy = try {
                views.writeToParcel(parcel, 0)
                assertTrue(parcel.dataSize() < 512 * 1024)
                parcel.setDataPosition(0)
                RemoteViews.CREATOR.createFromParcel(parcel)
            } finally {
                parcel.recycle()
            }
            var pixels = 0
            for ((context, width) in listOf(portrait to 250, landscape to 500)) {
                val frame = inflate(context, copy, width, 152)
                val header = frame.findViewById<ImageView>(R.id.widget_week_dates)
                (header.drawable as BitmapDrawable).bitmap.let { pixels += it.width * it.height }
                val list = frame.findViewById<ListView>(R.id.widget_grid)
                assertEquals(32, list.adapter.count)
                assertTrue(list.height > 0)
                for (position in 0 until list.adapter.count) {
                    val row = list.adapter.getView(position, null, list).findViewById<ImageView>(R.id.widget_week_row)
                    val bitmap = (row.drawable as BitmapDrawable).bitmap
                    pixels += bitmap.width * bitmap.height
                }
                list.setSelection(31)
                layoutFrame(frame, width, 152)
                val last = list.getChildAt(list.childCount - 1).findViewById<View>(R.id.widget_week_row)
                assertEquals("第32节 08:00 至 08:45", last.contentDescription)
                assertEquals(WeekGrid(context, width).rowHeight, last.height)
            }
            assertTrue(pixels <= weekBitmapLimit(portrait))
        }
    }

    @Test
    fun 周次点击带上账户学期并兼容旧快照() {
        val raw = fixture()
        val snapshot = parseWidgetSnapshot(raw)
        val selected = selectSavedScheduleWeek(snapshot.semesters, date)!!
        val term = "测试学期 & A"
        val link = weekWidgetLink(snapshot.owner, term, selected.week)
        val uri = Uri.parse(link)
        assertEquals(setOf("owner", "target", "term", "week"), uri.queryParameterNames)
        assertEquals(snapshot.owner, uri.getQueryParameter("owner"))
        assertEquals("schedule", uri.getQueryParameter("target"))
        assertEquals(term, uri.getQueryParameter("term"))
        assertEquals(selected.week.serialNumber.toString(), uri.getQueryParameter("week"))

        val projected = raw.getJSONArray("semesters").getJSONObject(0).getJSONArray("weeks").getJSONObject(0)
        val publishedLink = weekWidgetLink(snapshot.owner, selected.semester.termCode, selected.week)
        projected.put("link", publishedLink)
        val updated = parseWidgetSnapshot(raw).semesters.single().weeks.single()
        assertEquals(publishedLink, updated.launchLink)
        assertEquals(publishedLink, weekWidgetLink(snapshot.owner, selected.semester.termCode, updated))

        val click = weekRowOpenIntent(target, 42)
        assertNotEquals(click.data, weekRowOpenIntent(target, 43).data)
        val adapter = weekRowsIntent(target, 42, landscape = false)
        assertNotEquals(adapter.data, weekRowsIntent(target, 43, landscape = false).data)
        assertNotEquals(adapter.data, weekRowsIntent(target, 42, landscape = true).data)
        assertNull(adapter.data?.query)
        val service = target.packageManager.getServiceInfo(requireNotNull(adapter.component), 0)
        assertFalse(service.exported)
        assertEquals("android.permission.BIND_REMOTEVIEWS", service.permission)
        assertFalse(click.hasExtra(WIDGET_LINK))
        click.fillIn(Intent().putExtra(WIDGET_LINK, publishedLink), 0)
        assertEquals(ComponentName(target, MainActivity::class.java), click.component)
        val inbox = AppLaunchInbox.apply { awaitTake() }
        assertNull(inbox.receive(click))
        assertEquals(publishedLink, inbox.take())
    }

    @Test
    fun 待办大小布局同时生成时各行请求码唯一() {
        val snapshot = parseWidgetSnapshot(fixture())
        val first = snapshot.todo!!.first()
        val rows = List(3) { index -> first.mediumRows.first().copy(link = "${WIDGET_LINK_PREFIX}row=$index") }
        val publication = WidgetPublication.Available(snapshot.copy(todo = listOf(first.copy(mediumRows = rows))))
        val id = 4362
        fun pending(slot: Int) = PendingIntent.getActivity(
            target, id * 16 + slot, widgetOpenIntent(target, null),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE,
        )
        try {
            renderTodo(target, id, publication, first.from, true)
            renderTodo(target, id, publication, first.from, false)
            val clicks = (0..4).map(::pending)
            assertTrue(clicks.all { it != null })
            assertEquals(5, clicks.toSet().size)
        } finally {
            (0..4).forEach { pending(it)?.cancel() }
        }
    }

    @Test
    fun 无关启动不清空待处理链接且两类入口共用通道() {
        val inbox = AppLaunchInbox.apply { awaitTake() }
        val first = "${WIDGET_LINK_PREFIX}target=home"
        val second = "${WIDGET_LINK_PREFIX}target=today"
        val linked = widgetOpenIntent(target, first)
        assertNull(inbox.receive(linked))
        assertFalse(linked.hasExtra(WIDGET_LINK))
        val noLink = widgetOpenIntent(target, null)
        assertEquals(WIDGET_OPEN, noLink.action)
        assertFalse(noLink.hasExtra(WIDGET_LINK))
        assertNull(inbox.receive(noLink))
        assertEquals(first, inbox.take())
        inbox.awaitTake()
        inbox.receive(widgetOpenIntent(target, first))
        inbox.receive(widgetOpenIntent(target, second))
        inbox.receive(Intent(Intent.ACTION_MAIN))
        assertEquals(second, inbox.take())
        assertEquals(first, inbox.receive(widgetOpenIntent(target, first)))
        val link = "ubaa://open?target=mail"
        assertEquals(link, inbox.receive(Intent(Intent.ACTION_VIEW, Uri.parse(link))))
        assertEquals(link, inbox.receive(Intent().putExtra(APP_LAUNCH_LINK, link)))
    }

    @Test
    fun 旧版旋转按横竖各自尺寸选档并重算剩余项() {
        val portrait = orientationContext(Configuration.ORIENTATION_PORTRAIT)
        val landscape = orientationContext(Configuration.ORIENTATION_LANDSCAPE)
        val snapshot = parseWidgetSnapshot(fixture())
        val publication = WidgetPublication.Available(snapshot)
        val options = Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 170)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 170)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 360)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 120)
        }
        val now = snapshot.upNext!!.first { it.primary?.ongoing == true }.from
        fun labels(provider: Class<*>): Pair<List<String>, List<String>> {
            val views = renderResponsiveCard(portrait, provider.name, 43, publication, now, options, 30)!!
            return visibleLabels(inflate(landscape, views, 360, 120)) to visibleLabels(inflate(portrait, views, 170, 170))
        }
        val (todayLandscape, todayPortrait) = labels(UpcomingScheduleWidgetProvider::class.java)
        assertTrue("还有 2 项" in todayLandscape)
        assertFalse("研讨室预约" in todayLandscape)
        assertTrue("还有 1 项" in todayPortrait)
        assertTrue("研讨室预约" in todayPortrait)
        val (nextLandscape, nextPortrait) = labels(TodayScheduleWidgetProvider::class.java)
        assertFalse("进行中" in nextLandscape)
        assertTrue("进行中" in nextPortrait)
        val todo = renderResponsiveCard(portrait, TodoWidgetProvider::class.java.name, 44, publication, now, options, 30)!!
        assertNotNull(todo.apply(landscape, FrameLayout(landscape)).findViewById<View>(R.id.widget_slot_1))
        assertNull(todo.apply(portrait, FrameLayout(portrait)).findViewById<View>(R.id.widget_slot_1))
    }

    @Test
    fun 今天头行仅在两段都存在时显示分隔符() {
        val snapshot = parseWidgetSnapshot(fixture())
        val first = snapshot.today!!.first()
        val context = context(false)
        fun header(rowCount: Int, due: String?): Pair<String?, String?> {
            val segment = first.copy(rows = first.rows.take(rowCount), dueLine = due)
            val publication = WidgetPublication.Available(snapshot.copy(today = listOf(segment)))
            val card = inflate(context, renderToday(context, 45, publication, first.from, 3), 360, 170)
            fun visibleText(id: Int) = card.findViewById<TextView>(id).takeIf { it.visibility == View.VISIBLE }?.text?.toString()
            return visibleText(R.id.widget_more) to visibleText(R.id.widget_due)
        }
        val due = "今天 1 项截止"
        assertEquals("还有 1 项" to " · $due", header(4, due))
        assertEquals("还有 1 项" to null, header(4, null))
        assertEquals(null to due, header(3, due))
        assertEquals(null to null, header(3, null))
    }

    @Test
    fun 清单尺寸预览和应用入口符合组件定义() {
        val providers = AppWidgetManager.getInstance(target).getInstalledProvidersForPackage(target.packageName, null)
            .associateBy { it.provider.className }
        val expected = listOf(
            Triple(TodayScheduleWidgetProvider::class.java, "接下来", 2 to 2),
            Triple(UpcomingScheduleWidgetProvider::class.java, "今天", 4 to 2),
            Triple(TodoWidgetProvider::class.java, "待办", 2 to 2),
            Triple(ScheduleWidgetProvider::class.java, "周课表", 4 to 2),
        )
        assertEquals(expected.size, providers.size)
        expected.forEach { (receiver, label, cells) ->
            val info = providers.getValue(receiver.name)
            val packageManager = target.packageManager
            assertFalse(packageManager.getReceiverInfo(info.provider, 0).exported)
            assertEquals(label, info.loadLabel(packageManager))
            assertEquals(1_800_000, info.updatePeriodMillis)
            if (Build.VERSION.SDK_INT >= 31) {
                assertEquals(cells, info.targetCellWidth to info.targetCellHeight)
                assertTrue(info.previewLayout != 0)
                assertFalse(info.loadDescription(target).isNullOrEmpty())
            }
        }
        val activity = ComponentName(target, MainActivity::class.java)
        val link = "ubaa://widget/open?owner=synthetic&target=home"
        val intent = widgetOpenIntent(target, link)
        assertEquals(activity, intent.component)
        assertEquals(WIDGET_OPEN, intent.action)
        assertNull(intent.data)
        assertEquals(link, intent.getStringExtra(WIDGET_LINK))
        assertFalse(widgetOpenIntent(target, null).hasExtra(WIDGET_LINK))
        assertEquals(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP, intent.flags)
    }

    @Test
    fun 四种组件各档布局的浅深色渲染() {
        val snapshot = parseWidgetSnapshot(fixture())
        val available = WidgetPublication.Available(snapshot)
        val first = snapshot.upNext!!.first().from
        val partialRaw = fixture()
        partialRaw.getJSONArray("upNext").getJSONObject(0)
            .put("state", "partial").put("message", "部分课表未载入").put("primary", JSONObject.NULL)
        partialRaw.getJSONArray("today").getJSONObject(0)
            .put("state", "partial").put("message", "部分课表未载入").put("rows", JSONArray())
            .put("dayLabel", JSONObject.NULL)
        val noDataRaw = fixture()
        noDataRaw.getJSONArray("todo").getJSONObject(snapshot.todo!!.lastIndex)
            .put("state", "noData").put("message", "打开 UBAA 载入待办")
        val scenarios = listOf(
            Scenario("ongoing", 1794787200, available),
            Scenario("between_classes", 1794792900, available),
            Scenario("tomorrow", 1794834000, available),
            Scenario("exam_secondary", 1794844800, available),
            Scenario("partial", first, WidgetPublication.Available(parseWidgetSnapshot(partialRaw))),
            Scenario("term_end", 1794931200, available),
            Scenario("empty_a", first, WidgetPublication.Missing),
            Scenario("empty_b", first, WidgetPublication.Unreadable),
            Scenario("todo_exam", first, available),
            Scenario("todo_empty", snapshot.todo.last().from, available),
            Scenario("todo_no_data", snapshot.todo.last().from, WidgetPublication.Available(parseWidgetSnapshot(noDataRaw))),
            Scenario("stale", 1794832200, available),
        )
        val layouts = listOf(
            Layout("up_next", "compact", 170, 170) { context, state -> renderUpNext(context, 1, state.publication, state.now, true) },
            Layout("up_next", "full", 170, 170) { context, state -> renderUpNext(context, 1, state.publication, state.now, false) },
            Layout("today", "two_rows", 360, 170) { context, state -> renderToday(context, 2, state.publication, state.now, 2) },
            Layout("today", "three_rows", 360, 170) { context, state -> renderToday(context, 2, state.publication, state.now, 3) },
            Layout("todo", "small", 170, 170) { context, state -> renderTodo(context, 3, state.publication, state.now, true) },
            Layout("todo", "medium", 360, 170) { context, state -> renderTodo(context, 3, state.publication, state.now, false) },
            Layout("week", "grid", 360, 160) { context, state ->
                val selected = (state.publication as? WidgetPublication.Available)
                    ?.let { selectSavedScheduleWeek(it.snapshot.semesters, date) }
                renderWeek(context, 4, state.publication, selected, 360, currentEnabled = selected?.containing(date) != null)
            },
        )
        val output = File(requireNotNull(target.getExternalFilesDir(null)), "widget_renders").apply { mkdirs() }
        for (dark in listOf(false, true)) {
            val context = context(dark)
            for (layout in layouts) {
                for (scenario in scenarios) {
                    val file = File(output, "${layout.component}_${layout.name}_${scenario.name}_${if (dark) "dark" else "light"}.png")
                    val frame = inflate(context, layout.render(context, scenario), layout.width, layout.height)
                    if (layout.component == "week" && scenario.publication is WidgetPublication.Available) {
                        val snapshot = scenario.publication.snapshot
                        val selected = selectSavedScheduleWeek(snapshot.semesters, date)!!
                        fillWeekRows(frame.findViewById(R.id.widget_grid), WeekGrid(context, layout.width).Rows(selected.week),
                            weekWidgetLink(snapshot.owner, selected.semester.termCode, selected.week))
                        layoutFrame(frame, layout.width, layout.height)
                    }
                    val labels = visibleLabels(frame)
                    assertTrue(file.name, labels.isNotEmpty())
                    assertScenario(layout, scenario, labels)
                    val bitmap = Bitmap.createBitmap(frame.width, frame.height, Bitmap.Config.ARGB_8888)
                    frame.draw(Canvas(bitmap))
                    assertEquals(context.getColor(R.color.widget_canvas), bitmap.getPixel(10, frame.height / 2))
                    file.outputStream().use { assertTrue(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                    bitmap.recycle()
                }
            }
        }
    }

    private fun assertScenario(layout: Layout, scenario: Scenario, labels: List<String>) {
        when (scenario.name) {
            "empty_a" -> assertTrue(if (layout.component == "todo") "打开 UBAA 载入待办" in labels
                else "还没有课表" in labels && "打开 UBAA 载入课表" in labels)
            "empty_b" -> {
                assertTrue("打开 UBAA 更新" in labels)
                assertEquals(layout.component != "todo", "需要更新" in labels)
            }
            "partial" -> if (layout.component in listOf("up_next", "today")) {
                assertTrue("部分课表未载入" in labels && "打开 UBAA 更新" in labels)
            }
            "term_end" -> if (layout.component in listOf("up_next", "today")) {
                assertTrue("本学期课程已结束" in labels)
                assertFalse("打开 UBAA 更新" in labels)
            }
            "ongoing" -> if (layout.component == "up_next") {
                assertTrue("至 9:35" in labels)
                assertEquals(layout.name == "full", "进行中" in labels)
            }
            "between_classes" -> if (layout.component == "up_next") assertTrue("10:10" in labels)
            "tomorrow" -> if (layout.component == "today") assertEquals("明天", labels.first())
            "exam_secondary" -> if (layout.component == "up_next") {
                assertEquals(layout.name == "full", labels.any { it.contains("今天有考试") })
            }
            "todo_exam" -> when (layout.component) {
                "todo" -> assertTrue("合成考试" in labels)
                "today" -> assertTrue((if (layout.name == "two_rows") "还有 2 项" else "还有 1 项") in labels)
            }
            "todo_empty", "todo_no_data", "stale" -> if (layout.component == "todo") {
                assertTrue(labels.any { it.contains("截至 ") })
                if (scenario.name == "todo_empty") assertTrue("近期没有待办" in labels)
                if (scenario.name == "todo_no_data") assertTrue("打开 UBAA 载入待办" in labels)
            }
        }
    }

    @Test
    fun 缺表和过期仅降级对应卡面() {
        val context = context(false)
        val snapshot = parseWidgetSnapshot(fixture())
        val missingTables = WidgetPublication.Available(snapshot.copy(upNext = null, today = null, todo = null))
        val available = WidgetPublication.Available(snapshot)
        val end = snapshot.horizonEnd!!
        for ((publication, now) in listOf(available to end, missingTables to end - 1)) {
            val upNext = inflate(context, renderUpNext(context, 1, publication, now, false), 170, 170)
            val today = inflate(context, renderToday(context, 2, publication, now, 3), 360, 170)
            val todo = inflate(context, renderTodo(context, 3, publication, now, true), 170, 170)
            assertEquals(listOf("需要更新", "打开 UBAA 更新"), visibleLabels(upNext))
            assertEquals(listOf("今天", "需要更新", "打开 UBAA 更新"), visibleLabels(today))
            assertEquals(listOf("待办", "打开 UBAA 更新"), visibleLabels(todo))
        }
    }

    @Test
    fun 跨节和重叠课程连续绘制并适配深色和大字号() {
        val context = context(false)
        val snapshot = parseWidgetSnapshot(fixture())
        val selected = selectSavedScheduleWeek(snapshot.semesters, date)!!
        val original = selected.week.arrangedList.single()
        val overlap = original.copy(courseName = "重叠课程", beginSection = 2, endSection = 2)
        val data = selected.week.copy(arrangedList = listOf(original, overlap))
        val light = WeekGrid(context, 360)
        val rows = light.Rows(data)
        val first = rows.bitmap(0)
        val second = rows.bitmap(1)
        assertTrue(rows.description(1).contains(original.courseName))
        assertTrue(rows.description(1).contains(overlap.courseName))
        assertTrue((0 until first.width).any { x ->
            val end = first.getPixel(x, first.height - 1)
            end != 0 && end == second.getPixel(x, 0)
        })
        val dark = WeekGrid(context(true), 360).Rows(data).bitmap(0)
        assertFalse(first.sameAs(dark))
        assertTrue(WeekGrid(context(false, fontScale = 2f), 360).rowHeight > light.rowHeight)
        val week = inflate(context, renderWeek(
            context, 4, WidgetPublication.Available(snapshot), selected, 360, currentEnabled = true,
        ), 360, 160)
        assertFalse(week.findViewById<View>(R.id.widget_previous).isEnabled)
        assertFalse(week.findViewById<View>(R.id.widget_next).isEnabled)
        assertTrue(week.findViewById<View>(R.id.widget_current).isEnabled)
    }
}
