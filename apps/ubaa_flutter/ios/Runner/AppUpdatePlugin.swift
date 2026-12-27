import Flutter
import StoreKit
import UIKit

final class AppUpdatePlugin: NSObject, FlutterPlugin, SKStoreProductViewControllerDelegate {
  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.addMethodCallDelegate(AppUpdatePlugin(), channel: FlutterMethodChannel(
      name: "cn.edu.buaa.ubaa/app-update", binaryMessenger: registrar.messenger()))
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "openStoreCard" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any],
      let raw = args["appStoreId"] as? String,
      raw.utf8.allSatisfy({ (48...57).contains($0) }),
      let id = UInt64(raw), id > 0 else {
      result(false)
      return
    }
    DispatchQueue.main.async {
      let product = SKStoreProductViewController()
      product.delegate = self
      product.loadProduct(withParameters: [
        SKStoreProductParameterITunesItemIdentifier: NSNumber(value: id)
      ]) { loaded, _ in
        DispatchQueue.main.async {
          guard loaded, let presenter = self.presenter() else {
            result(false)
            return
          }
          presenter.present(product, animated: true) { result(true) }
        }
      }
    }
  }

  private func presenter() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    guard var top = window?.rootViewController else { return nil }
    while true {
      if let presented = top.presentedViewController {
        top = presented
      } else if let visible = (top as? UINavigationController)?.visibleViewController {
        top = visible
      } else if let selected = (top as? UITabBarController)?.selectedViewController {
        top = selected
      } else {
        return top.viewIfLoaded?.window != nil && !top.isBeingDismissed ? top : nil
      }
    }
  }

  func productViewControllerDidFinish(_ viewController: SKStoreProductViewController) {
    viewController.dismiss(animated: true)
  }
}
