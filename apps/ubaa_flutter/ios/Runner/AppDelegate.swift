import Vision
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ClassroomOcr") {
      registerClassroomOcr(registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AgendaFilePlugin") {
      AgendaFilePlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BhpanPreviewPlugin") {
      BhpanPreviewPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ScheduleWidgetPlugin") {
      ScheduleWidgetPlugin.register(with: registrar)
    }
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
