import Flutter
import UIKit

#if UBAA_SIM && !targetEnvironment(simulator)
#error("模拟校园只能在 iOS 模拟器运行")
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    #if UBAA_SIM && targetEnvironment(simulator)
    // iOS 的 Dart 运行时不保证可见 simctl 传入的环境。只交付本次启动的回环参数。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CampusSim") {
      let channel = FlutterMethodChannel(name: "cn.edu.ubaa.campussim/launch", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "launch" else { result(FlutterMethodNotImplemented); return }
        let allowed = ["UBAA_SIMULATOR_ID", "UBAA_SIM_CAMPUS", "UBAA_SIM_PORT", "UBAA_SIM_CODE",
                       "UBAA_SIM_RESET", "UBAA_SIM_INIT_MODELS"]
        result(ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) })
      }
    }
    #endif
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AgendaFilePlugin") {
      AgendaFilePlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BhpanPreviewPlugin") {
      BhpanPreviewPlugin.register(with: registrar)
    }
    #if !UBAA_SIM
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ScheduleWidgetPlugin") {
      ScheduleWidgetPlugin.register(with: registrar)
    }
    #endif
  }
}
