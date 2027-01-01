import Foundation

final class AppLaunchInbox {
  static let shared = AppLaunchInbox()
  static let channelName = "cn.edu.buaa.ubaa/app-launch"

  private var pending: String?
  private var ready = false
  private var launch: ((String) -> Void)?

  func connect(launch: @escaping (String) -> Void) {
    ready = false
    self.launch = launch
  }

  func receive(_ url: URL) {
    let raw = url.absoluteString
    guard raw.hasPrefix("ubaa://widget/open?") || raw.hasPrefix("ubaa://open?") else { return }
    if ready, let launch {
      launch(raw)
    } else {
      pending = raw
    }
  }

  func take() -> String? {
    ready = true
    let raw = pending
    pending = nil
    return raw
  }
}
