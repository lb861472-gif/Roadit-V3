import Foundation
import ActivityKit
import AppIntents

// Compiled into BOTH the Roadit app and the RoaditWidgets extension.

enum RoaditAssistantPhase: String, Codable, Hashable {
    case ready, wakeListening, listening, thinking, speaking, muted

    var label: String {
        switch self {
        case .ready: return "Assistant ready"
        case .wakeListening: return "Say \u{201C}Hey Roadit\u{201D}"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking…"
        case .muted: return "Mic muted"
        }
    }

    var micLive: Bool { self == .wakeListening || self == .listening }
}

struct RoaditDrivingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var distanceMeters: Double
        var speedMps: Double
        var phase: RoaditAssistantPhase
        /// One short line: the last answer, or how to reach the assistant.
        var message: String
        var ended: Bool = false
    }

    var startDate: Date
    var vehicleName: String?
}

/// Live Activity "Stop" button: silences Roadit and turns the microphone off immediately.
/// Runs in the app's process (LiveActivityIntent), so it works from the Lock Screen.
struct StopRoaditAssistantIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop Roadit Assistant"
    static var description = IntentDescription("Stops Roadit speaking and turns the microphone off.")

    init() {}

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await MainActor.run { RoaditVoiceService.shared.stopEverything() }
        #endif
        return .result()
    }
}
