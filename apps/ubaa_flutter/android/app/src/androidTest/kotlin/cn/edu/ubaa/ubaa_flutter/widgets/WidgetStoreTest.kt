package cn.edu.ubaa.ubaa_flutter.widgets

import android.content.ContextWrapper
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.AndroidJUnit4
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class WidgetStoreTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    private fun snapshot(owner: String) =
        JSONObject().put("version", 1).put("owner", owner).put("semesters", JSONArray())

    private fun isolatedDirectory(): Pair<File, ContextWrapper> {
        val directory = File(context.cacheDir, "widget-store-${java.util.UUID.randomUUID()}")
        assertTrue(directory.mkdir())
        val wrapped = object : ContextWrapper(context) {
            override fun getNoBackupFilesDir() = directory
        }
        return directory to wrapped
    }

    @Test
    fun 原子JSON读写选择换号撤销及旧版密文清理闭环() {
        val (directory, isolated) = isolatedDirectory()
        val legacy = File(directory, "schedule-widgets.enc")
        val target = File(File(directory, "UBAA"), "schedule-widgets.json")
        try {
            legacy.writeBytes(byteArrayOf(1, 2, 3, 4))
            assertNull(WidgetStore.read(isolated))
            assertFalse(legacy.exists())

            val owner = "synthetic-owner-" + java.util.UUID.randomUUID()
            val scopeA = WidgetStore.begin(isolated, owner)
            assertEquals(WidgetPublication.Missing, WidgetStore.publication(isolated))
            assertTrue(WidgetStore.publish(isolated, scopeA, snapshot(owner)))
            assertTrue(target.isFile)
            assertTrue(WidgetStore.publication(isolated) is WidgetPublication.Available)
            assertEquals(
                owner,
                JSONObject(target.readText(Charsets.UTF_8)).getJSONObject("snapshot").getString("owner"),
            )

            WidgetStore.select(isolated, 7, owner, "2026-11-16", "2026-2027-1", 3)
            val withChoice = WidgetStore.publication(isolated) as WidgetPublication.Available
            assertEquals(3, withChoice.choices!!.getJSONObject("7").getInt("week"))

            val originalGeneration = WidgetStore.accountGeneration
            WidgetStore.begin(isolated, owner)
            assertSame(originalGeneration, WidgetStore.accountGeneration)
            assertEquals(
                3,
                (WidgetStore.publication(isolated) as WidgetPublication.Available)
                    .choices!!.getJSONObject("7").getInt("week"),
            )

            WidgetStore.remove(isolated, intArrayOf(7))
            assertFalse(
                (WidgetStore.publication(isolated) as WidgetPublication.Available)
                    .choices!!.has("7"),
            )

            val scopeB = WidgetStore.begin(isolated, "synthetic-b")
            val replacementGeneration = WidgetStore.accountGeneration
            assertNotSame(originalGeneration, replacementGeneration)
            assertFalse(WidgetStore.publish(isolated, scopeA, snapshot(owner)))
            assertNull(WidgetStore.read(isolated)!!.optJSONObject("snapshot"))
            assertTrue(WidgetStore.publish(isolated, scopeB, snapshot("synthetic-b")))

            legacy.writeBytes(byteArrayOf(9, 8, 7))
            WidgetStore.begin(isolated, null)
            assertNotSame(replacementGeneration, WidgetStore.accountGeneration)
            assertNull(WidgetStore.read(isolated))
            assertFalse(target.exists())
            assertFalse(legacy.exists())
        } finally {
            runCatching { WidgetStore.begin(isolated, null) }
            directory.deleteRecursively()
        }
    }

    @Test
    fun 损坏JSON不能生成假成功且撤销可恢复() {
        val (directory, isolated) = isolatedDirectory()
        val target = File(File(directory, "UBAA"), "schedule-widgets.json")
        try {
            val scope = WidgetStore.begin(isolated, "synthetic-corrupt")
            assertTrue(WidgetStore.publish(isolated, scope, snapshot("synthetic-corrupt")))
            target.writeText("{not-json", Charsets.UTF_8)
            assertTrue(runCatching { WidgetStore.read(isolated) }.isFailure)
            assertEquals(WidgetPublication.Unreadable, WidgetStore.publication(isolated))
            WidgetStore.begin(isolated, null)
            assertNull(WidgetStore.read(isolated))
            assertEquals(WidgetPublication.Missing, WidgetStore.publication(isolated))
        } finally {
            runCatching { WidgetStore.begin(isolated, null) }
            directory.deleteRecursively()
        }
    }

    @Test
    fun 删除失败时撤销抛错且恢复权限后可清理() {
        val (directory, isolated) = isolatedDirectory()
        val ubaaDir = File(directory, "UBAA")
        val target = File(ubaaDir, "schedule-widgets.json")
        try {
            val scope = WidgetStore.begin(isolated, "synthetic-locked")
            assertTrue(WidgetStore.publish(isolated, scope, snapshot("synthetic-locked")))
            val original = target.readBytes()
            assertTrue(ubaaDir.setWritable(false))
            try {
                assertFalse(target.delete())
                assertTrue(runCatching { WidgetStore.begin(isolated, null) }.isFailure)
                assertArrayEquals(original, target.readBytes())
            } finally {
                assertTrue(ubaaDir.setWritable(true))
            }
            WidgetStore.begin(isolated, null)
            assertFalse(target.exists())
            assertEquals(WidgetPublication.Missing, WidgetStore.publication(isolated))
        } finally {
            ubaaDir.setWritable(true)
            runCatching { WidgetStore.begin(isolated, null) }
            directory.deleteRecursively()
        }
    }
}
