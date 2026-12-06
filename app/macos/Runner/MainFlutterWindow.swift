import Cocoa
import FlutterMacOS
import ServiceManagement

class MainFlutterWindow: NSWindow {
  private var startupChannel: FlutterMethodChannel?
  private var fileChannel: FlutterMethodChannel?
  private var nativePasteChannel: FlutterMethodChannel?
  private var nativePasteEnabled = false

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if nativePasteEnabled,
       event.type == .keyDown,
       modifiers.contains(.command),
       !modifiers.contains(.shift),
       !modifiers.contains(.option),
       !modifiers.contains(.control),
       event.charactersIgnoringModifiers?.lowercased() == "v" {
      nativePasteChannel?.invokeMethod("paste", arguments: nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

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

    fileChannel = FlutterMethodChannel(
      name: "site.yeomai.yeomaiSync/files",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    fileChannel?.setMethodCallHandler { call, result in
      guard
        let arguments = call.arguments as? [String: Any],
        let path = arguments["path"] as? String
      else {
        result(FlutterError(code: "invalid_argument", message: nil, details: nil))
        return
      }
      let url = URL(fileURLWithPath: path)
      guard FileManager.default.fileExists(atPath: path) else {
        result(
          FlutterError(
            code: "local_file_missing",
            message: "本地文件已被清理，请重新下载",
            details: nil
          )
        )
        return
      }
      switch call.method {
      case "openFile":
        result(NSWorkspace.shared.open(url))
      case "revealInFinder":
        NSWorkspace.shared.activateFileViewerSelecting([url])
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    nativePasteChannel = FlutterMethodChannel(
      name: "site.yeomai.yeomaiSync/native_paste",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    nativePasteChannel?.setMethodCallHandler { [weak self] call, result in
      guard call.method == "setEnabled" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let enabled = call.arguments as? Bool else {
        result(FlutterError(code: "invalid_argument", message: nil, details: nil))
        return
      }
      self?.nativePasteEnabled = enabled
      result(nil)
    }

    super.awakeFromNib()
  }
}
