import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var voiceEngine: VoiceEngine?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LocalLinkVoice") {
      let messenger = registrar.messenger()
      let engine = VoiceEngine()
      self.voiceEngine = engine

      let methodChannel = FlutterMethodChannel(
        name: "com.locallink/voice",
        binaryMessenger: messenger
      )
      methodChannel.setMethodCallHandler { [weak engine] call, result in
        engine?.handle(call, result: result)
      }

      let eventChannel = FlutterEventChannel(
        name: "com.locallink/voice_mic",
        binaryMessenger: messenger
      )
      eventChannel.setStreamHandler(engine)
    }
  }
}

/// Native full-duplex 16 kHz mono PCM16 voice engine for offline LAN calls on iOS.
/// Uses AVAudioEngine with Apple's hardware VoiceProcessingIO (echo cancellation +
/// noise suppression) and streams raw PCM frames over LocalLink's WebSocket.
final class VoiceEngine: NSObject, FlutterStreamHandler {
  private static let targetSampleRate: Double = 16000.0
  private static let frameSamples: Int = 320 // 20 ms at 16 kHz (640 bytes)
  private static let maxQueuedBuffers: Int = 15 // ~300 ms max playback queue

  private var audioEngine: AVAudioEngine?
  private var playerNode: AVAudioPlayerNode?
  private var playbackFormat: AVAudioFormat?
  private var eventSink: FlutterEventSink?

  private let lock = NSLock()
  private var running: Bool = false
  private var muted: Bool = false
  private var queuedBuffers: Int = 0
  private var captureBuffer: [Int16] = []
  private var resamplePos: Double = 0.0

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    lock.lock()
    self.eventSink = events
    lock.unlock()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    lock.lock()
    self.eventSink = nil
    lock.unlock()
    return nil
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "start":
      let route = (args?["route"] as? String) ?? "speaker"
      do {
        try start(route: route)
        result(true)
      } catch {
        stop()
        result(FlutterError(code: "VOICE_START", message: error.localizedDescription, details: nil))
      }

    case "stop":
      stop()
      result(true)

    case "play":
      if let typed = args?["pcm"] as? FlutterStandardTypedData {
        play(pcm: typed.data)
      }
      result(nil)

    case "setRoute":
      let route = (args?["route"] as? String) ?? "speaker"
      applyRoute(route: route)
      result(true)

    case "setMuted":
      let isMuted = (args?["muted"] as? Bool) ?? false
      lock.lock()
      muted = isMuted
      lock.unlock()
      result(true)

    case "requestMicPermission":
      AVAudioSession.sharedInstance().requestRecordPermission { granted in
        DispatchQueue.main.async {
          result(granted)
        }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start(route: String) throws {
    lock.lock()
    let alreadyRunning = running
    lock.unlock()
    if alreadyRunning {
      applyRoute(route: route)
      return
    }

    let session = AVAudioSession.sharedInstance()
    var options: AVAudioSession.CategoryOptions = [.allowBluetooth, .allowBluetoothA2DP]
    if route == "speaker" {
      options.insert(.defaultToSpeaker)
    }
    try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
    try? session.setPreferredSampleRate(Self.targetSampleRate)
    try? session.setPreferredIOBufferDuration(0.02)
    try session.setActive(true)

    let engine = AVAudioEngine()
    let inputNode = engine.inputNode
    do {
      try inputNode.setVoiceProcessingEnabled(true)
    } catch {
      // Voice processing may be unavailable on simulator; continue without failing.
    }

    guard let format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: Self.targetSampleRate,
      channels: 1,
      interleaved: false
    ) else {
      throw NSError(domain: "LocalLinkVoice", code: -1, userInfo: [
        NSLocalizedDescriptionKey: "Could not initialize 16 kHz audio format"
      ])
    }

    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)

    lock.lock()
    audioEngine = engine
    playerNode = player
    playbackFormat = format
    captureBuffer.removeAll(keepingCapacity: true)
    resamplePos = 0.0
    queuedBuffers = 0
    muted = false
    running = true
    lock.unlock()

