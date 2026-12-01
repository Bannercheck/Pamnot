import Accelerate
import AVFoundation
import UIKit
#if canImport(Speech)
import Speech

/// One listening session for PamnotMeetingPlugin (iOS 26): microphone → converter →
/// SpeechAnalyzer → paragraphs. Audio goes from the tap straight into the analyzer in memory;
/// it is never written to a file and never sent anywhere.
@available(iOS 26.0, *)
@MainActor
final class MeetingTranscription {
  struct Failure: Error {
    let code: String  // "model_unavailable" | "failed"
  }

  private struct Reading {
    let text: String
    let isFinal: Bool
    let start: CMTime
  }

  private let analyzer: SpeechAnalyzer
  private let analyzerFormat: AVAudioFormat
  private let input: AsyncStream<AnalyzerInput>.Continuation
  private let engine = AVAudioEngine()
  private let emit: ([String: Any]) -> Void
  private let onFailure: () -> Void
  private var resultsTask: Task<Void, Never>?
  private var observers: [NSObjectProtocol] = []
  private var isPaused = false
  private var isStopping = false
  /// Set once `startListening` has activated the audio session.
  private var isListening = false

  /// Downloads the language model when missing and starts the analyzer; the microphone stays
  /// closed until `startListening`. SpeechTranscriber where the device has it,
  /// DictationTranscriber otherwise. Throws `CancellationError` when its task is cancelled.
  static func prepare(
    localeID: String, emit: @escaping ([String: Any]) -> Void, onFailure: @escaping () -> Void
  ) async throws -> MeetingTranscription {
    let locale = Locale(identifier: localeID)
    let session: MeetingTranscription
    if SpeechTranscriber.isAvailable {
      guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
        throw Failure(code: "model_unavailable")
      }
      let transcriber = SpeechTranscriber(
        locale: supported, transcriptionOptions: [], reportingOptions: [.volatileResults],
        attributeOptions: [.audioTimeRange])
      session = try await MeetingTranscription(modules: [transcriber], emit: emit, onFailure: onFailure)
      session.read(transcriber.results) {
        Reading(text: String($0.text.characters), isFinal: $0.isFinal, start: $0.range.start)
      }
    } else {
      let transcriber = DictationTranscriber(
        locale: locale, contentHints: [], transcriptionOptions: [], reportingOptions: [.volatileResults],
        attributeOptions: [.audioTimeRange])
      session = try await MeetingTranscription(modules: [transcriber], emit: emit, onFailure: onFailure)
      session.read(transcriber.results) {
        Reading(text: String($0.text.characters), isFinal: $0.isFinal, start: $0.range.start)
      }
    }
    return session
  }

  /// Opens the microphone. On failure the session is already stopped.
  func startListening() async throws {
    guard !isStopping else { throw Failure(code: "failed") }
    do {
      try startAudio()
    } catch {
      await stop()
      throw Failure(code: "failed")
    }
  }

  private init(
    modules: [any SpeechModule], emit: @escaping ([String: Any]) -> Void, onFailure: @escaping () -> Void
  ) async throws {
    do {
      if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
        try await request.downloadAndInstall()
      }
    } catch {
      try Task.checkCancellation()
      throw Failure(code: "model_unavailable")
    }
    try Task.checkCancellation()
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
      throw Failure(code: "failed")
    }
    let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
    let analyzer = SpeechAnalyzer(modules: modules)
    do {
      try await analyzer.start(inputSequence: stream)
    } catch {
      continuation.finish()
      throw Failure(code: "failed")
    }
    self.analyzer = analyzer
    self.analyzerFormat = format
    self.input = continuation
    self.emit = emit
    self.onFailure = onFailure
  }

  private func read<Results: AsyncSequence>(_ results: Results, as reading: @escaping (Results.Element) -> Reading) {
    resultsTask = Task { @MainActor [weak self] in
      do {
        for try await element in results {
          self?.report(reading(element))
        }
      } catch {
        self?.resultsFailed()
      }
    }
  }

  private func report(_ reading: Reading) {
    let text = reading.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard reading.isFinal else {
      emit(["type": "partial", "text": text])
      return
    }
    guard !text.isEmpty else { return }
    let seconds = reading.start.seconds
    let milliseconds = seconds.isFinite && seconds > 0 ? Int(min(seconds, 1_000_000) * 1000) : 0
    emit(["type": "final", "text": text, "start": milliseconds])
  }

  private func resultsFailed() {
    guard !isStopping else { return }
    onFailure()
  }

  // MARK: Audio

  private func startAudio() throws {
    let audioSession = AVAudioSession.sharedInstance()
    try audioSession.setCategory(.record, mode: .default)
    try audioSession.setActive(true)
    isListening = true
    try installTap()
    engine.prepare()
    try engine.start()
    observeInterruptions()
  }

  /// Taps the microphone in its current format (it can change after a route change).
  private func installTap() throws {
    let node = engine.inputNode
    node.removeTap(onBus: 0)
    let format = node.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure(code: "failed") }
    var converter: AVAudioConverter?
    if format != analyzerFormat {
      guard let made = AVAudioConverter(from: format, to: analyzerFormat) else { throw Failure(code: "failed") }
      converter = made
    }
    let level: @Sendable (Double) -> Void = { [weak self] value in
      Task { @MainActor in self?.reportLevel(value) }
    }
    node.installTap(
      onBus: 0, bufferSize: 4096, format: format,
      block: Self.tapBlock(converter: converter, target: analyzerFormat, input: input, level: level))
  }

  /// Built outside the main actor: the engine calls the block on its own audio thread.
  nonisolated private static func tapBlock(
    converter: AVAudioConverter?, target: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation,
    level: @escaping @Sendable (Double) -> Void
  ) -> AVAudioNodeTapBlock {
    let meter = LevelMeter()
    return { buffer, _ in
      if let value = meter.sample(buffer) { level(value) }
      guard let converted = convert(buffer, with: converter, to: target) else { return }
      input.yield(AnalyzerInput(buffer: converted))
    }
  }

  nonisolated private static func convert(
    _ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter?, to format: AVAudioFormat
  ) -> AVAudioPCMBuffer? {
    guard let converter else { return buffer }
    let ratio = format.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
    var delivered = false
    var error: NSError?
    let status = converter.convert(to: output, error: &error) { _, inputStatus in
      if delivered {
        inputStatus.pointee = .noDataNow
        return nil
      }
      delivered = true
      inputStatus.pointee = .haveData
      return buffer
    }
    guard status != .error, error == nil, output.frameLength > 0 else { return nil }
    return output
  }

  private func reportLevel(_ value: Double) {
    guard !isPaused, !isStopping else { return }
    emit(["type": "level", "level": value])
  }

  private func observeInterruptions() {
    let center = NotificationCenter.default
    observers.append(center.addObserver(
      forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main
    ) { [weak self] note in
      guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
        AVAudioSession.InterruptionType(rawValue: raw) == .began
      else { return }
      MainActor.assumeIsolated { self?.interrupt() }
    })
    // A route change (headphones, Bluetooth) stops the engine: it is started again on the new input.
    observers.append(center.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.restartAfterConfigurationChange() }
    })
  }

  /// The engine stopped itself for a new input or output (it can also happen right after it starts):
  /// listening goes on with the new input's format. Only when the microphone cannot be started again
  /// does listening stop as interrupted, for the user to resume. A paused or stopping session stays as
  /// it is (resume taps the input afresh).
  private func restartAfterConfigurationChange() {
    guard !isPaused, !isStopping, !engine.isRunning else { return }
    do {
      try installTap()
      engine.prepare()
      try engine.start()
    } catch {
      interrupt()
    }
  }

  /// Pauses without resuming by itself; Dart shows that listening stopped.
  private func interrupt() {
    guard !isPaused, !isStopping else { return }
    pause()
    emit(["type": "interrupted"])
  }

  // MARK: Control

  func pause() {
    guard !isPaused, !isStopping else { return }
    isPaused = true
    engine.stop()
  }

  func resume() throws {
    guard isPaused, !isStopping else { return }
    try AVAudioSession.sharedInstance().setActive(true)
    try installTap()
    engine.prepare()
    try engine.start()
    isPaused = false
  }

  /// Finishes the last paragraph (its `final` event goes out before this returns).
  func stop() async {
    guard !isStopping else { return }
    isStopping = true
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    if isListening {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
    }
    input.finish()
    try? await analyzer.finalizeAndFinishThroughEndOfInput()
    await resultsTask?.value
    if isListening {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
  }
}

#endif

/// The microphone level, 0...1, at most ten times a second. Used only on the tap's audio thread.
private final class LevelMeter {
  private var lastReport: CFTimeInterval = 0

  func sample(_ buffer: AVAudioPCMBuffer) -> Double? {
    let now = CACurrentMediaTime()
    guard now - lastReport >= 0.1, let channels = buffer.floatChannelData, buffer.frameLength > 0 else {
      return nil
    }
    lastReport = now
    var rms: Float = 0
    vDSP_rmsqv(channels[0], 1, &rms, vDSP_Length(buffer.frameLength))
    guard rms.isFinite, rms > 0 else { return 0 }
    let decibels = 20 * log10(Double(rms))
    return min(max((decibels + 50) / 50, 0), 1)  // -50 dB → 0, 0 dB → 1
  }
}
