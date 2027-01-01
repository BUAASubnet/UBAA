package cn.edu.ubaa.ubaa_flutter.notifications

import android.content.Context
import androidx.core.util.AtomicFile
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import cn.edu.ubaa.ubaa_flutter.BridgeRuntime
import java.io.File
import java.util.concurrent.TimeUnit
import org.json.JSONObject

internal data class ActivePollPointer(
    val accountId: String,
    val configDir: String,
)

/**
 * 仅保存当前启用后台轮询的账号 ID 与配置根目录等非密元数据；
 * 任何密码/密钥只以 AndroidKeyStore 密封形式保存在 `<configDir>/accounts/<id>/notification-grant.enc`。
 */
internal class ActivePollPointerStore(file: File) {
    constructor(context: Context) : this(
        File(File(context.noBackupFilesDir, "UBAA"), "background-poll-active.json"),
    )

    companion object {
        val LOCK = Any()
    }

    private val target = AtomicFile(file)

    private fun deleteQuietly() {
        try {
            target.delete()
        } catch (_: Exception) {
            // 忽略损坏指针清理失败，后续写入会原子覆盖。
        }
    }

    fun read(): ActivePollPointer? = synchronized(LOCK) {
        if (!target.baseFile.exists()) return@synchronized null
        try {
            val json = JSONObject(target.readFully().toString(Charsets.UTF_8))
            val accountId = json.optString("accountId", "")
            val configDir = json.optString("configDir", "")
            if (accountId.isBlank() || configDir.isBlank()) {
                deleteQuietly()
                return@synchronized null
            }
            ActivePollPointer(accountId = accountId, configDir = configDir)
        } catch (_: Exception) {
            deleteQuietly()
            null
        }
    }

    fun write(pointer: ActivePollPointer) = synchronized(LOCK) {
        require(pointer.accountId.isNotBlank() && pointer.configDir.isNotBlank()) { "无效后台轮询指针" }
        val parent = target.baseFile.parentFile
        check(parent != null && (parent.isDirectory || parent.mkdirs())) { "后台轮询目录不可用" }
        val payload = JSONObject()
            .put("accountId", pointer.accountId)
            .put("configDir", pointer.configDir)
        val output = target.startWrite()
        try {
            output.write(payload.toString().toByteArray(Charsets.UTF_8))
            target.finishWrite(output)
        } catch (e: Exception) {
            target.failWrite(output)
            throw e
        }
        applyPrivatePermissions(target.baseFile)
    }

    fun clear() = synchronized(LOCK) {
        target.delete()
        check(!target.baseFile.exists()) { "后台轮询指针未清理" }
    }

    fun clearIfMatches(accountId: String): Boolean = synchronized(LOCK) {
        val current = read() ?: return@synchronized false
        if (current.accountId != accountId) return@synchronized false
        clear()
        true
    }

    private fun applyPrivatePermissions(file: File) {
        file.setReadable(false, false)
        file.setReadable(true, true)
        file.setWritable(false, false)
        file.setWritable(true, true)
        file.setExecutable(false, false)
    }
}

internal object BackgroundPollScheduler {
    const val UNIQUE_WORK_NAME = "ubaa_background_poll"
    const val DEFAULT_INTERVAL_MINUTES = 30
    const val MIN_INTERVAL_MINUTES = 15
    private const val WORK_OPERATION_TIMEOUT_SECONDS = 5L

    internal val LOCK = Any()

    internal fun validateAccountId(accountId: String) {
        require(
            accountId.isNotBlank() &&
                accountId.length <= 128 &&
                !accountId.contains(':') &&
                !accountId.contains('/') &&
                !accountId.contains('\\') &&
                accountId != "." &&
                accountId != "..",
        ) { "无效账号标识" }
    }

    internal fun validateConfigDir(configDir: String): File {
        require(configDir.isNotBlank()) { "无效配置目录" }
        val root = File(configDir)
        require(root.isAbsolute) { "配置目录必须是绝对路径" }
        return root
    }

    internal fun grantFile(configDir: String, accountId: String): File {
        validateAccountId(accountId)
        val root = validateConfigDir(configDir)
        return File(File(File(root, "accounts"), accountId), "notification-grant.enc")
    }

    internal fun clampIntervalMinutes(intervalMinutes: Int): Long =
        intervalMinutes.coerceAtLeast(MIN_INTERVAL_MINUTES).toLong()

    internal fun buildWorkRequest(intervalMinutes: Int) =
        PeriodicWorkRequestBuilder<BackgroundPollWorker>(
            clampIntervalMinutes(intervalMinutes),
            TimeUnit.MINUTES,
        )
            .setConstraints(
                Constraints.Builder()
                    .setRequiredNetworkType(NetworkType.CONNECTED)
                    .build(),
            )
            .build()

    internal fun awaitWorkOperation(resultFuture: java.util.concurrent.Future<*>): Boolean =
        try {
            resultFuture.get(WORK_OPERATION_TIMEOUT_SECONDS, TimeUnit.SECONDS)
            true
        } catch (_: Exception) {
            false
        }

