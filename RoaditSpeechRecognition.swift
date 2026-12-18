import Foundation
import Speech
import AVFoundation

/// Speech-to-text for Roadit AI, built on SFSpeechRecognizer + AVAudioEngine.
///
/// Privacy: audio buffers go straight from the microphone tap into the recognizer and are then
/// dropped. Nothing is written to disk and no recording is kept.
///
/// Three ways to listen, all sharing one AVAudioEngine:
///  - `listenForCommand`   : one utterance, ends on ~1.2 s of silence (tap-to-talk, follow-ups).
///  - `listenForWakePhrase`: continuous, on-device only, waits for "Hey Roadit". Used for the
///                           opt-in hands-free mode. The engine keeps running between phrases so
///                           the session can legally continue in the background.
///  - `listenForBargeIn`   : while Roadit is talking, listens only for "stop" / "cancel".
///
/// Important: the engine can only be *started* while the app is in the foreground (see
/// RoaditAudioSessionManager). Once running, `cancelRecognition()` rotates recognition tasks
/// without stopping the microphone; `stopCapture()` turns the microphone fully off.
@MainActor
final class RoaditSpeechRecognition: ObservableObject {
    enum Authorization: Equatable { case undetermined, denied, restricted, authorized }

    enum RecognitionError: LocalizedError {
        case notAuthorized, unavailable, onDeviceUnavailable, noInput, engine(String)
        var errorDescription: String? {
            switch self {
            case .notAuthorized: return "Speech recognition is off for Roadit. Turn it on in iOS Settings."
            case .unavailable: return "Speech recognition isn't available right now."
            case .onDeviceUnavailable: return "Hands-free listening needs on-device speech recognition, which this iPhone doesn't support for English."
            case .noInput: return "No microphone input is available."
            case .engine(let m): return "Microphone error: \(m)"
            }
        }
    }

    @Published private(set) var authorization: Authorization = .undetermined
    /// True whenever the microphone is live. The UI must always reflect this.
    @Published private(set) var isCapturing = false
    /// 0...1 input level for the waveform.
    @Published private(set) var level: Float = 0
    @Published private(set) var partialTranscript = ""

    /// Called if iOS stops the engine (route change, interruption) and it could not be restarted.
    var onCaptureLost: (() -> Void)?

    var supportsOnDevice: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    private enum Phase { case none, command, wake, wakeCommand, bargeIn }

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private let sink = AudioTapSink()
    private var task: SFSpeechRecognitionTask?
    private var phase: Phase = .none
    /// Bumped on every cancel so late callbacks from an old task are ignored.
    private var generation = 0
    private var voiceProcessingOn = false
    /// inputNode is only touched once the session is .playAndRecord; tracked so stop paths that
    /// run when the mic was never started don't create an input node with no input route.
    private var tapInstalled = false
    private var configObserver: NSObjectProtocol?

    // Command endpointing
    private var silenceTimer: Timer?
    private var hardStopTimer: Timer?
    private var finalizeFallback: Timer?
    private var lastText = ""
    private var heardSpeech = false
    private var commandHandler: ((String) -> Void)?

    // Wake phrase
    private var wakeHandler: ((String?) -> Void)?
    private var wakeRotateTimer: Timer?

    // Barge-in
    private var bargeInHandler: (() -> Void)?
    private var bargeInIgnore: Set<String> = []

    /// Pauses in speech shorter than this don't end a command.
    var endOfSpeechSilence: TimeInterval = 1.2

