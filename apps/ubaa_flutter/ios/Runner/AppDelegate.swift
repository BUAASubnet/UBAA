import UserNotifications
import Vision
import Flutter
import UIKit

#if UBAA_SIM && !targetEnvironment(simulator)
#error("模拟校园只能在 iOS 模拟器运行")
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = StudyNotifications.shared
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ClassroomOcr") {
      registerClassroomOcr(registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "StudyNotifications") {
      StudyNotifications.shared.register(registrar.messenger())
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

/// 同一台设备只保留一条每日汇总。接收通知点击时，等待 Dart 核对当前账号和目标。
final class StudyNotifications: NSObject, UNUserNotificationCenterDelegate {
  static let shared = StudyNotifications()
  private static let identifier = "cn.edu.buaa.ubaa.study"
  private let center = UNUserNotificationCenter.current()
  private var channel: FlutterMethodChannel?
  private var pending: String?

  static func request(minute: Int, token: String) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = "UBAA"
    content.body = "打开应用查看今天的计划。"
    content.userInfo = ["token": token]
    let time = DateComponents(timeZone: TimeZone(identifier: "Asia/Shanghai"),
                              hour: minute / 60, minute: minute % 60)
    return UNNotificationRequest(identifier: identifier, content: content,
      trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: true))
  }

  func register(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "cn.edu.buaa.ubaa/study-reminders", binaryMessenger: messenger)
    channel?.setMethodCallHandler { [self] call, result in
      switch call.method {
      case "takeOpen":
        let token = pending
        pending = nil
        result(token)
      case "cancel":
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
        result(nil)
      case "authorize":
        center.requestAuthorization(options: [.alert]) { granted, error in
          DispatchQueue.main.async { result(granted && error == nil) }
        }
      case "schedule":
        guard let args = call.arguments as? [String: Any], let minute = args["minute"] as? Int,
              (0..<1440).contains(minute), let token = args["token"] as? String else {
          result(FlutterError(code: "invalid", message: "提醒时间无效", details: nil))
          return
        }
        let request = Self.request(minute: minute, token: token)
        center.getNotificationSettings { [self] settings in
          guard settings.authorizationStatus == .authorized else {
            DispatchQueue.main.async { result(false) }
            return
          }
          center.add(request) { error in
            DispatchQueue.main.async {
              if error == nil { result(true) }
              else { result(FlutterError(code: "schedule", message: "无法设置提醒", details: nil)) }
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func receive(_ response: UNNotificationResponse) {
    let request = response.notification.request
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
          request.identifier == Self.identifier, let token = request.content.userInfo["token"] as? String else { return }
    pending = token
    channel?.invokeMethod("opened", arguments: nil)
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    DispatchQueue.main.async { [self] in
      receive(response)
      completionHandler()
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler(notification.request.identifier == Self.identifier ? [.banner, .list] : [])
  }
}
