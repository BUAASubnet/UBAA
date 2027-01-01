import Foundation
import UserNotifications

final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
  static let shared = NotificationPresenter(inbox: .shared)
  private let inbox: AppLaunchInbox

  init(inbox: AppLaunchInbox) {
    self.inbox = inbox
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    willPresent(completionHandler)
  }

  func willPresent(_ completion: (UNNotificationPresentationOptions) -> Void) {
    completion([])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    didReceive(response.notification.request, completion: completionHandler)
  }

  func didReceive(_ request: UNNotificationRequest, completion: @escaping () -> Void) {
    DispatchQueue.main.async {
      defer { completion() }
      if let raw = request.content.userInfo["deepLink"] as? String, let url = URL(string: raw) {
        self.inbox.receive(url)
      }
    }
  }

  private enum NotificationError: Error { case invalidArguments }

  private static func request(
    _ item: [String: Any], hide: Bool, trigger: UNNotificationTrigger?
  ) throws -> UNNotificationRequest {
    guard let id = item["id"] as? String, let channel = item["channel"] as? String,
          let deepLink = item["deepLink"] as? String,
          let title = item[hide ? "redactedTitle" : "title"] as? String,
          let body = item[hide ? "redactedBody" : "body"] as? String else {
      throw NotificationError.invalidArguments
    }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    content.threadIdentifier = channel
    content.userInfo = ["deepLink": deepLink]
    let prefix = trigger == nil ? "ubaa.push." : "ubaa.local."
    return UNNotificationRequest(identifier: prefix + id, content: content, trigger: trigger)
  }

  static func localRequests(
    _ payload: [String: Any], now: Date = Date()
  ) throws -> [UNNotificationRequest] {
    guard let items = payload["items"] as? [[String: Any]],
          let hide = payload["hideDetailsOnLockScreen"] as? Bool else {
      throw NotificationError.invalidArguments
    }
    var future: [(Date, [String: Any])] = []
    for item in items {
      guard let ms = item["fireAtMs"] as? NSNumber else { throw NotificationError.invalidArguments }
      let date = Date(timeIntervalSince1970: ms.doubleValue / 1000)
      if date > now { future.append((date, item)) }
    }
    return try future.sorted { $0.0 < $1.0 }.prefix(64).map { date, item in
      let trigger = UNTimeIntervalNotificationTrigger(
        timeInterval: max(1.0, date.timeIntervalSince(now)), repeats: false)
      return try request(item, hide: hide, trigger: trigger)
    }
  }

  static func immediateRequest(_ item: [String: Any]) throws -> UNNotificationRequest {
    guard let hide = item["hideDetailsOnLockScreen"] as? Bool else {
      throw NotificationError.invalidArguments
    }
    return try request(item, hide: hide, trigger: nil)
  }

  private var center: UNUserNotificationCenter { .current() }

  func syncLocalReminders(_ payload: [String: Any]) async throws {
    let requests = try Self.localRequests(payload)
    let previous = await center.pendingNotificationRequests()
    center.removePendingNotificationRequests(
      withIdentifiers: previous.map(\.identifier).filter { $0.hasPrefix("ubaa.local.") })
    for request in requests { try await center.add(request) }
  }

  func showImmediate(_ item: [String: Any]) async throws {
    try await center.add(Self.immediateRequest(item))
  }

  func cancelAll() async {
    let pending = await center.pendingNotificationRequests()
    center.removePendingNotificationRequests(
      withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix("ubaa.") })
    let delivered = await center.deliveredNotifications()
    center.removeDeliveredNotifications(
      withIdentifiers: delivered.map(\.request.identifier).filter { $0.hasPrefix("ubaa.") })
  }

  static func capabilities(for authorizationStatus: UNAuthorizationStatus) -> [String: Any] {
    let status: String
    switch authorizationStatus {
    case .authorized, .provisional, .ephemeral: status = "granted"
    case .denied: status = "denied"
    case .notDetermined: status = "notDetermined"
    @unknown default: status = "unsupported"
    }
    return [
      "supported": true, "permissionStatus": status, "canScheduleLocal": true,
      "supportsAgentReminder": true, "supportsBackgroundPoll": false,
    ]
  }

  func getCapabilities() async -> [String: Any] {
    let settings = await center.notificationSettings()
    return Self.capabilities(for: settings.authorizationStatus)
  }

  func requestPermission() async throws -> Bool {
    try await center.requestAuthorization(options: [.alert, .sound, .badge])
  }
}
