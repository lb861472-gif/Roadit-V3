import AVFoundation
import UIKit
import Combine

/// The single owner of the app's AVAudioSession.
///
/// Roadit uses the session for three different jobs and they must not fight each other:
///  - `.idle`         : `.playback` + mixWithOthers. Kept active so route-change notifications keep
///                      flowing for CarConnectionMonitor (existing behaviour, unchanged).
///  - `.prompt`       : short spoken alert (camera alerts, drive summaries). Ducks music.
///  - `.conversation` : the assistant is listening and/or answering. `.playAndRecord`, routed to the
///                      car's hands-free (HFP) profile when connected so the car microphone is used.
///
/// iOS rule this class enforces: a recording session may only be *started* while the app is in the
/// foreground (AVAudioSession.ErrorCode.cannotStartRecording otherwise). A session that is already
/// recording may continue in the background because Roadit declares the `audio` background mode.
@MainActor
final class RoaditAudioSessionManager: ObservableObject {
    static let shared = RoaditAudioSessionManager()

    enum Mode: Equatable { case idle, prompt, conversation }

    enum MicPermission: Equatable { case undetermined, denied, granted }

    enum SessionError: LocalizedError {
        case microphoneDenied
        case backgroundStartNotAllowed
        case noInputAvailable
        case activationFailed(String)

        var errorDescription: String? {
            switch self {
            case .microphoneDenied: return "Microphone access is off for Roadit. Turn it on in iOS Settings."
            case .backgroundStartNotAllowed: return "iOS only lets Roadit turn the microphone on while the app is open."
            case .noInputAvailable: return "No microphone is available right now."
            case .activationFailed(let m): return "Couldn't start audio: \(m)"
            }
        }
    }

    @Published private(set) var mode: Mode = .idle
    @Published private(set) var micPermission: MicPermission = .undetermined
    @Published private(set) var outputName: String = "iPhone"
    @Published private(set) var isExternalAudio = false
    @Published private(set) var isInterrupted = false

    /// Called when another app (phone call, Siri, navigation prompt) takes the audio session.
    var onInterruptionBegan: (() -> Void)?
    /// `shouldResume` is iOS's hint that we may resume what we were doing.
    var onInterruptionEnded: ((_ shouldResume: Bool) -> Void)?

    private let session = AVAudioSession.sharedInstance()
    private var observers: [NSObjectProtocol] = []

    private init() {
        refreshPermission()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { self?.handleInterruption(n) }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshRoute() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // The audio server restarted; everything must be rebuilt from scratch.
                self?.mode = .idle
                self?.configureIdle()
            }
        })
        refreshRoute()
    }

    // MARK: - Permission

    func refreshPermission() {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: micPermission = .granted
        case .denied: micPermission = .denied
        default: micPermission = .undetermined
        }
    }

    /// Asks for microphone access. Only call this in response to something the user did (tapping
    /// the mic, enabling hands-free), never from a background GPS event.
    func requestMicrophonePermission() async -> Bool {
        let granted = await AVAudioApplication.requestRecordPermission()
        refreshPermission()
        return granted
    }

    // MARK: - Modes

    /// The app's resting state. Matches what CarConnectionMonitor used to do on its own.
    func configureIdle() {
        guard mode == .idle else { return }
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    /// Short spoken prompt that ducks the user's music. No-op if a conversation already owns the session.
    func beginPrompt() {
        guard mode == .idle else { return }
        do {
            try session.setCategory(.playback, mode: .voicePrompt, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true)
            mode = .prompt
        } catch {
            // Fall through: AVSpeechSynthesizer will still try to play with whatever is active.
        }
    }

    func endPrompt() {
        guard mode == .prompt else { return }
        mode = .idle
        // Deactivate so ducked music comes back up, then return to the idle configuration.
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        configureIdle()
    }

    /// True when iOS will allow us to begin capturing audio right now.
    var canStartRecordingNow: Bool {
        UIApplication.shared.applicationState != .background
    }

    /// Which microphone the current conversation uses.
    @Published private(set) var usingCarMicrophone = false

    /// Switches to `.playAndRecord`. Throws instead of silently failing when iOS forbids it.
    ///
    /// - useCarMicrophone: route through the car's Bluetooth hands-free profile (car mic, like a
    ///   phone call). Good for a short question. For all-drive hands-free listening pass false: the
    ///   iPhone mic is used and the car stays on high-quality A2DP, so music isn't degraded.
    /// - duckOthers: lower other audio while the conversation is open.
    func beginConversation(useCarMicrophone: Bool, duckOthers: Bool) throws {
        refreshPermission()
        guard micPermission == .granted else { throw SessionError.microphoneDenied }
        if mode == .conversation { return }
        guard canStartRecordingNow else { throw SessionError.backgroundStartNotAllowed }
        var options: AVAudioSession.CategoryOptions = [.allowBluetoothA2DP, .defaultToSpeaker]
        if useCarMicrophone { options.insert(.allowBluetooth) }   // hands-free profile = car microphone
        options.insert(duckOthers ? .duckOthers : .mixWithOthers)
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: options)
            try session.setActive(true)
            usingCarMicrophone = useCarMicrophone
        } catch {
            throw SessionError.activationFailed(error.localizedDescription)
        }
        guard session.isInputAvailable else {
            endConversation()
            throw SessionError.noInputAvailable
        }
        mode = .conversation
        refreshRoute()
    }

    /// Resumes hands-free capture after a phone call or Siri. Unlike a fresh start this is attempted
    /// even in the background, because iOS may allow a session that was recording before the
    /// interruption to continue. If iOS refuses, this throws and the caller tells the driver.
    func beginConversationAfterInterruption() throws {
        refreshPermission()
        guard micPermission == .granted else { throw SessionError.microphoneDenied }
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers])
            try session.setActive(true)
        } catch {
            throw SessionError.activationFailed(error.localizedDescription)
        }
        usingCarMicrophone = false
        mode = .conversation
        refreshRoute()
    }

    func endConversation() {
        guard mode == .conversation else { return }
        mode = .idle
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        configureIdle()
        refreshRoute()
    }

    // MARK: - Route / interruptions

    private func refreshRoute() {
        let outs = session.currentRoute.outputs
        outputName = outs.first?.portName ?? "iPhone"
        let external: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .carAudio, .headphones, .airPlay]
        isExternalAudio = outs.contains { external.contains($0.portType) }
    }

    private func handleInterruption(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            isInterrupted = true
            onInterruptionBegan?()
        case .ended:
            isInterrupted = false
            let optsRaw = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let resume = AVAudioSession.InterruptionOptions(rawValue: optsRaw).contains(.shouldResume)
            onInterruptionEnded?(resume)
        @unknown default:
            break
        }
    }
}
