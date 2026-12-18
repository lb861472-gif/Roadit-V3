import Foundation
import Combine
import UIKit

/// Roadit AI's conversation state machine. Owns when the microphone is on, what Roadit says, and
/// how a conversation ends.
///
///   off ──(drive starts)──▶ ready ──(tap / Siri / "Hey Roadit")──▶ listening ──▶ thinking ──▶ speaking
///                             ▲                                                              │
///                             └──────────── follow-up window, or back to wake listening ◀────┘
///
/// Rules it enforces:
///  - The mic is never started from the background. A GPS-triggered drive start only makes the
///    assistant *ready*; listening starts from a user action, or automatically only when Roadit is
///    already on screen.
///  - Stop silences speech and turns the mic fully off, immediately.
///  - Mute keeps the mic off until the driver unmutes.
///  - Nothing that is heard is saved.
@MainActor
final class RoaditVoiceService: ObservableObject {
    static let shared = RoaditVoiceService()

    enum State: Equatable {
        case off            // not driving, mic off
        case ready          // Driving Mode, mic off, waiting for tap / Siri
        case wakeListening  // hands-free: mic on, waiting for "Hey Roadit"
        case listening      // capturing a command
        case thinking
        case speaking
    }

    @Published private(set) var state: State = .off
    @Published private(set) var transcript = ""
    @Published private(set) var lastResponse: AssistantResponse?
    @Published private(set) var isMuted = false
    /// Short user-facing status, e.g. why hands-free couldn't start.
    @Published var notice: String?
    @Published private(set) var isDrivingMode = false

    let recognition = RoaditSpeechRecognition()
    let output = RoaditSpeechOutput.shared
    let audio = RoaditAudioSessionManager.shared
    var ai: RoaditAIService?

    private var pendingAnnouncements: [String] = []
    private var cancellables: Set<AnyCancellable> = []
    private var wasHandsFreeBeforeInterruption = false

    // MARK: Settings (Settings → Roadit AI)

    private let defaults = UserDefaults.standard
    private func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
    var handsFreeEnabled: Bool { flag("ai.handsFree", false) }
    var followUpEnabled: Bool { flag("ai.followUp", true) }
    var bargeInEnabled: Bool { flag("ai.bargeIn", true) }
    var useCarMic: Bool { flag("ai.carMic", true) }
    var preferOnDevice: Bool { flag("ai.onDevice", true) }

    /// Mic is live right now. The UI shows a red indicator whenever this is true.
    var isMicLive: Bool { recognition.isCapturing }
    var isHandsFreeListening: Bool { recognition.isCapturing && !audio.usingCarMicrophone && handsFreeWanted }
    private var handsFreeWanted: Bool { handsFreeEnabled && isDrivingMode && !isMuted }

    private init() {
        recognition.$partialTranscript
            .receive(on: RunLoop.main)
            .sink { [weak self] t in
                guard let self, self.state == .listening, !t.isEmpty else { return }
                self.transcript = t
            }
            .store(in: &cancellables)
        // Re-publish so views observing this object see mic changes.
        recognition.$isCapturing.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        recognition.onCaptureLost = { [weak self] in self?.captureLost() }
        audio.onInterruptionBegan = { [weak self] in self?.interruptionBegan() }
        audio.onInterruptionEnded = { [weak self] resume in self?.interruptionEnded(resume) }
    }

    // MARK: - Driving Mode hooks

    func enterDrivingMode() {
        isDrivingMode = true
        if state == .off { state = .ready }
        ai?.resetConversation()
        startHandsFreeIfPossible()
    }

    func exitDrivingMode() {
        isDrivingMode = false
        stopEverything()
        state = .off
        notice = nil
    }

    /// Roadit came to the foreground: the one moment iOS lets hands-free listening begin.
    func appBecameActive() {
        recognition.refreshAuthorization()
        audio.refreshPermission()
        if state == .ready || state == .off { startHandsFreeIfPossible() }
    }

    // MARK: - Public controls

    /// Tap-to-talk, Siri "Open Roadit assistant", or the Live Activity's Talk button.
    func startListening() async {
        if isMuted { isMuted = false }
        output.stop()
        notice = nil
        guard await ensurePermissions(prompt: true) else { return }
        do {
            try ensureCapture(handsFree: isHandsFreeListening)
            listenForCommand()
        } catch {
            fail(error)
        }
    }

    /// Stop button, Live Activity Stop, or saying "stop": silence and mic off, immediately.
    func stopEverything() {
        output.stop()
        recognition.stopCapture()
        audio.endConversation()
        ai?.resetConversation()
        pendingAnnouncements.removeAll()
        transcript = ""
        state = isDrivingMode ? .ready : .off
    }

    func toggleMute() {
        if isMuted {
            isMuted = false
            notice = nil
            startHandsFreeIfPossible()
        } else {
            isMuted = true
            output.stop()
            recognition.stopCapture()
            audio.endConversation()
            state = isDrivingMode ? .ready : .off
        }
    }

    /// Ask by text (Siri intents, tests, accessibility). Speaks the answer if `speak` is true.
    @discardableResult
    func ask(_ text: String, speak: Bool) async -> AssistantResponse? {
        guard let ai else { return nil }
        let r = await ai.respond(to: text)
        lastResponse = r
        if speak, !r.text.isEmpty { output.speak(r.text) }
        return r
    }

    /// Camera alerts and other announcements. Held back while the driver is mid-question so the
    /// recognizer doesn't transcribe Roadit's own alert.
    func announce(_ text: String) {
        switch state {
        case .listening, .thinking: pendingAnnouncements.append(text)
        default: output.speak(text)
        }
    }

    // MARK: - Hands-free

