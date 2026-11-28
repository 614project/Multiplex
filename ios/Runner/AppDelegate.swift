import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Extra execution time iOS grants after Multiplex leaves the foreground while generating.
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

  /// Notification shown when iOS takes that time back (title, body and the id the Dart side uses
  /// for the status notification, so it replaces the status and is removed with it).
  private var expiryNotice: [String: Any]?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Lets flutter_local_notifications present and handle notifications.
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "io.github.project614.multiplex/background",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(nil)
        return
      }

      switch call.method {
      case "beginBackgroundTask":
        self.beginBackgroundTask(notice: call.arguments as? [String: Any])
        result(nil)
      case "endBackgroundTask":
        self.endBackgroundTask()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func beginBackgroundTask(notice: [String: Any]?) {
    expiryNotice = notice
    guard backgroundTask == .invalid else {
      return
    }

    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Multiplex generation") {
      [weak self] in
      // Called on the main thread shortly before iOS suspends the app.
      self?.showExpiryNotice()
      self?.endBackgroundTask()
    }
  }

  private func endBackgroundTask() {
    guard backgroundTask != .invalid else {
      return
    }

    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  private func showExpiryNotice() {
    guard let notice = expiryNotice,
      let title = notice["title"] as? String,
      let body = notice["body"] as? String
    else {
      return
    }

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    let identifier = (notice["id"] as? NSNumber)?.stringValue ?? "multiplex-paused"
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
  }
}
