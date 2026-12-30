import AVFoundation
import CoreAudio
import Cocoa
import FlutterMacOS
import ServiceManagement

class MainFlutterWindow: NSWindow {
  private let micOutput = MicOutput()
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
    micOutput.register(flutterViewController.engine.binaryMessenger)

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

private final class MicOutput {
  private var preview: MicOutput?
  private let local: Bool
  init(local: Bool = false) { self.local = local }
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
  private var queued = 0
  private var rendered = 0
  private var dropped = 0
  private var recoveries = 0
  private var lastProgress: TimeInterval = 0
  private var lastRecovery: TimeInterval = 0
  private var outputID = AudioDeviceID(0)

  private func routeMatches() -> Bool {
    guard let unit = engine?.outputNode.audioUnit else { return false }
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout.size(ofValue: id))
    return AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
      kAudioUnitScope_Global, 0, &id, &size) == noErr && id == outputID
  }
  private var channel: FlutterMethodChannel?

  func register(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "yeomai/audio", binaryMessenger: messenger)
    channel?.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      do {
        switch call.method {
        case "available": return result(self.virtualDevice() != nil)
        case "preview":
          self.preview?.stop()
          self.preview = nil
          if call.arguments as? Bool == true {
            let output = MicOutput(local: true)
            try output.start()
            self.preview = output
          }
        case "start":
          self.rendered = 0
          self.dropped = 0
          self.recoveries = 0
          self.lastRecovery = 0
          try self.start()
        case "stats":
          return result([self.rendered, self.dropped, self.recoveries])
        case "restart": try self.start()
        case "stop":
          self.preview?.stop()
          self.preview = nil
          self.stop()
        case "write":
          if let data = call.arguments as? FlutterStandardTypedData {
            try self.write(data.data)
            do { try self.preview?.write(data.data) }
            catch {
              self.preview?.stop()
              self.preview = nil
              return result(false)
            }
          }
        default: return result(FlutterMethodNotImplemented)
        }
        result(nil)
      } catch {
        if call.method != "preview" { self.stop() }
        result(FlutterError(code: "output", message: error.localizedDescription, details: nil))
      }
    }
  }

  private func virtualDevice() -> AudioDeviceID? {
    var key = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    let system = AudioObjectID(kAudioObjectSystemObject)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr, size > 0 else { return nil }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(system, &key, 0, nil, &size, &ids) == noErr else { return nil }
    key.mSelector = kAudioObjectPropertyName
    for id in ids {
      var value: Unmanaged<CFString>?
      size = UInt32(MemoryLayout.size(ofValue: value))
      if AudioObjectGetPropertyData(id, &key, 0, nil, &size, &value) == noErr,
         let name = value?.takeRetainedValue(), name as String == "BlackHole 2ch" { return id }
    }
    return nil
  }

  private func start() throws {
    stop()
    let audio = AVAudioEngine()
    guard let unit = audio.outputNode.audioUnit else { throw NSError(domain: "audio", code: 1) }
    var device = AudioDeviceID(0)
    if local {
      var size = UInt32(MemoryLayout.size(ofValue: device))
      guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
        kAudioUnitScope_Global, 0, &device, &size) == noErr,
        device != 0, device != virtualDevice() else { throw NSError(domain: "preview", code: 1) }
    } else {
      guard let target = virtualDevice() else { throw NSError(domain: "BlackHole", code: 1) }
      device = target
    }
    guard
      AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
        0, &device, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    else { throw NSError(domain: "BlackHole", code: 1) }
    let node = AVAudioPlayerNode()
    audio.attach(node)
    audio.connect(node, to: audio.mainMixerNode, format: format)
    try audio.start()
    outputID = device
    engine = audio
    player = node
    guard routeMatches() else { stop(); throw NSError(domain: "BlackHole", code: 3) }
    lastProgress = ProcessInfo.processInfo.systemUptime
    node.play()
  }

  private func stop() {
    player?.stop()
    engine?.stop()
    player = nil
    engine = nil
    queued = 0
  }

  private func write(_ bytes: Data) throws {
    let now = ProcessInfo.processInfo.systemUptime
    let stalled = queued > 0 && now - lastProgress > 0.8
    if stalled || engine?.isRunning != true || player?.isPlaying != true || !routeMatches() {
      guard !local, now - lastRecovery > 1 else { throw NSError(domain: "BlackHole", code: 4) }
      lastRecovery = now
      recoveries += 1
      try start()
    }
    guard let node = player else { throw NSError(domain: "audio", code: 2) }
    guard queued < 5 else { dropped += 1; return }
    if queued == 0 { lastProgress = now }
    let count = bytes.count / 2
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
      let samples = buffer.floatChannelData else { return }
    buffer.frameLength = AVAudioFrameCount(count)
    bytes.withUnsafeBytes { raw in
      for i in 0..<count {
        samples[0][i] = Float(Int16(bitPattern: UInt16(raw[i*2]) | UInt16(raw[i*2+1]) << 8)) / 32768
      }
    }
    queued += 1
    node.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { [weak self, weak node] _ in
      DispatchQueue.main.async {
        if let self, let node, node === self.player {
          self.queued -= 1
          self.rendered += 1
          self.lastProgress = ProcessInfo.processInfo.systemUptime
        }
      }
    }
  }
}
