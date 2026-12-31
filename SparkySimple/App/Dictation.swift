import AVFoundation
import Observation
import Speech

/// Turns speech into text while the person talks.
@MainActor
@Observable
final class Dictation {
    private(set) var isListening = false
    private(set) var text = ""
    var problem: String?

    private var recording: Recording?

    func start() async {
        guard !isListening else { return }
        guard await Recording.isAllowed() else {
            problem = "Giv Sparky lov til mikrofon og talegenkendelse i Indstillinger."
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "da-DK")),
            recognizer.isAvailable
        else {
            problem = "Talegenkendelse på dansk er ikke klar lige nu."
            return
        }
        text = ""
        do {
            let recording = Recording(recognizer: recognizer)
            try recording.start { [weak self] result in
                Task { @MainActor in self?.receive(result, from: recording) }
            }
            self.recording = recording
            isListening = true
        } catch {
            recording?.stop()
            recording = nil
            problem = "Mikrofonen kunne ikke startes."
        }
    }

    func stop() {
        recording?.stop()
        recording = nil
        isListening = false
    }

    private func receive(_ result: Recording.Result, from recording: Recording) {
        guard recording === self.recording else { return }
        if let text = result.text { self.text = text }
        if result.isLast { stop() }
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

    func stop() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request.endAudio()
        task?.finish()
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
    }
}
