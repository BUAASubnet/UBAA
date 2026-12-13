import UserNotifications
import Cocoa
import Darwin
import FlutterMacOS

class AppDelegate: FlutterAppDelegate {
  override func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = StudyNotifications.shared
    super.applicationDidFinishLaunching(notification)
    #if !UBAA_SIM
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(activateGUI),
      name: Notification.Name("cn.edu.ubaa.activate_gui"), object: String(geteuid()))
    #endif
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  @objc private func activateGUI() {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.windows.first?.makeKeyAndOrderFront(nil)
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
      NSApp.activate(ignoringOtherApps: true)
      NSApp.windows.first?.makeKeyAndOrderFront(nil)
      receive(response)
      completionHandler()
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler(notification.request.identifier == Self.identifier ? [.banner, .list] : [])
  }
}
