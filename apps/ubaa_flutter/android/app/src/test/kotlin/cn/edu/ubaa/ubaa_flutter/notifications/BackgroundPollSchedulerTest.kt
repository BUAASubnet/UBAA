package cn.edu.ubaa.ubaa_flutter.notifications

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class BackgroundPollSchedulerTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun 活跃指针原子读写且按账号匹配清理() {
        val file = File(folder.root, "UBAA/background-poll-active.json")
        val store = ActivePollPointerStore(file)
        assertNull(store.read())

        val pointer = ActivePollPointer(
            accountId = "0123456789abcdef0123456789abcdef",
            configDir = folder.root.absolutePath,
        )
        store.write(pointer)
        assertEquals(pointer, store.read())

        // 其他账号不得清理当前活跃指针。
        assertFalse(store.clearIfMatches("fedcba9876543210fedcba9876543210"))
        assertEquals(pointer, store.read())

        // 同账号撤销成功清理指针。
        assertTrue(store.clearIfMatches(pointer.accountId))
        assertNull(store.read())
        assertFalse(file.exists())
    }

    @Test fun 损坏指针文件自愈为空并校验路径与间隔下限() {
        val file = File(folder.root, "UBAA/corrupt-pointer.json")
        file.parentFile!!.mkdirs()
        file.writeText("{not-json")
        val store = ActivePollPointerStore(file)
        assertNull(store.read())
        assertFalse(file.exists())

        assertEquals(15L, BackgroundPollScheduler.clampIntervalMinutes(5))
        assertEquals(15L, BackgroundPollScheduler.clampIntervalMinutes(15))
        assertEquals(30L, BackgroundPollScheduler.clampIntervalMinutes(30))

        val grant = BackgroundPollScheduler.grantFile(
            folder.root.absolutePath,
            "0123456789abcdef0123456789abcdef",
        )
        assertEquals(
            File(folder.root, "accounts/0123456789abcdef0123456789abcdef/notification-grant.enc"),
            grant,
        )
        assertThrows(IllegalArgumentException::class.java) {
            BackgroundPollScheduler.grantFile(folder.root.absolutePath, "../escape")
        }
        assertThrows(IllegalArgumentException::class.java) {
            BackgroundPollScheduler.grantFile("relative/path", "acc-1")
        }
    }

    @Test fun 后台轮询透传密文摘要且只确认成功展示的通知并在结束时清零授权字节() {
        val grant = """{"version":1,"secret":"synthetic-password"}""".toByteArray(Charsets.UTF_8)
        val digest = "c9d0036bed6744bcdf692fc980d8717d7e5f5a4f4e8266b4a84982602fb1cd09"
        var tlsCalls = 0
        var capturedBudget = -1L
        var capturedOcr = true
        var pollDigest: String? = null
        var ackDigest: String? = null
        var ackedIdsJson: String? = null
        val presented = mutableListOf<String>()

        val outcome = BackgroundPollWorker.executePoll(
            configDir = folder.root.absolutePath,
            grantBytes = grant,
            expectedGrantSha256Hex = digest,
            nowMs = 1_800_000_000_000L,
            budgetMs = 45_000L,
            allowOcr = false,
            ensureTls = { tlsCalls++ },
            runPoll = { _, bytes, sha256, _, budget, ocr ->
                assertEquals(1, tlsCalls)
                assertTrue(bytes.any { it != 0.toByte() })
                pollDigest = sha256
                capturedBudget = budget
                capturedOcr = ocr
                """{"status":"ok","deliveries":[
                    {"id":"d-1","channel":"mail","title":"t1","body":"b1","redactedTitle":"rt1","redactedBody":"rb1","hideDetailsOnLockScreen":false,"deepLink":"ubaa://open?target=utility&utility=mail"},
                    {"id":"d-2","channel":"campus_updates","title":"t2","body":"b2","redactedTitle":"rt2","redactedBody":"rb2","hideDetailsOnLockScreen":true,"deepLink":"ubaa://open?target=utility&utility=dormitory"}
                ]}"""
            },
            present = { item ->
                val id = item.getString("id")
                presented.add(id)
                id == "d-1" // 仅第一条展示成功，第二条未展示成功。
            },
            ack = { _, bytes, sha256, idsJson ->
                assertTrue(bytes.any { it != 0.toByte() })
                ackDigest = sha256
                ackedIdsJson = idsJson
                true
            },
        )

        assertEquals(1, tlsCalls)
        assertEquals(digest, pollDigest)
        assertEquals(digest, ackDigest)
        assertEquals(45_000L, capturedBudget)
        assertFalse(capturedOcr)
        assertEquals("ok", outcome.status)
        assertEquals(listOf("d-1"), outcome.presentedIds)
        assertTrue(outcome.acked)
        assertEquals(listOf("d-1", "d-2"), presented)
        assertEquals(listOf("d-1"), JSONArray(ackedIdsJson!!).let { arr -> List(arr.length()) { arr.getString(it) } })
        assertTrue("授权字节必须在 finally 中清零", grant.all { it == 0.toByte() })
    }

    @Test fun 轮询返回撤销或异常或无展示成功时不调用确认且仍清零字节() {
        val grant = "secret-bytes".toByteArray(Charsets.UTF_8)
        var ackCalled = false
        val revoked = BackgroundPollWorker.executePoll(
            configDir = folder.root.absolutePath,
            grantBytes = grant,
            expectedGrantSha256Hex = "a".repeat(64),
            nowMs = 1_800_000_000_000L,
            ensureTls = {},
            runPoll = { _, _, _, _, _, _ -> """{"status":"revoked","deliveries":[]}""" },
            present = { fail("无投递项不应调用展示"); false },
            ack = { _, _, _, _ -> ackCalled = true; true },
        )
        assertEquals("revoked", revoked.status)
        assertTrue(revoked.presentedIds.isEmpty())
        assertFalse(ackCalled)
        assertTrue(grant.all { it == 0.toByte() })

        val grant2 = "secret-bytes-2".toByteArray(Charsets.UTF_8)
        val blocked = BackgroundPollWorker.executePoll(
            configDir = folder.root.absolutePath,
            grantBytes = grant2,
            expectedGrantSha256Hex = "b".repeat(64),
            nowMs = 1_800_000_000_000L,
            ensureTls = {},
            runPoll = { _, _, _, _, _, _ ->
                """{"status":"ok","deliveries":[{"id":"d-3","channel":"mail","title":"t","body":"b","redactedTitle":"rt","redactedBody":"rb","hideDetailsOnLockScreen":false,"deepLink":"ubaa://open"}]}"""
            },
            present = { false }, // 通知权限关闭导致展示返回 false。
            ack = { _, _, _, _ -> ackCalled = true; true },
        )
        assertTrue(blocked.presentedIds.isEmpty())
        assertFalse(ackCalled)
        assertTrue(grant2.all { it == 0.toByte() })
    }

    @Test fun 展示前核验在撤销或授权替换后拒绝展示且等待调度结果正确映射() {
        val pointerFile = File(folder.root, "UBAA/guard-pointer.json")
        val pointerStore = ActivePollPointerStore(pointerFile)
        val grantStore = NotificationGrantStore()
        val accountId = "0123456789abcdef0123456789abcdef"
        val pointer = ActivePollPointer(accountId = accountId, configDir = folder.root.absolutePath)
        val grantFile = BackgroundPollScheduler.grantFile(pointer.configDir, pointer.accountId)
        grantFile.parentFile!!.mkdirs()
        grantFile.writeBytes("sealed-v1".toByteArray(Charsets.UTF_8))
        val digestV1 = requireNotNull(grantStore.readSealedSha256Hex(grantFile))
        pointerStore.write(pointer)

        assertTrue(
            BackgroundPollWorker.isPresentationAuthorizedLocked(
                pointerStore,
                grantStore,
                pointer,
                grantFile,
                digestV1,
            ),
        )

        // 模拟提交后授权密文被替换（例如开启锁屏隐藏详情或更新凭据）。
        grantFile.writeBytes("sealed-v2".toByteArray(Charsets.UTF_8))
        assertFalse(
            BackgroundPollWorker.isPresentationAuthorizedLocked(
                pointerStore,
                grantStore,
                pointer,
                grantFile,
                digestV1,
            ),
        )

        // 恢复密文但撤销活跃指针 -> 仍必须拒绝展示。
        grantFile.writeBytes("sealed-v1".toByteArray(Charsets.UTF_8))
        pointerStore.clear()
        assertFalse(
            BackgroundPollWorker.isPresentationAuthorizedLocked(
                pointerStore,
                grantStore,
                pointer,
                grantFile,
                digestV1,
            ),
        )

        // WorkManager 调度等待：成功返回 true，异常返回 false。
        val okFuture = java.util.concurrent.CompletableFuture.completedFuture("ok")
        val failFuture = java.util.concurrent.CompletableFuture<String>().apply {
            completeExceptionally(IllegalStateException("workmanager failed"))
        }
        assertTrue(BackgroundPollScheduler.awaitWorkOperation(okFuture))
        assertFalse(BackgroundPollScheduler.awaitWorkOperation(failFuture))
    }
}
