import Cocoa
import Carbon
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  static private(set) var launchedAsLoginItem = false

  override func applicationWillFinishLaunching(_ notification: Notification) {
    super.applicationWillFinishLaunching(notification)
    guard
      let event = NSAppleEventManager.shared().currentAppleEvent,
      event.eventClass == AEEventClass(kCoreEventClass),
      event.eventID == AEEventID(kAEOpenApplication)
    else {
      return
    }
    AppDelegate.launchedAsLoginItem =
      event.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem))?
      .booleanValue ?? false
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag,
       let window = sender.windows.first(where: { $0 is MainFlutterWindow }) {
      window.makeKeyAndOrderFront(nil)
      sender.activate(ignoringOtherApps: true)
    }
    return true
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
