package cn.edu.ubaa.ubaa_flutter

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import cn.edu.ubaa.ubaa_flutter.platform.AppUpdateChannel
import cn.edu.ubaa.ubaa_flutter.platform.AppearanceChannel
import cn.edu.ubaa.ubaa_flutter.platform.AgendaFileChannel
import cn.edu.ubaa.ubaa_flutter.platform.DefaultNetworkChannel
import cn.edu.ubaa.ubaa_flutter.platform.PrivatePaths
import cn.edu.ubaa.ubaa_flutter.widgets.WidgetChannel
import cn.edu.ubaa.ubaa_flutter.widgets.AppLaunchInbox
import cn.edu.ubaa.ubaa_flutter.notifications.NotificationsChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private external fun initializeTls(context: android.content.Context): Boolean
    private var updates: AppUpdateChannel? = null
    private var network: DefaultNetworkChannel? = null
    private var paths: PrivatePaths? = null
    private var scheduleWidgets: WidgetChannel? = null
    private var appearance: AppearanceChannel? = null
    private var agendaFiles: AgendaFileChannel? = null
    private var launch: MethodChannel? = null
    private var notifications: NotificationsChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        AppLaunchInbox.awaitTake()
        AppLaunchInbox.receive(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        AppLaunchInbox.receive(intent)?.let { launch?.invokeMethod("launch", it) }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        System.loadLibrary("ubaa_flutter_bridge")
        check(initializeTls(applicationContext)) { "系统证书验证初始化失败" }
        super.configureFlutterEngine(flutterEngine)
        updates = AppUpdateChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        network = DefaultNetworkChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        paths = PrivatePaths(this, flutterEngine.dartExecutor.binaryMessenger)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        scheduleWidgets = WidgetChannel(this, messenger)
        notifications = NotificationsChannel(this, messenger)
        launch = MethodChannel(messenger, "cn.edu.buaa.ubaa/app-launch").apply {
            setMethodCallHandler { call, result ->
                if (call.method == "take") result.success(AppLaunchInbox.take()) else result.notImplemented()
            }
        }
        appearance = AppearanceChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        agendaFiles = AgendaFileChannel(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (agendaFiles?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray,
    ) {
        if (notifications?.onRequestPermissionsResult(requestCode, grantResults) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        notifications?.dispose()
        notifications = null
        launch?.setMethodCallHandler(null)
        launch = null
        updates?.dispose()
        updates = null
        network?.dispose()
        network = null
        agendaFiles?.dispose()
        agendaFiles = null
        paths?.dispose()
        paths = null
        scheduleWidgets?.dispose()
        scheduleWidgets = null
        appearance?.dispose()
        appearance = null
        super.onDestroy()
    }
}
