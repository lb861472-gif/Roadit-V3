import AVFoundation
import Combine

/// Watches the audio route. The Bluetooth/CarPlay output you mark as "my car" is the
/// source of truth: connected = in the car, disconnected = you got out and shut the car off.
final class CarConnectionMonitor: ObservableObject {
    @Published private(set) var isCarConnected = false
    @Published private(set) var activeRouteName: String?
    @Published private(set) var savedCarName: String?

    var onConnect: (() -> Void)?
    var onDisconnect: (() -> Void)?

    private let defaults = UserDefaults.standard
    private var token: NSObjectProtocol?
    private static let carPorts: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .carAudio]

    private var savedUID: String? { defaults.string(forKey: "carUID") }
    var hasSavedCar: Bool { savedUID != nil }

    init() {
        savedCarName = defaults.string(forKey: "carName")
        // Session configuration now lives in RoaditAudioSessionManager (same .playback/mixWithOthers setup).
        MainActor.assumeIsolated { RoaditAudioSessionManager.shared.configureIdle() }
        token = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                       object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    private var carOutputs: [AVAudioSessionPortDescription] {
        AVAudioSession.sharedInstance().currentRoute.outputs.filter { Self.carPorts.contains($0.portType) }
    }

    /// Bluetooth port UIDs look like "AA:BB:CC:DD:EE:FF-tacl" (A2DP) or "...-tsco" (hands-free).
    /// When Roadit AI uses the car microphone the route flips from A2DP to hands-free, so compare the
    /// device address only; otherwise talking to the assistant would look like leaving the car.
    static func deviceID(_ uid: String) -> String {
        uid.split(separator: "-").first.map(String.init) ?? uid
    }

    func refresh() {
        let outs = carOutputs
        activeRouteName = outs.first?.portName
        let now = savedUID.map { uid in outs.contains { Self.deviceID($0.uid) == Self.deviceID(uid) } } ?? false
        let was = isCarConnected
        isCarConnected = now
        if now && !was { onConnect?() }
        if !now && was { onDisconnect?() }
    }

    @discardableResult
    func saveCurrentAsCar() -> Bool {
        guard let out = carOutputs.first else { return false }
        defaults.set(out.uid, forKey: "carUID")
        defaults.set(out.portName, forKey: "carName")
        savedCarName = out.portName
        isCarConnected = true   // don't fire onConnect while pairing
        return true
    }

    func forgetCar() {
        defaults.removeObject(forKey: "carUID")
        defaults.removeObject(forKey: "carName")
        savedCarName = nil
        isCarConnected = false
    }
}
