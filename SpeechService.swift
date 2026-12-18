import Foundation

/// Speaks alerts through whatever audio route is active (your car's Bluetooth), ducking music briefly.
///
/// Kept as the entry point used by CameraAlertService and Settings. It now forwards to
/// Roadit AI so alerts and the assistant share one voice: an alert that arrives while you are
/// mid-sentence waits until the assistant has finished listening, and Stop silences both.
final class SpeechService {
    static let shared = SpeechService()

    func speak(_ text: String) {
        Task { @MainActor in RoaditVoiceService.shared.announce(text) }
    }
}
