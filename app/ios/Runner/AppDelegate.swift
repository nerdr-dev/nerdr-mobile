import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NerdrNotifications") {
      NerdrNotifications.register(with: registrar)
    }
  }
}

/// What the app's Dart cannot do through its plugins on iOS: take a
/// notification away by the key the relay gave it as apns-collapse-id,
/// which iOS uses as the notification's identifier, and set the count.
/// See lib/src/push.dart.
class NerdrNotifications: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "app.nerdr.mobile/notifications", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(NerdrNotifications(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let center = UNUserNotificationCenter.current()
    switch call.method {
    case "remove":
      if let key = call.arguments as? String {
        center.removeDeliveredNotifications(withIdentifiers: [key])
      }
      result(nil)
    case "badge":
      let count = call.arguments as? Int ?? 0
      if #available(iOS 16.0, *) {
        center.setBadgeCount(count)
      } else {
        UIApplication.shared.applicationIconBadgeNumber = count
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
