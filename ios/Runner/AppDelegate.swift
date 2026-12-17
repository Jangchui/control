import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var nativeChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "control.bridge/native",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "checkPermissions":
        result([
          "localNetwork": true,
          "accessibility": false,
          "notifications": false,
          "screenCapture": false,
        ])
      case "device.brightness":
        if let level = args?["level"] as? Double {
          UIScreen.main.brightness = CGFloat(max(0.0, min(1.0, level)))
        }
        result(nil)
      case "input.pointerMove", "input.pointerClick", "input.scroll", "input.keyEvent", "input.text":
        result(
          FlutterError(
            code: "UNSUPPORTED",
            message: "Stock iOS does not permit remote UI input injection.",
            details: nil
          )
        )
      default:
        result(nil)
      }
    }
    nativeChannel = channel
  }
}
