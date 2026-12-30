import AVFoundation
import Speech
import UIKit

enum VoicePinRecorderError: Error {
    case unsupported
}

/// Accumulates the latest transcript from a speech backend. Lock-protected
/// because recognition callbacks arrive off the main thread.
final class VoicePinTextBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = ""

    func update(_ text: String) {
        lock.lock()
        stored = text
        lock.unlock()
    }

    var value: String {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

/// One live on-device speech session using the iOS 26 SpeechAnalyzer stack:
/// microphone audio flows through `AnalyzerInputConverter` into the
/// analyzer while transcriber results stream back as text. The whole
/// pipeline is built from Apple's documented analysis sequence.
@available(iOS 26, *)
final class AnalyzerSpeechSession {
    private let engine = AVAudioEngine()
    private let analyzer: SpeechAnalyzer
    private let converter: AnalyzerInputConverter
    private let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
    private let analysis: Task<Double?, Error>
    private let results: Task<Void, Never>
    private let text = VoicePinTextBuffer()

    init() async throws {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw VoicePinRecorderError.unsupported
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installation.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        let converter = try AnalyzerInputConverter(analyzerFormat: analyzerFormat)
        let (inputStream, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream()

        let input = engine.inputNode
        let tapFormat = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: tapFormat) { buffer, _ in
            guard let inputs = try? converter.convert(buffer, at: nil) else { return }
            for converted in inputs { inputContinuation.yield(converted) }
        }
        let analysis = Task { [analyzer] in
            try await analyzer.analyzeSequence(inputStream)
        }
        let results = Task { [transcriber, text] in
            do {
                for try await result in transcriber.results {
                    text.update(String(result.text.characters))
                }
            } catch {
                // Transcription ended early; finish() returns what was
                // captured. Nothing leaves the device.
            }
        }

        self.analyzer = analyzer
        self.converter = converter
        self.inputContinuation = inputContinuation
        self.analysis = analysis
        self.results = results
        engine.prepare()
        try engine.start()
    }

    /// Stops the microphone, finalizes the analysis, and returns the final
    /// on-device transcript.
    func finish() async -> String {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let flushed = try? converter.flush() {
            for converted in flushed { inputContinuation.yield(converted) }
        }
        inputContinuation.finish()
        if let sampleTime = try? await analysis.value, let lastSampleTime = sampleTime {
            try? await analyzer.finalizeAndFinish(through: lastSampleTime)
        } else {
            try? await analyzer.cancelAndFinishNow()
        }
        _ = await results.value
        return text.value
    }
}

/// One live on-device speech session through `SFSpeechRecognizer` with
/// `requiresOnDeviceRecognition` enforced on both the recognizer and the
/// request. Used before iOS 26.
final class FallbackSpeechSession {
    private let engine = AVAudioEngine()
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let task: SFSpeechRecognitionTask
    private let text = VoicePinTextBuffer()

    init() throws {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw VoicePinRecorderError.unsupported
        }
        recognizer.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try audioSession.setActive(true)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [request] buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        try engine.start()
        task = recognizer.recognitionTask(with: request) { [text] result, error in
            // Recognition failures land here; finish() returns whatever was
            // transcribed before the failure, and never propagates a
            // partially spoken pin as final text without a stop.
            _ = error
            if let result {
                text.update(result.bestTranscript.formattedString)
            }
        }
    }

    /// Stops the microphone and drains the final result with a bounded
    /// wait, so a stalled recognizer can never hang a stop.
    func finish() async -> String {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        request.endAudio()
        let deadline = ContinuousClock.now + .seconds(3)
        while task.state != .completed && task.state != .cancelled && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if task.state != .completed && task.state != .cancelled {
            task.finish()
        }
        try? AVAudioSession.sharedInstance().setActive(
            false, options: [.notifyOthersOnDeactivation])
        return text.value
    }
}

/// Records one numbered voice pin: microphone audio transcribed on device,
/// either through SpeechAnalyzer and SpeechTranscriber (iOS 26) when
/// available or the clean SFSpeechRecognizer fallback. Every Obj-C and
/// Speech completion callback lives in a nonisolated scope, so none can
/// inherit MainActor isolation on a background queue.
@MainActor
final class VoicePinRecorder: ObservableObject {
    enum State: Equatable {
        case idle
        case recording
        case denied
        case unavailable
    }

    @Published private(set) var state: State = .idle

    private var session: (any AnyObject)?

    /// Starts a recording, requesting microphone and speech permission
    /// first. When either is denied the recorder reports `denied` and
    /// records nothing.
    func start() async {
        guard state != .recording else { return }
        guard await VoicePinPermissions.request() else {
            state = .denied
            return
        }
        do {
            if #available(iOS 26, *) {
                session = try await AnalyzerSpeechSession()
            } else {
                session = try FallbackSpeechSession()
            }
            state = .recording
        } catch {
            session = nil
            state = .unavailable
        }
    }

    /// Stops the recording and returns the final on-device transcript.
    func stop() async -> String? {
        guard state == .recording else { return nil }
        state = .idle
        let current = session
        session = nil
        if #available(iOS 26, *), let analyzerSession = current as? AnalyzerSpeechSession {
            return await analyzerSession.finish()
        }
        if let fallback = current as? FallbackSpeechSession {
            return await fallback.finish()
        }
        return nil
    }

    /// Discards the recording without transcribing further.
    func cancel() {
        session = nil
        state = .idle
    }
}

/// Microphone and speech recognition permission requests.
@MainActor
enum VoicePinPermissions {
    /// Both permissions are required before any capture starts.
    static func request() async -> Bool {
        guard await AVAudioApplication.requestRecordPermission() else { return false }
        return await requestSpeechAuthorization() == .authorized
    }

    /// Wraps the Obj-C speech authorization completion in a nonisolated
    /// async helper so the callback never inherits MainActor isolation.
    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
}
