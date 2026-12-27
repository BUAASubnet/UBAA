package cn.edu.ubaa.ubaa_flutter.platform

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

class AppUpdateChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "cn.edu.buaa.ubaa/app-update")
    private val context = activity.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: Installation? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "environment" -> try {
                    result.success(environment())
                } catch (_: Exception) {
                    result.error("environment", "无法读取更新环境", null)
                }
                "openUnknownAppSourcesSettings" -> result.success(openSettings())
                "installApk" -> {
                    val path = call.argument<String>("path")
                    val build = call.argument<Number>("expectedVersionCode")?.toLong()
                    when {
                        path == null || build == null ->
                            result.success(outcome("invalid_package", "缺少安装包信息"))
                        pending != null -> result.success(outcome("failed", "已有安装任务"))
                        else -> {
                            val task = Installation(result)
                            pending = task
                            worker.execute { task.prepare(path, build) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun cache() = File(context.cacheDir, "updates").apply {
        check(isDirectory || mkdirs())
    }

    private fun canInstall() = Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
        context.packageManager.canRequestPackageInstalls()

    @Suppress("DEPRECATION")
    private fun PackageInfo.buildNumber() =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) longVersionCode else versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun currentBuild() =
        context.packageManager.getPackageInfo(context.packageName, 0).buildNumber()

    private fun batteryLow(): Boolean {
        val battery = try {
            context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        } catch (_: SecurityException) {
            null
        } ?: return false
        val level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = battery.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        val status = battery.getIntExtra(BatteryManager.EXTRA_STATUS, BatteryManager.BATTERY_STATUS_UNKNOWN)
        return level >= 0 && scale > 0 && level * 100 <= scale * 15 &&
            (status == BatteryManager.BATTERY_STATUS_DISCHARGING ||
                status == BatteryManager.BATTERY_STATUS_NOT_CHARGING)
    }

    private fun environment(): Map<String, Any> {
        val directory = cache().absolutePath
        val manager = context.getSystemService(ConnectivityManager::class.java)
        val caps = manager.activeNetwork?.let { manager.getNetworkCapabilities(it) }
        return mapOf(
            "supportedAbis" to Build.SUPPORTED_ABIS.toList(),
            "cacheDir" to directory,
            "availableBytes" to StatFs(directory).availableBytes,
            "unmeteredNetwork" to (caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)),
            "batteryLow" to batteryLow(),
            "canRequestPackageInstalls" to canInstall(),
            "currentVersionCode" to currentBuild(),
        )
    }

    private fun openSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        return try {
            activity.startActivity(Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}")
            ))
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun outcome(status: String, message: String? = null) =
        if (message == null) mapOf("status" to status) else mapOf("status" to status, "message" to message)

    private inner class Installation(private val result: MethodChannel.Result) : BroadcastReceiver() {
        private val action = "${context.packageName}.INSTALL.${UUID.randomUUID()}"
        private val timeout = Runnable { finish("failed", "等待系统安装结果超时") }
        private var registered = false
        private var callback: PendingIntent? = null
        @Volatile private var finished = false

        @Suppress("DEPRECATION")
        fun prepare(path: String, build: Long) {
            try {
                val apk = File(path).canonicalFile
                val info = if (apk.isFile && apk.startsWith(cache().canonicalFile)) {
                    context.packageManager.getPackageArchiveInfo(apk.path, 0)
                } else null
                if (info == null || info.packageName != context.packageName ||
                    info.buildNumber() != build || build < currentBuild()) {
                    main.post { finish("invalid_package", "安装包路径、包名或版本不匹配") }
                } else if (!canInstall()) {
                    main.post { finish("permission_required") }
                } else {
                    main.post { register(apk) }
                }
            } catch (_: Exception) {
                main.post { finish("failed", "无法读取安装包") }
            }
        }

        private fun register(apk: File) {
            if (finished) return
            try {
                ContextCompat.registerReceiver(context, this, IntentFilter(action), ContextCompat.RECEIVER_NOT_EXPORTED)
                registered = true
                val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                val intent = PendingIntent.getBroadcast(context, 0, Intent(action).setPackage(context.packageName), flags)
                callback = intent
                main.postDelayed(timeout, 10 * 60 * 1000L)
                worker.execute { install(apk, intent) }
            } catch (_: Exception) {
                finish("failed", "无法接收系统安装结果")
            }
        }

        private fun install(apk: File, intent: PendingIntent) {
            val installer = context.packageManager.packageInstaller
            var id: Int? = null
            try {
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
                params.setAppPackageName(context.packageName)
                params.setSize(apk.length())
                id = installer.createSession(params)
                installer.openSession(id).use { session ->
                    session.openWrite("base.apk", 0, apk.length()).use { output ->
                        apk.inputStream().use { it.copyTo(output) }
                        session.fsync(output)
                    }
                    if (finished) return
                    session.commit(intent.intentSender)
                    id = null
                }
            } catch (_: Exception) {
                main.post { finish("failed", "无法提交安装包") }
            } finally {
                id?.let {
                    try {
                        installer.abandonSession(it)
                    } catch (_: SecurityException) {
                        // 系统已回收会话。
                    }
                }
            }
        }

        override fun onReceive(context: Context, intent: Intent) {
            if (finished || intent.action != action) return
            when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                    // 确认页面关闭后，系统仍会通过同一回调发送最终结果。
                    val confirm = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
                    try {
                        activity.startActivity(requireNotNull(confirm))
                    } catch (_: Exception) {
                        finish("failed", "无法打开系统安装确认页")
                    }
                }
                PackageInstaller.STATUS_SUCCESS -> finish("succeeded")
                PackageInstaller.STATUS_FAILURE_ABORTED -> finish("aborted")
                PackageInstaller.STATUS_FAILURE_CONFLICT, PackageInstaller.STATUS_FAILURE_INCOMPATIBLE ->
                    finish("incompatible", "安装包签名或版本不兼容")
                PackageInstaller.STATUS_FAILURE_STORAGE -> finish("storage", "设备存储空间不足")
                else -> finish("failed", "系统安装失败")
            }
        }

        fun finish(status: String, message: String? = null) {
            if (finished) return
            finished = true
            main.removeCallbacks(timeout)
            if (registered) context.unregisterReceiver(this)
            callback?.cancel()
            pending = null
            result.success(outcome(status, message))
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        pending?.finish("aborted")
        worker.shutdownNow()
    }
}
