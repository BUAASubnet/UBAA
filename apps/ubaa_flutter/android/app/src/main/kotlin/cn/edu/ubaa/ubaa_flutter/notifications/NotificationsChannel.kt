package cn.edu.ubaa.ubaa_flutter.notifications

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

internal class NotificationsChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "cn.edu.buaa.ubaa/notifications")
    private val context = activity.applicationContext
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val preferences = context.getSharedPreferences("notification_permission", 0)
    private val main = Handler(Looper.getMainLooper())
    @Volatile
    private var disposed = false
    private var pending: MethodChannel.Result? = null

    companion object {
        private const val PERMISSION_REQUEST = 5133

        internal fun capabilities(
            notificationsEnabled: Boolean,
            sdkInt: Int,
            asked: Boolean,
        ): Map<String, Any> = mapOf(
            "supported" to true,
            "permissionStatus" to when {
                notificationsEnabled -> "granted"
                sdkInt >= 33 && !asked -> "notDetermined"
                else -> "denied"
            },
            "canScheduleLocal" to true,
            "supportsAgentReminder" to true,
            "supportsBackgroundPoll" to false,
        )
    }

    init {
        ChannelRegistry.register(manager)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getCapabilities" -> result.success(
                    capabilities(
                        notificationsEnabled = manager.areNotificationsEnabled(),
                        sdkInt = Build.VERSION.SDK_INT,
                        asked = preferences.getBoolean("asked", false),
                    ),
                )
                "requestPermission" -> requestPermission(result)
                "syncLocalReminders", "showImmediate", "cancelAll" -> {
                    val method = call.method
                    val arguments = call.arguments as? Map<*, *>
                    NotificationPresenter.executor.execute {
                        try {
                            if (method == "cancelAll") {
                                NotificationPresenter.cancelAll(context)
                            } else {
                                val payload = JSONObject(arguments ?: error("缺少通知参数"))
                                when (method) {
                                    "syncLocalReminders" -> NotificationPresenter.syncLocalReminders(context, payload)
                                    "showImmediate" -> NotificationPresenter.showImmediate(context, payload)
                                }
                            }
                            main.post { if (!disposed) result.success(null) }
                        } catch (_: Exception) {
                            main.post {
                                if (!disposed) {
                                    result.error("notification_failed", "系统通知操作失败", null)
                                }
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun requestPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 || manager.areNotificationsEnabled()) {
            result.success(manager.areNotificationsEnabled())
        } else if (pending != null) {
            result.error("permission_pending", "正在申请通知权限", null)
        } else {
            pending = result
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), PERMISSION_REQUEST)
        }
    }

    fun onRequestPermissionsResult(code: Int, grants: IntArray): Boolean {
        if (code != PERMISSION_REQUEST) return false
        if (grants.isNotEmpty()) preferences.edit().putBoolean("asked", true).apply()
        val granted = grants.firstOrNull() == PackageManager.PERMISSION_GRANTED &&
            manager.areNotificationsEnabled()
        pending?.success(granted)
        pending = null
        return true
    }

    fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        pending?.success(false)
        pending = null
    }
}