    init() {
        refreshAuthorization()
        sink.onLevel = { [weak self] v in
            Task { @MainActor in self?.level = v }
        }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleEngineConfigChange() }
        }
    }

    // MARK: - Authorization

    func refreshAuthorization() {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: authorization = .authorized
        case .denied: authorization = .denied
        case .restricted: authorization = .restricted
        default: authorization = .undetermined
        }
    }

    func requestAuthorization() async -> Bool {
        let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        refreshAuthorization()
        return status == .authorized
    }

    // MARK: - Engine

    /// Starts the microphone. Requires the audio session to already be in `.conversation` mode.
    func startCapture(voiceProcessing: Bool) throws {
        guard authorization == .authorized else { throw RecognitionError.notAuthorized }
        if engine.isRunning { isCapturing = true; return }
        let input = engine.inputNode
        if voiceProcessing != voiceProcessingOn {
            // Echo cancellation lets "stop" be heard over Roadit's own voice.
            do {
                try input.setVoiceProcessingEnabled(voiceProcessing)
                voiceProcessingOn = voiceProcessing
            } catch {
                voiceProcessingOn = false
            }
        }
        if voiceProcessingOn {
            // Don't let echo cancellation squash the driver's music.
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecognitionError.noInput }
        input.removeTap(onBus: 0)
        let sink = self.sink
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sink.process(buffer)
        }
        tapInstalled = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            tapInstalled = false
            throw RecognitionError.engine(error.localizedDescription)
        }
        isCapturing = true
    }

    /// Turns the microphone fully off.
    func stopCapture() {
        cancelRecognition()
        if engine.isRunning { engine.stop() }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        isCapturing = false
        level = 0
    }

    /// Ends the current recognition task but leaves the microphone running.
    func cancelRecognition() {
        generation &+= 1
        invalidateTimers()
        sink.request = nil
        task?.cancel()
        task = nil
        phase = .none
        commandHandler = nil
        wakeHandler = nil
        bargeInHandler = nil
        partialTranscript = ""
    }

    private func handleEngineConfigChange() {
        // iOS stops the engine when the route or hardware format changes (e.g. car Bluetooth connects).
        guard isCapturing, !engine.isRunning else { return }
        let resumePhase = phase
        let cmd = commandHandler, wake = wakeHandler
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        do {
            try startCapture(voiceProcessing: voiceProcessingOn)
            switch resumePhase {
            case .wake, .wakeCommand: if let wake { try listenForWakePhrase(onWake: wake) }
            case .command: if let cmd { try listenForCommand(onFinal: cmd) }
            default: break
            }
        } catch {
            stopCapture()
            onCaptureLost?()
        }
    }

    // MARK: - Recognition requests

    private func makeRequest(onDeviceOnly: Bool, preferOnDevice: Bool) throws -> SFSpeechAudioBufferRecognitionRequest {
        guard let recognizer, recognizer.isAvailable else { throw RecognitionError.unavailable }
        if onDeviceOnly && !recognizer.supportsOnDeviceRecognition { throw RecognitionError.onDeviceUnavailable }
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        r.taskHint = .search
        r.contextualStrings = ["Roadit", "Hey Roadit", "traffic cameras", "maintenance reminder", "odometer", "oil change"]
        if recognizer.supportsOnDeviceRecognition && (onDeviceOnly || preferOnDevice) {
            r.requiresOnDeviceRecognition = true
        }
        return r
    }

    /// Listens for a single spoken command. `onFinal` is called exactly once; an empty string
    /// means nothing was heard.
    func listenForCommand(preferOnDevice: Bool = true, maxDuration: TimeInterval = 12,
                          onFinal: @escaping (String) -> Void) throws {
        cancelRecognition()
        guard isCapturing else { throw RecognitionError.noInput }
        let request = try makeRequest(onDeviceOnly: false, preferOnDevice: preferOnDevice)
        phase = .command
        commandHandler = onFinal
        lastText = ""
        heardSpeech = false
        sink.request = request
        let gen = generation
        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.handleCommandResult(text: text, isFinal: isFinal, failed: failed)
            }
        }
        // If nobody speaks at all, give up after a few seconds.
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finishCommand() }
        }
        hardStopTimer = Timer.scheduledTimer(withTimeInterval: maxDuration, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finishCommand() }
        }
    }

    private func handleCommandResult(text: String?, isFinal: Bool, failed: Bool) {
        guard phase == .command || phase == .wakeCommand else { return }
        if let text, !text.isEmpty {
            let spoken = phase == .wakeCommand ? textAfterWake(text) : text
            partialTranscript = spoken
            if spoken != lastText {
                lastText = spoken
                if !spoken.trimmingCharacters(in: .whitespaces).isEmpty { heardSpeech = true }
                restartSilenceTimer()
            }
        }
        if isFinal || failed { deliverCommand() }
    }

    private func restartSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: endOfSpeechSilence, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finishCommand() }
        }
    }

    /// Silence detected: ask the recognizer for its final answer, with a fallback.
    private func finishCommand() {
        guard phase == .command || phase == .wakeCommand else { return }
        if !heardSpeech { deliverCommand(); return }
        silenceTimer?.invalidate()
        hardStopTimer?.invalidate()
        sink.request?.endAudio()
        finalizeFallback = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.deliverCommand() }
        }
    }

    private func deliverCommand() {
        guard phase == .command || phase == .wakeCommand else { return }
        let wasWake = phase == .wakeCommand
        let text = lastText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cmd = commandHandler
        let wake = wakeHandler
        cancelRecognition()
        if wasWake { wake?(text.isEmpty ? nil : text) } else { cmd?(text) }
    }

    // MARK: Wake phrase

    /// Continuous on-device listening for "Hey Roadit". Calls `onWake` with any command spoken in
    /// the same breath ("Hey Roadit, how far have I driven"), or nil if only the wake phrase was said.
    func listenForWakePhrase(onWake: @escaping (String?) -> Void) throws {
        cancelRecognition()
        guard isCapturing else { throw RecognitionError.noInput }
        let request = try makeRequest(onDeviceOnly: true, preferOnDevice: true)
        phase = .wake
        wakeHandler = onWake
        lastText = ""
        heardSpeech = false
        sink.request = request
        let gen = generation
        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.handleWakeResult(text: text, isFinal: isFinal, failed: failed)
            }
        }
        // Recognition tasks are rotated regularly so a long drive never hits a task limit.
        wakeRotateTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.rotateWakeTask() }
        }
    }

    private func handleWakeResult(text: String?, isFinal: Bool, failed: Bool) {
        if phase == .wakeCommand {
            handleCommandResult(text: text, isFinal: isFinal, failed: failed)
            return
        }
        guard phase == .wake else { return }
        if let text, RoaditWakePhrase.matchEnd(in: text) != nil {
            wakeRotateTimer?.invalidate()
            phase = .wakeCommand
            heardSpeech = true
            lastText = textAfterWake(text)
            partialTranscript = lastText
            restartSilenceTimer()
            hardStopTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.finishCommand() }
            }
            return
        }
        if isFinal || failed { rotateWakeTask() }
    }

    private func textAfterWake(_ text: String) -> String {
        guard let end = RoaditWakePhrase.matchEnd(in: text) else { return text }
        return String(text[end...]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
    }

    private func rotateWakeTask() {
        guard phase == .wake, let handler = wakeHandler else { return }
        do { try listenForWakePhrase(onWake: handler) } catch { stopCapture(); onCaptureLost?() }
    }

    // MARK: Barge-in

    /// While Roadit speaks: listen only for a stop word. Words that appear in Roadit's own sentence
    /// are ignored so its echo can't stop itself.
    func listenForBargeIn(spokenText: String, onStop: @escaping () -> Void) {
        cancelRecognition()
        guard isCapturing, let request = try? makeRequest(onDeviceOnly: false, preferOnDevice: true) else { return }
        phase = .bargeIn
        bargeInHandler = onStop
        bargeInIgnore = Set(RoaditWakePhrase.words(spokenText))
        sink.request = request
        let gen = generation
        task = recognizer?.recognitionTask(with: request) { [weak self] result, _ in
            guard let text = result?.bestTranscription.formattedString else { return }
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.handleBargeIn(text)
            }
        }
    }

    private func handleBargeIn(_ text: String) {
        guard phase == .bargeIn else { return }
        let stopWords: Set<String> = ["stop", "cancel", "quiet", "enough", "shush"]
        let heard = RoaditWakePhrase.words(text).filter { stopWords.contains($0) && !bargeInIgnore.contains($0) }
        if !heard.isEmpty {
            let h = bargeInHandler
            cancelRecognition()
            h?()
        }
    }

    private func invalidateTimers() {
        silenceTimer?.invalidate(); silenceTimer = nil
        hardStopTimer?.invalidate(); hardStopTimer = nil
        finalizeFallback?.invalidate(); finalizeFallback = nil
        wakeRotateTimer?.invalidate(); wakeRotateTimer = nil
    }
}

