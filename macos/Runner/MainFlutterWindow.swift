import ApplicationServices
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var nativeChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerNativeBridge(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  private func registerNativeBridge(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "control.bridge/native",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "checkPermissions":
        result([
          "localNetwork": true,
          "accessibility": AXIsProcessTrusted(),
          "notifications": true,
          "screenCapture": true,
        ])
      case "input.pointerMove":
        let dx = (args?["dx"] as? Double) ?? 0
        let dy = (args?["dy"] as? Double) ?? 0
        if let current = CGEvent(source: nil)?.location {
          let next = CGPoint(x: current.x + dx, y: current.y + dy)
          CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: next, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        result(nil)
      case "input.pointerClick":
        let button = (args?["button"] as? String) ?? "left"
        let action = (args?["action"] as? String) ?? "tap"
        if let current = CGEvent(source: nil)?.location {
          let (downType, upType, cgButton): (CGEventType, CGEventType, CGMouseButton) = {
            switch button {
            case "right":
              return (.rightMouseDown, .rightMouseUp, .right)
            case "middle":
              return (.otherMouseDown, .otherMouseUp, .center)
            default:
              return (.leftMouseDown, .leftMouseUp, .left)
            }
          }()
          if action != "up" {
            CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: current, mouseButton: cgButton)?.post(tap: .cghidEventTap)
          }
          if action != "down" {
            CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: current, mouseButton: cgButton)?.post(tap: .cghidEventTap)
          }
        }
        result(nil)
      case "input.scroll":
        let dy = Int32(((args?["dy"] as? Double) ?? 0).rounded())
        let dx = Int32(((args?["dx"] as? Double) ?? 0).rounded())
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)?.post(tap: .cghidEventTap)
        result(nil)
      case "input.text":
        if let text = args?["text"] as? String {
          let utf16 = Array(text.utf16)
          let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
          down?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
          down?.post(tap: .cghidEventTap)
          let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
          up?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
          up?.post(tap: .cghidEventTap)
        }
        result(nil)
      default:
        result(nil)
      }
    }
    nativeChannel = channel
  }
}
