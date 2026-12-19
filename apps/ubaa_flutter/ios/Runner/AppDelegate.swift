import Vision
import Flutter
import UIKit

#if UBAA_SIM && !targetEnvironment(simulator)
#error("模拟校园只能在 iOS 模拟器运行")
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ClassroomOcr") {
      registerClassroomOcr(registrar.messenger())
    }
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

// Vision 在设备上处理单页像素。图像、文字和识别错误都不写入日志。
func recognizeClassroomSlide(_ data: Data) throws -> String {
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.recognitionLanguages = ["zh-Hans", "en-US"]
  try VNImageRequestHandler(data: data).perform([request])
  return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    .joined(separator: "\n")
}

private func registerClassroomOcr(_ messenger: FlutterBinaryMessenger) {
  let channel = FlutterMethodChannel(name: "cn.edu.buaa.ubaa/classroom-ocr", binaryMessenger: messenger)
  channel.setMethodCallHandler { call, result in
    guard call.method == "recognize", let input = call.arguments as? FlutterStandardTypedData else {
      result(FlutterMethodNotImplemented)
      return
    }
    let bytes = input.data
    DispatchQueue.global(qos: .userInitiated).async {
      let text = try? recognizeClassroomSlide(bytes)
      DispatchQueue.main.async {
        if let text { result(text) }
        else { result(FlutterError(code: "ocr_failed", message: "系统未能识别本页", details: nil)) }
      }
    }
  }
}
