import SwiftUI
import AppIntents
import ActivityKit

/// Settings → Roadit AI. Lives in its own file so SettingsView only gains one line.
struct RoaditAISettingsSection: View {
    @EnvironmentObject private var voice: RoaditVoiceService
    // Observed directly so permission rows refresh as soon as the user answers the prompt.
    @ObservedObject private var audio = RoaditAudioSessionManager.shared
    @ObservedObject private var recognition = RoaditVoiceService.shared.recognition

    @AppStorage("ai.autoOpen") private var autoOpen = true
    @AppStorage("ai.notifyOnDrive") private var notifyOnDrive = true
    @AppStorage("ai.followUp") private var followUp = true
    @AppStorage("ai.handsFree") private var handsFree = false
    @AppStorage("ai.bargeIn") private var bargeIn = true
    @AppStorage("ai.carMic") private var carMic = true
    @AppStorage("ai.onDevice") private var onDevice = true

    @State private var apiKey = ""
    @State private var keyMessage: String?

    private var micText: String {
        switch audio.micPermission {
        case .granted: return "Allowed"
        case .denied: return "Off — enable in iOS Settings"
        case .undetermined: return "Not asked yet"
        }
    }

    private var speechText: String {
        switch recognition.authorization {
        case .authorized: return "Allowed"
        case .denied, .restricted: return "Off — enable in iOS Settings"
        case .undetermined: return "Not asked yet"
        }
    }

    private var needsPermission: Bool {
        audio.micPermission != .granted || recognition.authorization != .authorized
    }

    var body: some View {
        Section {
            LabeledContent("Microphone", value: micText)
            LabeledContent("Speech recognition", value: speechText)
            LabeledContent("On-device speech", value: recognition.supportsOnDevice ? "Supported" : "Not supported")
            LabeledContent("Live Activities", value: ActivityAuthorizationInfo().areActivitiesEnabled ? "On" : "Off")
            if needsPermission {
                Button("Allow microphone & speech recognition") {
                    Task {
                        _ = await recognition.requestAuthorization()
                        _ = await audio.requestMicrophonePermission()
                    }
                }
            }
        } header: { Text("Roadit AI") } footer: {
            Text("Roadit never saves recordings. Audio goes straight to Apple's speech recognizer and is discarded; with on-device speech it never leaves your iPhone. A red Mic on indicator (and iOS's orange dot) shows whenever the microphone is live.")
        }

        Section {
            Toggle("Open assistant when a drive starts", isOn: $autoOpen)
            Toggle("Notify when Driving Mode starts in background", isOn: $notifyOnDrive)
                .onChange(of: notifyOnDrive) { _, on in if on { Task { _ = await RoaditNotifications.requestPermission() } } }
            Toggle("Listen for a follow-up after answers", isOn: $followUp)
            Toggle("Use car microphone for questions", isOn: $carMic)
            Toggle("Say \u{201C}stop\u{201D} to interrupt", isOn: $bargeIn)
            Toggle("Prefer on-device speech", isOn: $onDevice)
        } header: { Text("Driving Mode") } footer: {
            Text("Driving Mode follows Roadit's existing drive detection (your car's Bluetooth, or sustained driving speed), so walking and cycling don't trigger it.")
        }

        Section {
            Toggle("\u{201C}Hey Roadit\u{201D} hands-free", isOn: $handsFree)
                .onChange(of: handsFree) { _, on in
                    guard on else { voice.stopEverything(); return }
                    Task {
                        _ = await recognition.requestAuthorization()
                        _ = await audio.requestMicrophonePermission()
                        voice.startHandsFreeIfPossible()
                    }
                }
                .disabled(!recognition.supportsOnDevice)
        } footer: {
            Text("Keeps the iPhone microphone on during drives, listening on-device for \u{201C}Hey Roadit\u{201D}. iOS only allows this to start while Roadit is open, so it begins when you open Roadit during a drive (or Roadit is already on screen when the drive starts), then keeps listening in the background until the drive ends. Uses more battery. When it isn't running, say \u{201C}Hey Siri, ask Roadit\u{201D}.")
        }

        Section {
            SiriTipView(intent: AskRoaditIntent())
            ShortcutsLink()
        } header: { Text("Siri") } footer: {
            Text("Siri works with your phone locked and Roadit closed: \u{201C}Hey Siri, ask Roadit,\u{201D} then your question. Also try \u{201C}Hey Siri, how\u{2019}s traffic in Roadit\u{201D} or \u{201C}Hey Siri, talk to Roadit\u{201D}.")
        }

        Section {
            SecureField(OHGOClient.shared.hasAPIKey ? "Key saved — paste to replace" : "OHGO API key", text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save key") {
                OHGOClient.shared.setAPIKey(apiKey)
                apiKey = ""
                keyMessage = OHGOClient.shared.hasAPIKey ? "Saved. Loading Ohio DOT cameras…" : "Key removed."
                RoaditServices.shared.reloadCameras()
            }
            .disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
            if OHGOClient.shared.hasAPIKey {
                Button("Remove key", role: .destructive) {
                    OHGOClient.shared.setAPIKey(nil)
                    keyMessage = "Key removed. Using sample cameras."
                    RoaditServices.shared.reloadCameras()
                }
            }
            if let keyMessage { Text(keyMessage).font(.caption).foregroundStyle(Theme.secondary) }
        } header: { Text("Ohio DOT (OHGO) traffic data") } footer: {
            Text("Powers real traffic cameras, camera alerts, and \u{201C}How\u{2019}s traffic ahead?\u{201D}. Stored in the iOS Keychain. Ohio roads only.")
        }
    }
}
