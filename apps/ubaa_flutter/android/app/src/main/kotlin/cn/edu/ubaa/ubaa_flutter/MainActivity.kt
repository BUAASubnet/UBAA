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
import cn.edu.ubaa.ubaa_flutter.widgets.WidgetLaunchInbox

class MainActivity : FlutterActivity() {
    private external fun initializeTls(context: android.content.Context): Boolean
    private var updates: AppUpdateChannel? = null
    private var network: DefaultNetworkChannel? = null
    private var paths: PrivatePaths? = null
    private var scheduleWidgets: WidgetChannel? = null
    private var appearance: AppearanceChannel? = null
    private var agendaFiles: AgendaFileChannel? = null
    private val widgetLaunch = WidgetLaunchInbox()

    override fun onCreate(savedInstanceState: Bundle?) {
        receiveWidgetLink(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receiveWidgetLink(intent)
    }

    private fun receiveWidgetLink(intent: Intent) {
        widgetLaunch.receive(intent)?.let { scheduleWidgets?.launch(it) }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        System.loadLibrary("ubaa_flutter_bridge")
        check(initializeTls(applicationContext)) { "系统证书验证初始化失败" }
        super.configureFlutterEngine(flutterEngine)
        updates = AppUpdateChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        network = DefaultNetworkChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        paths = PrivatePaths(this, flutterEngine.dartExecutor.binaryMessenger)
        scheduleWidgets = WidgetChannel(this, flutterEngine.dartExecutor.binaryMessenger, widgetLaunch)
        appearance = AppearanceChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        agendaFiles = AgendaFileChannel(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (agendaFiles?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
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
