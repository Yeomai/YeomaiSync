import Cocoa
import FlutterMacOS
import ServiceManagement

class MainFlutterWindow: NSWindow {
  private var startupChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    startupChannel = FlutterMethodChannel(
      name: "site.yeomai.yeomaiSync/startup",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    startupChannel?.setMethodCallHandler { call, result in
      guard #available(macOS 13.0, *) else {
        result(false)
        return
      }
      let service = SMAppService.mainApp
      switch call.method {
      case "launchedAtLogin":
        result(AppDelegate.launchedAsLoginItem)
      case "isEnabled":
        result(service.status == .enabled)
      case "setEnabled":
        guard
          let arguments = call.arguments as? [String: Any],
          let enabled = arguments["enabled"] as? Bool
        else {
          result(FlutterError(code: "invalid_argument", message: nil, details: nil))
          return
        }
        do {
          if enabled {
            try service.register()
          } else {
            try service.unregister()
          }
          result(service.status == .enabled)
        } catch {
          result(
            FlutterError(
              code: "launch_at_startup_failed",
              message: error.localizedDescription,
              details: nil
            )
          )
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