    func startHandsFreeIfPossible() {
        guard handsFreeWanted, !recognition.isCapturing else { return }
        guard audio.canStartRecordingNow else { return }   // iOS: never from the background
        guard recognition.authorization == .authorized, audio.micPermission == .granted else {
            notice = "Hands-free needs microphone and speech access. Turn them on in Settings → Roadit AI."
            return
        }
        guard recognition.supportsOnDevice else {
            notice = RoaditSpeechRecognition.RecognitionError.onDeviceUnavailable.errorDescription
            return
        }
        do {
            try ensureCapture(handsFree: true)
            armWakePhrase()
        } catch {
            notice = error.localizedDescription
        }
    }

    private func armWakePhrase() {
        do {
            try recognition.listenForWakePhrase { [weak self] inline in
                Task { await self?.wakeHeard(inline) }
            }
            state = .wakeListening
            transcript = ""
        } catch {
            fail(error)
        }
    }

    private func wakeHeard(_ inlineCommand: String?) async {
        if let inlineCommand {
            transcript = inlineCommand
            await process(inlineCommand)
        } else {
            speak("Yes?") { [weak self] _ in self?.listenForCommand() }
        }
    }

    // MARK: - Turn handling

    private func ensurePermissions(prompt: Bool) async -> Bool {
        if recognition.authorization != .authorized {
            guard prompt, recognition.authorization == .undetermined, await recognition.requestAuthorization() else {
                notice = RoaditSpeechRecognition.RecognitionError.notAuthorized.errorDescription
                return false
            }
        }
        audio.refreshPermission()
        if audio.micPermission != .granted {
            guard prompt, audio.micPermission == .undetermined, await audio.requestMicrophonePermission() else {
                notice = RoaditAudioSessionManager.SessionError.microphoneDenied.errorDescription
                return false
            }
        }
        return true
    }

    private func ensureCapture(handsFree: Bool) throws {
        if recognition.isCapturing { return }
        try audio.beginConversation(useCarMicrophone: handsFree ? false : useCarMic, duckOthers: !handsFree)
        do {
            try recognition.startCapture(voiceProcessing: bargeInEnabled)
        } catch {
            audio.endConversation()
            throw error
        }
    }

    private func listenForCommand() {
        guard recognition.isCapturing else { endTurn(); return }
        transcript = ""
        do {
            try recognition.listenForCommand(preferOnDevice: preferOnDevice) { [weak self] text in
                Task { await self?.process(text) }
            }
            state = .listening
        } catch {
            fail(error)
        }
    }

    private func process(_ text: String) async {
        guard let ai else { endTurn(); return }
        if text.isEmpty {
            // Silence. Drop any half-asked question quietly.
            if ai.hasPendingQuestion { ai.resetConversation() }
            endTurn()
            return
        }
        transcript = text
        state = .thinking
        let r = await ai.respond(to: text)
        guard state == .thinking else { return }   // Stop was pressed while thinking.
        lastResponse = r
        if r.endsConversation {
            stopEverything()
            startHandsFreeIfPossible()
            return
        }
        speak(r.text) { [weak self] completed in
            guard let self else { return }
            if completed && (r.expectsFollowUp || self.followUpEnabled) && self.recognition.isCapturing {
                self.listenForCommand()   // short follow-up window; silence ends it
            } else {
                self.endTurn()
            }
        }
    }

    private func speak(_ text: String, then: @escaping (Bool) -> Void) {
        state = .speaking
        if bargeInEnabled && recognition.isCapturing {
            recognition.listenForBargeIn(spokenText: text) { [weak self] in self?.output.stop() }
        }
        output.speak(text) { [weak self] completed in
            guard let self, self.state == .speaking else { return }
            then(completed)
        }
    }

    /// A conversation turn is over: go back to wake listening, or turn the mic off.
    private func endTurn() {
        if handsFreeWanted && recognition.isCapturing && !audio.usingCarMicrophone {
            armWakePhrase()
        } else if handsFreeWanted && audio.canStartRecordingNow {
            // Was a car-mic conversation; switch to the phone mic for all-drive listening.
            recognition.stopCapture()
            audio.endConversation()
            state = .ready
            startHandsFreeIfPossible()
        } else {
            recognition.stopCapture()
            audio.endConversation()
            state = isDrivingMode ? .ready : .off
        }
        flushAnnouncements()
    }

    private func flushAnnouncements() {
        let items = pendingAnnouncements
        pendingAnnouncements.removeAll()
        items.forEach { output.speak($0) }
    }

    private func fail(_ error: Error) {
        notice = error.localizedDescription
        recognition.stopCapture()
        audio.endConversation()
        state = isDrivingMode ? .ready : .off
    }

    // MARK: - Interruptions (calls, Siri, other apps)

    private func interruptionBegan() {
        wasHandsFreeBeforeInterruption = isHandsFreeListening
        output.stop()
        recognition.stopCapture()
        audio.endConversation()
        state = isDrivingMode ? .ready : .off
    }

    private func interruptionEnded(_ shouldResume: Bool) {
        guard shouldResume, wasHandsFreeBeforeInterruption else { return }
        wasHandsFreeBeforeInterruption = false
        // iOS may allow resuming a session that was recording before the interruption, even in the
        // background. If it refuses, tell the driver instead of failing silently.
        do {
            try audio.beginConversationAfterInterruption()
            try recognition.startCapture(voiceProcessing: bargeInEnabled)
            armWakePhrase()
        } catch {
            audio.endConversation()
            notice = "Hands-free paused after a call. Open Roadit or tap Talk to resume."
        }
    }

    private func captureLost() {
        audio.endConversation()
        state = isDrivingMode ? .ready : .off
        notice = "The microphone stopped (audio route changed). Tap Talk to resume."
    }
}