/// Wake phrase matching, kept separate and pure so it can be unit tested.
enum RoaditWakePhrase {
    /// Common ways the recognizer spells "Hey Roadit".
    private static let pattern = try! NSRegularExpression(
        pattern: #"\b(?:(?:hey|hi|okay|ok)[\s,]+(?:roadit|road it|rode it|road-it|roadie|rodeit|road eat)|roadit)\b"#,
        options: [.caseInsensitive])

    /// Index just past the wake phrase, or nil if the text doesn't contain it.
    static func matchEnd(in text: String) -> String.Index? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = pattern.firstMatch(in: text, range: range), let r = Range(m.range, in: text) else { return nil }
        return r.upperBound
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
    }
}

/// Lives on the audio thread. Holds the current recognition request and computes input level.
/// Buffers are appended to the recognizer and never stored.
private final class AudioTapSink: @unchecked Sendable {
    private let lock = NSLock()
    private var _request: SFSpeechAudioBufferRecognitionRequest?
    private var lastLevelTime: CFAbsoluteTime = 0
    var onLevel: ((Float) -> Void)?

    var request: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.lock(); defer { lock.unlock() }; return _request }
        set { lock.lock(); _request = newValue; lock.unlock() }
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        request?.append(buffer)
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastLevelTime > 1.0 / 30, let ch = buffer.floatChannelData?[0] else { return }
        lastLevelTime = now
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }
        var sum: Float = 0
        for i in 0..<n { sum += ch[i] * ch[i] }
        let rms = sqrt(sum / Float(n))
        let db = 20 * log10(max(rms, 0.000_01))
        let normalized = max(0, min(1, (db + 50) / 50))
        onLevel?(normalized)
    }
}
