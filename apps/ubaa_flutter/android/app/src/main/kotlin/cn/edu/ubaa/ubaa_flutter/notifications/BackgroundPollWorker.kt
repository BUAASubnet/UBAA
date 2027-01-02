package cn.edu.ubaa.ubaa_flutter.notifications

import android.content.Context
import androidx.core.app.NotificationManagerCompat
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import cn.edu.ubaa.ubaa_flutter.BridgeRuntime
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * Android WorkManager 周期性后台通知轮询器（仅执行无头原生 Rust 轮询，不启动 FlutterEngine）。
 */
class BackgroundPollWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        if (!NotificationManagerCompat.from(applicationContext).areNotificationsEnabled()) {
            return@withContext Result.success()
        }
        val grantStore = NotificationGrantStore()
        val pointerStore = ActivePollPointerStore(applicationContext)
        val initial = synchronized(BackgroundPollScheduler.LOCK) {
            val pointer = pointerStore.read() ?: return@synchronized null
            val grantFile = try {
                BackgroundPollScheduler.grantFile(pointer.configDir, pointer.accountId)
            } catch (_: Exception) {
                return@synchronized null
            }
            val read = try {
                grantStore.readWithSha256(pointer.accountId, grantFile)
            } catch (_: Exception) {
                return@synchronized null
            } ?: return@synchronized null
            Triple(pointer, grantFile, read)
        } ?: return@withContext Result.success()

        val (pointer, grantFile, grantRead) = initial
        try {
            executePoll(
                configDir = pointer.configDir,
                grantBytes = grantRead.plaintext,
                expectedGrantSha256Hex = grantRead.sealedSha256Hex,
                nowMs = System.currentTimeMillis(),
                budgetMs = POLL_BUDGET_MS,
                allowOcr = true,
                canPresent = {
                    NotificationManagerCompat.from(applicationContext).areNotificationsEnabled()
                },
                ensureTls = { BridgeRuntime.ensureTls(applicationContext) },
                runPoll = { dir, bytes, sha256, now, budget, ocr ->
                    BridgeRuntime.runBackgroundPoll(dir, bytes, sha256, now, budget, ocr)
                },
                present = { item ->
                    // 展示前必须在授权锁内再次核对活跃账号与磁盘密文摘要，防止 Rust commit 后撤销/换绑竞态。
                    synchronized(BackgroundPollScheduler.LOCK) {
                        if (!isPresentationAuthorizedLocked(
                                pointerStore = pointerStore,
                                grantStore = grantStore,
                                expectedPointer = pointer,
                                grantFile = grantFile,
                                expectedGrantSha256Hex = grantRead.sealedSha256Hex,
                            )
                        ) {
                            return@synchronized false
                        }
                        NotificationPresenter.showImmediate(applicationContext, item)
                    }
                },
                ack = { dir, bytes, sha256, idsJson ->
                    BridgeRuntime.ackBackgroundDeliveries(dir, bytes, sha256, idsJson)
                },
            )
            Result.success()
        } catch (_: Exception) {
            Result.success()
        }
    }

    companion object {
        internal const val POLL_BUDGET_MS = 45_000L

        internal fun isPresentationAuthorizedLocked(
            pointerStore: ActivePollPointerStore,
            grantStore: NotificationGrantStore,
            expectedPointer: ActivePollPointer,
            grantFile: java.io.File,
            expectedGrantSha256Hex: String,
        ): Boolean {
            val currentPointer = pointerStore.read()
            if (currentPointer == null ||
                currentPointer.accountId != expectedPointer.accountId ||
                currentPointer.configDir != expectedPointer.configDir
            ) {
                return false
            }
            val currentSha = try {
                grantStore.readSealedSha256Hex(grantFile)
            } catch (_: Exception) {
                null
            }
            return currentSha == expectedGrantSha256Hex
        }

        internal data class PollOutcome(
            val status: String,
            val presentedIds: List<String>,
            val acked: Boolean,
        )

        internal fun executePoll(
            configDir: String,
            grantBytes: ByteArray,
            expectedGrantSha256Hex: String?,
            nowMs: Long,
            budgetMs: Long = POLL_BUDGET_MS,
            allowOcr: Boolean = true,
            canPresent: () -> Boolean = { true },
            ensureTls: () -> Unit,
            runPoll: (String, ByteArray, String?, Long, Long, Boolean) -> String?,
            present: (JSONObject) -> Boolean,
            ack: (String, ByteArray, String?, String) -> Boolean,
        ): PollOutcome {
            try {
                if (!canPresent()) {
                    return PollOutcome("permission_denied", emptyList(), false)
                }
                ensureTls()
                val raw = runPoll(
                    configDir,
                    grantBytes,
                    expectedGrantSha256Hex,
                    nowMs,
                    budgetMs,
                    allowOcr,
                ) ?: return PollOutcome("error", emptyList(), false)
                val parsed = try {
                    JSONObject(raw)
                } catch (_: Exception) {
                    return PollOutcome("error", emptyList(), false)
                }
                val status = parsed.optString("status", "error")
                val deliveries = parsed.optJSONArray("deliveries")
                    ?: return PollOutcome(status, emptyList(), false)
                val presentedIds = mutableListOf<String>()
                for (i in 0 until deliveries.length()) {
                    val item = deliveries.optJSONObject(i) ?: continue
                    val id = item.optString("id", "")
                    if (id.isEmpty()) continue
                    val shown = try {
                        present(item)
                    } catch (_: Exception) {
                        false
                    }
                    if (shown) {
                        presentedIds.add(id)
                    }
                }
                val acked = if (presentedIds.isNotEmpty()) {
                    ack(
                        configDir,
                        grantBytes,
                        expectedGrantSha256Hex,
                        JSONArray(presentedIds).toString(),
                    )
                } else {
                    false
                }
                return PollOutcome(status = status, presentedIds = presentedIds, acked = acked)
            } finally {
                grantBytes.fill(0)
            }
        }
    }
}