    fun syncGrant(
        context: Context,
        accountId: String,
        configDir: String,
        grantJsonBytes: ByteArray,
        enabled: Boolean,
        intervalMinutes: Int = DEFAULT_INTERVAL_MINUTES,
    ): Boolean {
        try {
            synchronized(LOCK) {
                if (!enabled || grantJsonBytes.isEmpty()) {
                    revokeGrantLocked(context, accountId, configDir, clearForeignActive = false)
                    return true
                }
                val pointerStore = ActivePollPointerStore(context)
                val previous = pointerStore.read()
                if (previous != null && previous.accountId != accountId) {
                    revokeAccountArtifactsQuietly(context, previous.accountId, previous.configDir)
                }
                val file = grantFile(configDir, accountId)
                NotificationGrantStore().write(accountId, file, grantJsonBytes)
                pointerStore.write(
                    ActivePollPointer(accountId = accountId, configDir = configDir),
                )
                return awaitWorkOperation(
                    WorkManager.getInstance(context)
                        .enqueueUniquePeriodicWork(
                            UNIQUE_WORK_NAME,
                            ExistingPeriodicWorkPolicy.UPDATE,
                            buildWorkRequest(intervalMinutes),
                        )
                        .result,
                )
            }
        } finally {
            grantJsonBytes.fill(0)
        }
    }

    fun revokeGrant(
        context: Context,
        accountId: String,
        configDir: String,
        clearForeignActive: Boolean = false,
    ) = synchronized(LOCK) {
        revokeGrantLocked(context, accountId, configDir, clearForeignActive = clearForeignActive)
    }

    private fun revokeAccountArtifactsQuietly(
        context: Context,
        accountId: String,
        configDir: String,
    ) {
        try {
            val file = grantFile(configDir, accountId)
            NotificationGrantStore().delete(accountId, file)
        } catch (_: Throwable) {
            // 尽力清理被替换的旧账号授权密文。
        }
        try {
            if (configDir.isNotBlank() && accountId.isNotBlank()) {
                BridgeRuntime.ensureTls(context)
                BridgeRuntime.revokeBackgroundAccount(configDir, accountId)
            }
        } catch (_: Throwable) {
            // 尽力清理被替换的旧账号通知存储。
        }
    }

    private fun revokeGrantLocked(
        context: Context,
        accountId: String,
        configDir: String,
        clearForeignActive: Boolean,
    ) {
        val pointerStore = ActivePollPointerStore(context)
        val activePointer = pointerStore.read()
        val effectiveAccountId: String
        val effectiveConfigDir: String
        if (accountId.isBlank()) {
            // 空账号标识表示撤销当前原生活跃指针指向的遗留授权。
            if (activePointer == null) {
                try {
                    awaitWorkOperation(WorkManager.getInstance(context).cancelUniqueWork(UNIQUE_WORK_NAME).result)
                } catch (_: Throwable) {
                    // 无活跃指针时取消调度尽力执行。
                }
                return
            }
            effectiveAccountId = activePointer.accountId
            effectiveConfigDir = activePointer.configDir
        } else {
            effectiveAccountId = accountId
            effectiveConfigDir = configDir
        }

        var firstError: Throwable? = null
        val foreignActive =
            clearForeignActive && activePointer != null && activePointer.accountId != effectiveAccountId
        val shouldCancelWork =
            activePointer == null || activePointer.accountId == effectiveAccountId || foreignActive

        if (shouldCancelWork) {
            try {
                check(
                    awaitWorkOperation(
                        WorkManager.getInstance(context).cancelUniqueWork(UNIQUE_WORK_NAME).result,
                    ),
                ) { "取消后台通知任务超时或失败" }
            } catch (e: Throwable) {
                firstError = e
            }
        }
        if (foreignActive) {
            try {
                pointerStore.clearIfMatches(activePointer.accountId)
            } catch (e: Throwable) {
                if (firstError == null) firstError = e else firstError.addSuppressed(e)
            }
            revokeAccountArtifactsQuietly(context, activePointer.accountId, activePointer.configDir)
        }
        try {
            pointerStore.clearIfMatches(effectiveAccountId)
        } catch (e: Throwable) {
            if (firstError == null) firstError = e else firstError.addSuppressed(e)
        }
        try {
            val file = grantFile(effectiveConfigDir, effectiveAccountId)
            NotificationGrantStore().delete(effectiveAccountId, file)
        } catch (e: Throwable) {
            if (firstError == null) firstError = e else firstError.addSuppressed(e)
        }
        try {
            if (effectiveConfigDir.isNotBlank() && effectiveAccountId.isNotBlank()) {
                BridgeRuntime.ensureTls(context)
                check(BridgeRuntime.revokeBackgroundAccount(effectiveConfigDir, effectiveAccountId)) {
                    "撤销后台通知存储失败"
                }
            }
        } catch (e: Throwable) {
            if (firstError == null) firstError = e else firstError.addSuppressed(e)
        }
        if (firstError != null) throw firstError
    }
}
