package cn.edu.ubaa.ubaa_flutter.notifications

import android.app.NotificationManager
import java.io.File
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class NotificationPresenterTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun 原子替换保留毫秒时间和隐私设置且清理后不再读取() {
        val file = File(folder.root, "UBAA/pending-reminders.json")
        val store = PendingReminderStore(file)
        assertNull(store.read())
        val data = JSONObject("""{"accountId":"甲","hideDetailsOnLockScreen":true,"items":[{"id":"一","fireAtMs":1893456000123}]}""")
        store.write(data)
        File(file.path + ".new").writeText("{")
        val saved = requireNotNull(PendingReminderStore(file).read())
        assertTrue(saved.getBoolean("hideDetailsOnLockScreen"))
        assertEquals(1893456000123L, saved.getJSONArray("items").getJSONObject(0).getLong("fireAtMs"))
        store.write(JSONObject("""{"accountId":"乙","items":[]}"""))
        assertEquals("乙", store.read()!!.getString("accountId"))
        assertEquals(0, store.read()!!.getJSONArray("items").length())
        store.clear()
        assertNull(store.read())
    }

    @Test fun 请求码和链接区分不同提醒且可重复生成() {
        val ids = listOf("Aa", "BB", "aA", "课表/1", "课表/2", "a?b", "a#b")
        val codes = NotificationPresenter.requestCodes(ids, emptyMap())
        assertEquals(ids.size, codes.values.toSet().size)
        assertEquals(codes, NotificationPresenter.requestCodes(ids.reversed(), emptyMap()))
        val remaining = ids - "Aa"
        assertEquals(codes - "Aa", NotificationPresenter.requestCodes(remaining, codes))
        assertEquals(ids.size, ids.map(NotificationPresenter::dataUri).toSet().size)
        assertEquals("ubaa://notify/Aa", NotificationPresenter.dataUri("Aa"))
    }

    @Test fun 只对课程和截止时间使用高重要性() {
        assertEquals(mapOf(
            "schedule_exam" to NotificationManager.IMPORTANCE_HIGH,
            "agenda_ddl" to NotificationManager.IMPORTANCE_HIGH,
            "mail" to NotificationManager.IMPORTANCE_DEFAULT,
            "campus_updates" to NotificationManager.IMPORTANCE_DEFAULT,
        ), ChannelRegistry.channels.associate { it.id to it.importance })
    }

    @Test fun 能力查询报告支持本地代理提醒() {
        val granted = NotificationsChannel.capabilities(notificationsEnabled = true, sdkInt = 34, asked = true)
        assertEquals(true, granted["supported"])
        assertEquals(true, granted["canScheduleLocal"])
        assertEquals(true, granted["supportsAgentReminder"])
        assertEquals(true, granted["supportsBackgroundPoll"])
        assertEquals("granted", granted["permissionStatus"])

        val notDetermined = NotificationsChannel.capabilities(notificationsEnabled = false, sdkInt = 33, asked = false)
        assertEquals("notDetermined", notDetermined["permissionStatus"])
        assertEquals(true, notDetermined["supportsAgentReminder"])

        val denied = NotificationsChannel.capabilities(notificationsEnabled = false, sdkInt = 33, asked = true)
        assertEquals("denied", denied["permissionStatus"])
    }

    @Test fun 提前触发在阈值内直接展示超出阈值则重新布防() {
        val file = File(folder.root, "UBAA/pending-fire.json")
        val store = PendingReminderStore(file)
        val payload = JSONObject("""{"accountId":"甲","hideDetailsOnLockScreen":true,"items":[{"id":"r1","fireAtMs":100000}]}""")

        store.write(payload)
        var rearmed = mutableListOf<String>()
        var shown = mutableListOf<JSONObject>()
        NotificationPresenter.fire(
            store = store,
            id = "r1",
            nowMs = 100_000L - 5_001L,
            rearm = { rearmed.add(it.getString("id")) },
            show = { shown.add(it) },
        )
        assertEquals(listOf("r1"), rearmed)
        assertTrue(shown.isEmpty())
        assertEquals(1, store.read()!!.getJSONArray("items").length())

        rearmed = mutableListOf()
        shown = mutableListOf()
        NotificationPresenter.fire(
            store = store,
            id = "r1",
            nowMs = 100_000L - 5_000L,
            rearm = { rearmed.add(it.getString("id")) },
            show = { shown.add(it) },
        )
        assertTrue(rearmed.isEmpty())
        assertEquals(1, shown.size)
        assertEquals("r1", shown[0].getString("id"))
        assertTrue(shown[0].getBoolean("hideDetailsOnLockScreen"))
        assertEquals(0, store.read()!!.getJSONArray("items").length())

        // 子毫秒/轻微回拨同样展示而非丢弃。
        store.write(JSONObject("""{"accountId":"甲","hideDetailsOnLockScreen":false,"items":[{"id":"r2","fireAtMs":100000}]}"""))
        shown = mutableListOf()
        NotificationPresenter.fire(
            store = store,
            id = "r2",
            nowMs = 100_000L - 120L,
            rearm = { fail("不得重新布防") },
            show = { shown.add(it) },
        )
        assertEquals(1, shown.size)
        assertFalse(shown[0].getBoolean("hideDetailsOnLockScreen"))
        assertEquals(0, store.read()!!.getJSONArray("items").length())
    }

    @Test fun 本地提醒按时间排序并保留最近64条未来项() {
        val array = org.json.JSONArray()
        for (i in 70 downTo -2) {
            array.put(JSONObject().put("id", "id-$i").put("fireAtMs", 1_000L + i * 60_000L))
        }
        val selected = NotificationPresenter.selectLocalReminders(JSONObject().put("items", array), 1_000L)
        assertEquals((1..64).map { "id-$it" }, selected.map { it.getString("id") })
    }

    @Test fun 损坏的提醒文件自愈为空并可重新写入() {
        val file = File(folder.root, "UBAA/corrupt-reminders.json")
        file.parentFile!!.mkdirs()
        file.writeText("{corrupt")
        val store = PendingReminderStore(file)
        assertNull(store.read())
        assertFalse(file.exists())

        file.writeText("""{"accountId":"甲"}""")
        assertNull(store.read())
        assertFalse(file.exists())

        NotificationPresenter.fire(
            store = store,
            id = "missing",
            nowMs = 1_000L,
            rearm = { fail("不得重新布防") },
            show = { fail("不得展示") },
        )
        store.write(JSONObject("""{"accountId":"乙","items":[]}"""))
        assertEquals("乙", store.read()!!.getString("accountId"))
    }

    @Test fun 渠道关闭或缺失时拒绝展示通知不误确认() {
        assertFalse(
            NotificationPresenter.canShowInChannel(
                notificationsEnabled = false,
                sdkInt = 34,
                channelImportance = NotificationManager.IMPORTANCE_DEFAULT,
            ),
        )
        assertFalse(
            NotificationPresenter.canShowInChannel(
                notificationsEnabled = true,
                sdkInt = 26,
                channelImportance = null,
            ),
        )
        assertFalse(
            NotificationPresenter.canShowInChannel(
                notificationsEnabled = true,
                sdkInt = 34,
                channelImportance = NotificationManager.IMPORTANCE_NONE,
            ),
        )
        assertTrue(
            NotificationPresenter.canShowInChannel(
                notificationsEnabled = true,
                sdkInt = 34,
                channelImportance = NotificationManager.IMPORTANCE_DEFAULT,
            ),
        )
        assertTrue(
            NotificationPresenter.canShowInChannel(
                notificationsEnabled = true,
                sdkInt = 25,
                channelImportance = null,
            ),
        )
    }
}
