import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let response = connectionOptions.notificationResponse {
      StudyNotifications.shared.receive(response)
    }
    for context in connectionOptions.urlContexts {
      ScheduleWidgetPlugin.receiveLaunch(context.url)
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    for context in URLContexts {
      ScheduleWidgetPlugin.receiveLaunch(context.url)
    }
    super.scene(scene, openURLContexts: URLContexts)
  }
}
