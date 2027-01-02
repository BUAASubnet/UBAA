import Flutter

final class NotificationsPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let launch = FlutterMethodChannel(
      name: AppLaunchInbox.channelName, binaryMessenger: registrar.messenger())
    AppLaunchInbox.shared.connect { launch.invokeMethod("launch", arguments: $0) }
    launch.setMethodCallHandler { call, result in
      if call.method == "take" {
        result(AppLaunchInbox.shared.take())
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    registrar.addMethodCallDelegate(
      NotificationsPlugin(), channel: FlutterMethodChannel(
        name: "cn.edu.buaa.ubaa/notifications", binaryMessenger: registrar.messenger()))
  }

  private static let grantQueue = DispatchQueue(
    label: "cn.edu.buaa.ubaa.notifications-grant",
    qos: .userInitiated
  )
  // 按通道调用顺序完成替换、授权同步和撤销，避免退出账号后旧请求继续入队。
  private static var lastOperation: Task<Void, Never>?

  private static func runOnGrantQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      grantQueue.async {
        do {
          continuation.resume(returning: try work())
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let presenter = NotificationPresenter.shared
    switch call.method {
    case "getCapabilities":
      Task { @MainActor in
        result(await presenter.getCapabilities())
      }
      return
    case "requestPermission":
      Task { @MainActor in
        do {
          result(try await presenter.requestPermission())
        } catch {
          result(FlutterError(code: "notification_failed", message: "系统通知操作失败", details: nil))
        }
      }
      return
    case "syncLocalReminders", "cancelAll", "syncBackgroundGrant", "revokeBackgroundGrant":
      break
    default:
      result(FlutterMethodNotImplemented)
      return
    }

    let previous = Self.lastOperation
    Self.lastOperation = Task { @MainActor in
      await previous?.value
      let args = call.arguments as? [String: Any] ?? [:]
      do {
        switch call.method {
        case "syncLocalReminders":
          try await presenter.syncLocalReminders(args)
          result(nil)
        case "cancelAll":
          await BackgroundPollManager.shared.waitForPendingPresentations()
          await presenter.cancelAll()
          result(nil)
        case "syncBackgroundGrant":
          guard let accountId = args["accountId"] as? String,
                let configDir = args["configDir"] as? String else {
            throw BackgroundPollManager.ManagerError.invalidArguments
          }
          let grantJson = args["grantJson"] as? String ?? ""
          let enabled = args["enabled"] as? Bool ?? false
          let intervalMinutes = (args["intervalMinutes"] as? NSNumber)?.intValue ?? 30
          let scheduled = try await Self.runOnGrantQueue {
            try BackgroundPollManager.shared.syncBackgroundGrant(
              accountId: accountId,
              configDir: configDir,
              grantJson: grantJson,
              enabled: enabled,
              intervalMinutes: intervalMinutes
            )
          }
          result(scheduled)
        case "revokeBackgroundGrant":
          guard let accountId = args["accountId"] as? String,
                let configDir = args["configDir"] as? String else {
            throw BackgroundPollManager.ManagerError.invalidArguments
          }
          let clearForeignActive = args["clearForeignActive"] as? Bool ?? false
          try await Self.runOnGrantQueue {
            try BackgroundPollManager.shared.revokeBackgroundGrant(
              accountId: accountId,
              configDir: configDir,
              clearForeignActive: clearForeignActive
            )
          }
          result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      } catch {
        result(FlutterError(code: "notification_failed", message: "系统通知操作失败", details: nil))
      }
    }
  }
}
