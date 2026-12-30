package cn.edu.ubaa.ubaa_flutter.platform

import android.app.Activity
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInfo
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class AppUpdateChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "cn.edu.buaa.ubaa/app-update")
    private val context = activity.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    @Volatile private var disposed = false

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
                            pending = result
                            worker.execute { prepareAndLaunch(path, build) }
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
        val target = Uri.parse("package:${context.packageName}")
        return try {
            activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, target))
            true
        } catch (_: Exception) {
            try {
                activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, target))
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun outcome(status: String, message: String? = null) =
        if (message == null) mapOf("status" to status) else mapOf("status" to status, "message" to message)

    @Suppress("DEPRECATION")
    private fun prepareAndLaunch(path: String, build: Long) {
        try {
            val apk = File(path).canonicalFile
            val info = if (apk.isFile && apk.startsWith(cache().canonicalFile)) {
                context.packageManager.getPackageArchiveInfo(apk.path, 0)
            } else null
            when {
                info == null || info.packageName != context.packageName ||
                    info.buildNumber() != build || build < currentBuild() ->
                    main.post { finishPending("invalid_package", "安装包路径、包名或版本不匹配") }
                !canInstall() -> main.post { finishPending("permission_required") }
                else -> main.post { launchInstaller(apk) }
            }
        } catch (_: Exception) {
            main.post { finishPending("failed", "无法读取安装包") }
        }
    }

    private fun launchInstaller(apk: File) {
        if (disposed || pending == null) return
        try {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", apk)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            finishPending("opened_external")
        } catch (_: Exception) {
            finishPending("failed", "无法打开系统安装程序")
        }
    }

    private fun finishPending(status: String, message: String? = null) {
        val callback = pending ?: return
        pending = null
        callback.success(outcome(status, message))
    }

    fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        finishPending("failed", "安装已取消")
        worker.shutdownNow()
    }
}
