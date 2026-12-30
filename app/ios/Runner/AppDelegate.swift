import AVFoundation
import Flutter
import UIKit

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
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "YeomaiAudio") {
      PhoneMic.register(with: registrar)
    }
  }
}

private final class PhoneMic: NSObject, FlutterPlugin {
  private var engine: AVAudioEngine?
  private let channel: FlutterMethodChannel

  init(_ channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    NotificationCenter.default.addObserver(self, selector: #selector(interrupted),
      name: AVAudioSession.interruptionNotification, object: nil)
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "yeomai/audio", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(PhoneMic(channel), channel: channel)
  }

  @objc private func interrupted() {
    DispatchQueue.main.async {
      if self.engine != nil { self.channel.invokeMethod("failure", arguments: nil) }
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "permission":
      AVAudioSession.sharedInstance().requestRecordPermission { granted in
        DispatchQueue.main.async {
          if granted { result(nil) }
          else { result(FlutterError(code: "denied", message: nil, details: nil)) }
        }
      }
    case "start":
      do { try start(); result(nil) }
      catch { stop(); result(FlutterError(code: "audio", message: error.localizedDescription, details: nil)) }
    case "stop": stop(); result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func stop() {
    engine?.stop()
    engine?.inputNode.removeTap(onBus: 0)
    engine = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func start() throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .measurement)
    try session.setPreferredIOBufferDuration(0.02)
    try session.setActive(true)
    let audio = AVAudioEngine()
    let node = audio.inputNode
    let source = node.outputFormat(forBus: 0)
    guard source.sampleRate > 0, source.channelCount > 0,
      let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
        channels: 1, interleaved: true),
      let converter = AVAudioConverter(from: source, to: target)
    else { throw NSError(domain: "audio", code: 1) }
    engine = audio
    node.installTap(onBus: 0, bufferSize: 960, format: source) { [weak self, weak audio] buffer, _ in
      let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16000 / source.sampleRate)) + 32
      guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
      var supplied = false
      var error: NSError?
      converter.convert(to: out, error: &error) { _, status in
        if supplied { status.pointee = .noDataNow; return nil }
        supplied = true
        status.pointee = .haveData
        return buffer
      }
      guard let samples = out.int16ChannelData, out.frameLength > 0 else { return }
      let data = Data(bytes: samples[0], count: Int(out.frameLength) * 2)
      DispatchQueue.main.async {
        guard let self, let audio, self.engine === audio else { return }
        self.channel.invokeMethod("pcm", arguments: FlutterStandardTypedData(bytes: data))
      }
    }
    try audio.start()
  }
}
