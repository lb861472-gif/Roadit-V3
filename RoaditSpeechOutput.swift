import AVFoundation

/// Text-to-speech for Roadit AI and the existing camera alerts.
///
/// One synthesizer for the whole app, so `stop()` really silences everything and two voices never
/// talk over each other. Audio goes to whatever route iOS has active, which is the car's Bluetooth
/// or CarPlay audio when connected.
@MainActor
final class RoaditSpeechOutput: NSObject, ObservableObject {
    static let shared = RoaditSpeechOutput()

    @Published private(set) var isSpeaking = false
    @Published private(set) var currentText = ""

    private let synth = AVSpeechSynthesizer()
    private let audio = RoaditAudioSessionManager.shared
    private var completions: [ObjectIdentifier: (Bool) -> Void] = [:]
    private var ownsPrompt = false
    private lazy var voice: AVSpeechSynthesisVoice? = Self.bestVoice()

    private override init() {
        super.init()
        synth.delegate = self
        synth.usesApplicationAudioSession = true
    }

    /// Speaks `text`. `completion(true)` when it finished, `(false)` if it was stopped.
    func speak(_ text: String, completion: ((Bool) -> Void)? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { completion?(true); return }
        // During a conversation the session is already .playAndRecord; otherwise duck music briefly.
        if audio.mode == .idle {
            audio.beginPrompt()
            ownsPrompt = audio.mode == .prompt
        }
        let u = AVSpeechUtterance(string: trimmed)
        u.voice = voice
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        u.prefersAssistiveTechnologySettings = false
        if let completion { completions[ObjectIdentifier(u)] = completion }
        currentText = trimmed
        isSpeaking = true
        synth.speak(u)
    }

    /// Stops speaking immediately, mid-word.
    func stop() {
        guard synth.isSpeaking || synth.isPaused || isSpeaking else { return }
        synth.stopSpeaking(at: .immediate)
    }

    private func finished(_ u: AVSpeechUtterance, completed: Bool) {
        let done = completions.removeValue(forKey: ObjectIdentifier(u))
        if !synth.isSpeaking {
            isSpeaking = false
            currentText = ""
            if ownsPrompt { ownsPrompt = false; audio.endPrompt() }
        }
        done?(completed)
    }

    /// Prefer the highest-quality installed US English voice.
    private static func bestVoice() -> AVSpeechSynthesisVoice? {
        let en = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-US" }
        return en.first { $0.quality == .premium }
            ?? en.first { $0.quality == .enhanced }
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }
}

extension RoaditSpeechOutput: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance, completed: true) }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance, completed: false) }
    }
}
