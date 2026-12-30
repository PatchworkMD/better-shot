import AVFoundation
import Combine
import Foundation
import Speech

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

/// Runs a single on-device speech request and owns its microphone tap.
@MainActor
private final class SpeechSession {
    private let engine = AVAudioEngine()
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let recognizer: SFSpeechRecognizer
    private let task: SFSpeechRecognitionTask
    private let text = VoicePinTextBuffer()
    private var isCapturing = true

    init() throws {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw VoicePinRecorderError.unsupported
        }
        self.recognizer = recognizer
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement)
        try audioSession.setActive(true)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            Self.deactivateAudioSession()
            throw VoicePinRecorderError.unsupported
        }

        Self.installTap(on: input, format: format, request: request)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            Self.deactivateAudioSession()
            throw error
        }
        task = Self.recognize(with: recognizer, request: request, text: text)
    }

    func finish() async -> String {
        stopCapture()
        request.endAudio()
        let deadline = ContinuousClock.now + .seconds(3)
        while task.state != .completed && ContinuousClock.now < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if task.state != .completed {
            task.cancel()
        }
        return text.value
    }

    func cancel() {
        stopCapture()
        task.cancel()
    }

    private func stopCapture() {
        guard isCapturing else { return }
        isCapturing = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        Self.deactivateAudioSession()
    }

    private static func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // Create AVFoundation and Speech callbacks outside MainActor isolation.
    nonisolated private static func installTap(
        on input: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    nonisolated private static func recognize(
        with recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        text: VoicePinTextBuffer
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, _ in
            if let result {
                text.update(result.bestTranscription.formattedString)
            }
        }
    }
}

@MainActor
final class VoicePinRecorder: ObservableObject {
    enum State: Equatable {
        case idle
        case recording
        case denied
        case unavailable
    }

    @Published private(set) var state: State = .idle

    private var session: SpeechSession?
    private var permissionRequestID: UUID?

    /// Starts a recording, requesting microphone and speech permission
    /// first. When either is denied the recorder reports `denied` and
    /// records nothing.
    func start() async {
        guard session == nil, permissionRequestID == nil else { return }
        let requestID = UUID()
        permissionRequestID = requestID
        let granted = await VoicePinPermissions.request()
        guard permissionRequestID == requestID else { return }
        permissionRequestID = nil
        guard granted else {
            state = .denied
            return
        }
        do {
            session = try SpeechSession()
            state = .recording
        } catch {
            state = .unavailable
        }
    }

    /// Stops the recording and returns the final on-device transcript.
    func stop() async -> String? {
        guard state == .recording, let current = session else { return nil }
        state = .idle
        let transcript = await current.finish()
        guard session === current else { return nil }
        session = nil
        return transcript
    }

    /// Discards the recording and releases the microphone.
    func cancel() {
        permissionRequestID = nil
        session?.cancel()
        session = nil
        state = .idle
    }
}

/// Microphone and speech recognition permission requests.
@MainActor
enum VoicePinPermissions {
    /// Both permissions are required before any capture starts.
    static func request() async -> Bool {
        guard await requestMicrophonePermission() else { return false }
        return await requestSpeechAuthorization() == .authorized
    }

    nonisolated private static func requestMicrophonePermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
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
