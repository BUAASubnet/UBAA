package cn.edu.ubaa.ubaa_flutter.notifications

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class BackgroundPollWorkerTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun 系统通知权限关闭时executePoll直接返回且不初始化TLS也不调用runPoll() {
        val grant = """{"version":1,"secret":"synthetic-secret"}""".toByteArray(Charsets.UTF_8)
        var ensureTlsCalls = 0
        var runPollCalls = 0
        var presentCalls = 0
        var ackCalls = 0

        val outcome = BackgroundPollWorker.executePoll(
            configDir = folder.root.absolutePath,
            grantBytes = grant,
            expectedGrantSha256Hex = "a".repeat(64),
            nowMs = 1_800_000_000_000L,
            canPresent = { false },
            ensureTls = { ensureTlsCalls++ },
            runPoll = { _, _, _, _, _, _ ->
                runPollCalls++
                """{"status":"ok","deliveries":[]}"""
            },
            present = {
                presentCalls++
                true
            },
            ack = { _, _, _, _ ->
                ackCalls++
                true
            },
        )

        assertEquals("permission_denied", outcome.status)
        assertTrue(outcome.presentedIds.isEmpty())
        assertFalse(outcome.acked)
        assertEquals(0, ensureTlsCalls)
        assertEquals(0, runPollCalls)
        assertEquals(0, presentCalls)
        assertEquals(0, ackCalls)
        assertTrue("授权字节必须在 finally 中清零", grant.all { it == 0.toByte() })
    }
}