    // Use format: nil so the tap always matches the active hardware format without throwing.
    inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
      self?.processInputBuffer(buffer)
    }

    engine.prepare()
    try engine.start()
    player.play()
    if route == "speaker" {
      try? session.overrideOutputAudioPort(.speaker)
    } else {
      try? session.overrideOutputAudioPort(.none)
    }
  }

  private func processInputBuffer(_ buffer: AVAudioPCMBuffer) {
    lock.lock()
    let active = running
    let isMuted = muted
    lock.unlock()
    guard active, !isMuted else { return }

    let frameCount = Int(buffer.frameLength)
    guard frameCount > 0, let channelData = buffer.floatChannelData else { return }

    let samples = channelData[0]
    let srcRate = buffer.format.sampleRate
    guard srcRate > 0 else { return }

    let step = srcRate / Self.targetSampleRate
    var outFrames: [Data] = []

    lock.lock()
    var pos = resamplePos
    while pos < Double(frameCount) {
      let idx = Int(pos)
      let frac = Float(pos - Double(idx))
      let s0 = samples[idx]
      let s1 = (idx + 1 < frameCount) ? samples[idx + 1] : s0
      let interp = s0 + frac * (s1 - s0)
      let clamped = max(-1.0, min(1.0, interp))
      let scaled = Int16(clamped * 32767.0)
      captureBuffer.append(scaled)
      pos += step

      if captureBuffer.count >= Self.frameSamples {
        var bytes = Data(capacity: Self.frameSamples * 2)
        for i in 0..<Self.frameSamples {
          let v = UInt16(bitPattern: captureBuffer[i])
          bytes.append(UInt8(v & 0xFF))
          bytes.append(UInt8((v >> 8) & 0xFF))
        }
        captureBuffer.removeFirst(Self.frameSamples)
        outFrames.append(bytes)
      }
    }
    resamplePos = pos - Double(frameCount)
    let sink = eventSink
    lock.unlock()

    if let sink = sink, !outFrames.isEmpty {
      DispatchQueue.main.async {
        for frame in outFrames {
          sink(FlutterStandardTypedData(bytes: frame))
        }
      }
    }
  }

  private func play(pcm: Data) {
    let sampleCount = pcm.count / 2
    guard sampleCount > 0 else { return }

    lock.lock()
    let active = running
    let player = playerNode
    let format = playbackFormat
    let currentQueued = queuedBuffers
    if active && currentQueued < Self.maxQueuedBuffers {
      queuedBuffers += 1
    }
    lock.unlock()

    guard active, let player = player, let format = format,
          currentQueued < Self.maxQueuedBuffers else {
      return
    }

    guard let pcmBuf = AVAudioPCMBuffer(
      pcmFormat: format,
      frameCapacity: AVAudioFrameCount(sampleCount)
    ), let dst = pcmBuf.floatChannelData?[0] else {
      lock.lock()
      queuedBuffers = max(0, queuedBuffers - 1)
      lock.unlock()
      return
    }

    pcmBuf.frameLength = AVAudioFrameCount(sampleCount)
    pcm.withUnsafeBytes { raw in
      let bytes = raw.bindMemory(to: UInt8.self)
      for i in 0..<sampleCount {
        let lo = UInt16(bytes[i * 2])
        let hi = UInt16(bytes[i * 2 + 1])
        let sample = Int16(bitPattern: lo | (hi << 8))
        dst[i] = Float(sample) / 32768.0
      }
    }

    player.scheduleBuffer(pcmBuf) { [weak self] in
      guard let self = self else { return }
      self.lock.lock()
      self.queuedBuffers = max(0, self.queuedBuffers - 1)
      self.lock.unlock()
    }

    if !player.isPlaying {
      player.play()
    }
  }

  private func applyRoute(route: String) {
    // Only override output port while AVAudioEngine is running; re-calling setCategory
    // mid-call resets Apple's VoiceProcessingIO hardware echo cancellation.
    let session = AVAudioSession.sharedInstance()
    do {
      if route == "speaker" {
        try session.overrideOutputAudioPort(.speaker)
      } else {
        try session.overrideOutputAudioPort(.none)
      }
    } catch {
      // Ignore transient route errors if headset is disconnecting.
    }
  }

  private func stop() {
    lock.lock()
    let wasActive = running || audioEngine != nil
    running = false
    let engine = audioEngine
    let player = playerNode
    audioEngine = nil
    playerNode = nil
    playbackFormat = nil
    captureBuffer.removeAll(keepingCapacity: false)
    resamplePos = 0.0
    queuedBuffers = 0
    lock.unlock()

    guard wasActive else { return }
    engine?.inputNode.removeTap(onBus: 0)
    player?.stop()
    engine?.stop()
    try? AVAudioSession.sharedInstance().setActive(
      false,
      options: [.notifyOthersOnDeactivation]
    )
  }
}
