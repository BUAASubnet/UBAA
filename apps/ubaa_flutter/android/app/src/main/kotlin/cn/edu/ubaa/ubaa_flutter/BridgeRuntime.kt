package cn.edu.ubaa.ubaa_flutter

import android.content.Context

/**
 * 前台与后台 WorkManager 共用的原生桥接运行时。
 * 延迟到首次需要原生能力时加载 so 并初始化 Android 系统证书校验，绝不在 Application.onCreate 抢跑。
 */
object BridgeRuntime {
    @Volatile
    private var tlsInitialized = false

    private external fun initializeTls(context: Context): Boolean

    external fun runBackgroundPoll(
        configDir: String,
        grantJson: ByteArray,
        expectedGrantSha256Hex: String?,
        nowMs: Long,
        budgetMs: Long,
        allowOcr: Boolean,
    ): String?

    external fun ackBackgroundDeliveries(
        configDir: String,
        grantJson: ByteArray,
        expectedGrantSha256Hex: String?,
        idsJson: String,
    ): Boolean

    external fun revokeBackgroundAccount(
        configDir: String,
        accountId: String,
    ): Boolean

    @Synchronized
    fun ensureTls(appContext: Context) {
        if (tlsInitialized) return
        System.loadLibrary("ubaa_flutter_bridge")
        val target = appContext.applicationContext ?: appContext
        check(initializeTls(target)) { "系统证书验证初始化失败" }
        tlsInitialized = true
    }
}
