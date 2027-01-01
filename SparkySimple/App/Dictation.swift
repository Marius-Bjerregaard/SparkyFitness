import AVFoundation
import Observation
import SparkyKit
import Speech

/// Turns speech into text while the person talks.
@MainActor
@Observable
final class Dictation {
    private enum Phase {
        case idle, starting, listening
        /// The microphone is off, and the last words are still on their way.
        case finishing
    }

    private var heard = DictationText()
    var text: String { heard.text }
    var problem: String?
    private var phase = Phase.idle
    private var recording: Recording?

    var isListening: Bool { phase == .listening }

    func start() async {
        guard phase == .idle else { return }
        phase = .starting
        guard await Recording.isAllowed() else {
            return fail("Giv Sparky lov til mikrofon og talegenkendelse i Indstillinger.")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "da-DK")),
            recognizer.isAvailable
        else {
            return fail("Talegenkendelse på dansk er ikke klar lige nu.")
        }
        // Stopped again while iOS asked for permission.
        guard phase == .starting else { return }
        heard = DictationText()
        let recording = Recording(recognizer: recognizer)
        self.recording = recording
        do {
            try recording.start { [weak self] result in
                Task { @MainActor in self?.receive(result, from: recording) }
            }
            phase = .listening
        } catch {
            recording.stop()
            fail("Mikrofonen kunne ikke startes.")
        }
    }

    /// Turns the microphone off and waits a moment for the last words.
    func stop() {
        guard phase == .listening, let recording else { return cancel() }
        phase = .finishing
        recording.stop()
        Task {
            try? await Task.sleep(for: .seconds(2))
            if self.recording === recording { cancel() }
        }
    }

    /// Stops at once. Words still on their way are left out.
    func cancel() {
        if phase == .listening { recording?.stop() }
        recording = nil
        phase = .idle
    }

    /// The microphone changed, as when headphones connect. iOS may have
    /// stopped the recording then.
    func checkMicrophone() {
        if phase == .listening, recording?.isRunning == false { stop() }
    }

    private func fail(_ text: String) {
        problem = text
        recording = nil
        phase = .idle
    }

    private func receive(_ result: Recording.Result, from recording: Recording) {
        guard recording === self.recording else { return }
        if let text = result.text, !text.isEmpty { heard.hear(text) }
        if result.isLast { cancel() }
    }
}

/// The audio side. Audio arrives on a thread of its own, so nothing here
/// belongs to the main actor.
private final class Recording: @unchecked Sendable {
    struct Result: Sendable {
        var text: String?
        var isLast: Bool
    }

    private let recognizer: SFSpeechRecognizer
    private let engine = AVAudioEngine()
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?

    init(recognizer: SFSpeechRecognizer) {
        self.recognizer = recognizer
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        // Danish stays on the phone where the phone can do it.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
    }

    static func isAllowed() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                continuation.resume(returning: status == .authorized)
            }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    func start(onResult: @escaping @Sendable (Result) -> Void) throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
        try audio.setActive(true, options: .notifyOthersOnDeactivation)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw CocoaError(.featureUnsupported) }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable [self] buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        try engine.start()
        task = recognizer.recognitionTask(with: request) { @Sendable result, error in
            onResult(
                Result(
                    text: result?.bestTranscription.formattedString,
                    isLast: error != nil || result?.isFinal == true))
        }
    }

    var isRunning: Bool { engine.isRunning }

    func stop() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request.endAudio()
        task?.finish()
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
    }
}
