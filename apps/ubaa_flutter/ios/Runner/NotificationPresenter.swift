import Foundation
import UserNotifications

final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
  static let categoryIdentifier = "ubaa.notification"
  static let shared = NotificationPresenter(inbox: .shared)

  struct CenterAdapter {
    let pendingIdentifiers: () async -> [String]
    let deliveredIdentifiers: () async -> [String]
    let add: (UNNotificationRequest) async throws -> Void
    let removePending: ([String]) -> Void
    let removeDelivered: ([String]) -> Void

    static func live(_ center: UNUserNotificationCenter = .current()) -> CenterAdapter {
      CenterAdapter(
        pendingIdentifiers: { await center.pendingNotificationRequests().map(\.identifier) },
        deliveredIdentifiers: { await center.deliveredNotifications().map(\.request.identifier) },
        add: { try await center.add($0) },
        removePending: { center.removePendingNotificationRequests(withIdentifiers: $0) },
        removeDelivered: { center.removeDeliveredNotifications(withIdentifiers: $0) }
      )
    }
  }

  private let inbox: AppLaunchInbox
  private let centerAdapter: CenterAdapter?

  init(inbox: AppLaunchInbox, centerAdapter: CenterAdapter? = nil) {
    self.inbox = inbox
    self.centerAdapter = centerAdapter
  }

  private var resolvedCenter: CenterAdapter {
    centerAdapter ?? .live()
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
    _ item: [String: Any], trigger: UNNotificationTrigger?
  ) throws -> UNNotificationRequest {
    guard let id = item["id"] as? String, let channel = item["channel"] as? String,
          let deepLink = item["deepLink"] as? String,
          let title = item["title"] as? String,
          let body = item["body"] as? String else {
      throw NotificationError.invalidArguments
    }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.categoryIdentifier = Self.categoryIdentifier
    content.sound = .default
    content.threadIdentifier = channel
    content.userInfo = ["deepLink": deepLink]
    let prefix = trigger == nil ? "ubaa.push." : "ubaa.local."
    return UNNotificationRequest(identifier: prefix + id, content: content, trigger: trigger)
  }

  static func localRequests(
    _ payload: [String: Any], now: Date = Date()
  ) throws -> [UNNotificationRequest] {
    guard let items = payload["items"] as? [[String: Any]] else {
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
      return try request(item, trigger: trigger)
    }
  }

  static func immediateRequest(_ item: [String: Any]) throws -> UNNotificationRequest {
    try request(item, trigger: nil)
  }

  private var center: UNUserNotificationCenter { .current() }

  func syncLocalReminders(_ payload: [String: Any]) async throws {
    let requests = try Self.localRequests(payload)
    let adapter = resolvedCenter
    let previousIds = await adapter.pendingIdentifiers().filter { $0.hasPrefix("ubaa.local.") }
    let desiredIds = Set(requests.map(\.identifier))
    var firstError: Error?
    for request in requests {
      do {
        try await adapter.add(request)
      } catch {
        if firstError == nil { firstError = error }
      }
    }
    let stale = previousIds.filter { !desiredIds.contains($0) }
    if !stale.isEmpty {
      adapter.removePending(stale)
    }
    if let firstError {
      throw firstError
    }
  }

  func showImmediate(_ item: [String: Any]) async throws {
    try await resolvedCenter.add(Self.immediateRequest(item))
  }

  func cancelAll() async {
    let adapter = resolvedCenter
    let pending = await adapter.pendingIdentifiers().filter { $0.hasPrefix("ubaa.") }
    if !pending.isEmpty { adapter.removePending(pending) }
    let delivered = await adapter.deliveredIdentifiers().filter { $0.hasPrefix("ubaa.") }
    if !delivered.isEmpty { adapter.removeDelivered(delivered) }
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
      "supportsAgentReminder": true, "supportsBackgroundPoll": true,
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
