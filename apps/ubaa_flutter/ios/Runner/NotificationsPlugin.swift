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

  // 按通道调用顺序完成替换和撤销，避免退出账号后旧请求继续入队。
  private static var lastOperation: Task<Void, Never>?

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let previous = Self.lastOperation
    Self.lastOperation = Task { @MainActor in
      await previous?.value
      let presenter = NotificationPresenter.shared
      let args = call.arguments as? [String: Any] ?? [:]
      do {
        switch call.method {
        case "getCapabilities": result(await presenter.getCapabilities())
        case "requestPermission": result(try await presenter.requestPermission())
        case "syncLocalReminders":
          try await presenter.syncLocalReminders(args)
          result(nil)
        case "showImmediate":
          try await presenter.showImmediate(args)
          result(nil)
        case "cancelAll":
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
          let scheduled = try BackgroundPollManager.shared.syncBackgroundGrant(
            accountId: accountId,
            configDir: configDir,
            grantJson: grantJson,
            enabled: enabled,
            intervalMinutes: intervalMinutes
          )
          result(scheduled)
        case "revokeBackgroundGrant":
          guard let accountId = args["accountId"] as? String,
                let configDir = args["configDir"] as? String else {
            throw BackgroundPollManager.ManagerError.invalidArguments
          }
          let clearForeignActive = args["clearForeignActive"] as? Bool ?? false
          try BackgroundPollManager.shared.revokeBackgroundGrant(
            accountId: accountId,
            configDir: configDir,
            clearForeignActive: clearForeignActive
          )
          result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      } catch {
        result(FlutterError(code: "notification_failed", message: "系统通知操作失败", details: nil))
      }
    }
  }
}
