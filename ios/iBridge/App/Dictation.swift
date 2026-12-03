import AVFoundation
import Speech

/// The composer's microphone (contract stage 1, feature 10): speech to text in the app's language, on the iPhone when it can.
/// Nothing is sent by itself. Never runs during a call: the call owns the audio session.
@Observable
@MainActor
final class Dictation {
    private(set) var running = false

    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Dictation.locale)
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?

    /// The app's language (Persian or English), not the iPhone's.
    private static var locale: Locale {
        let lang = Bundle.main.preferredLocalizations.first ?? "en"
        if lang == "fa" { return Locale(identifier: "fa-IR") }
        return Locale.current.language.languageCode?.identifier == lang ? Locale.current : Locale(identifier: "en-US")
    }

    /// A recognizer exists for the language and can work now.
    var available: Bool { recognizer?.isAvailable == true }

    /// Demo only: shown as listening, with no microphone.
    func demo() { running = true }

    /// Asks for speech recognition and the microphone the first time, then listens; `onText` gets the words so far.
    /// `allowed` is asked again after the permission dialogs: a call may have started meanwhile.
    func start(allowed: @escaping @MainActor () -> Bool, _ onText: @escaping @MainActor (String) -> Void) {
        guard !running else { return }
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard status == .authorized else { return }
                    AVAudioApplication.requestRecordPermission { ok in
                        DispatchQueue.main.async { MainActor.assumeIsolated { if ok && allowed() { self.begin(onText) } } }
                    }
                }
            }
        }
    }

    private func begin(_ onText: @escaping @MainActor (String) -> Void) {
        guard !running, let recognizer, recognizer.isAvailable else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // On the iPhone when it can; otherwise Apple's servers (the permission dialog says so).
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { release(); return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); release(); return }
        self.engine = engine
        self.request = request
        running = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let done = error != nil || result?.isFinal == true
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.request === request else { return } // stopped meanwhile: the words are no longer wanted
                    if let text { onText(text) }
                    if done { self.stop() }
                }
            }
        }
    }

    /// `releaseAudio` false when a call is taking over: the call's own session must not be touched.
    func stop(releaseAudio: Bool = true) {
        guard running else { return }
        running = false
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        engine = nil; request = nil; task = nil
        if releaseAudio { release() }
    }

    private func release() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
