import SwiftUI
import SwiftData
import CoreLocation

struct SettingsView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var car: CarConnectionMonitor
    @EnvironmentObject private var tracker: DriveTracker
    @Query(sort: \Vehicle.createdAt) private var vehicles: [Vehicle]

    @AppStorage("autoDetect") private var autoDetect = true
    @AppStorage("voiceAlerts") private var voiceAlerts = true
    @AppStorage("alertFeet") private var alertFeet = 1500.0
    @AppStorage("defaultVehicleID") private var defaultVehicleID = ""
    @AppStorage("mapStyle") private var mapStyleRaw = MapStyleOption.standard.rawValue
    @State private var pairMessage: String?

    private var authText: String {
        switch tracker.authorization {
        case .authorizedAlways: return "Always (best)"
        case .authorizedWhenInUse: return "While Using — change to Always"
        case .denied, .restricted: return "Denied"
        default: return "Not requested"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Connected audio", value: car.activeRouteName ?? "None")
                    LabeledContent("My car", value: car.savedCarName ?? "Not set")
                    Button("Use current Bluetooth connection as my car") {
                        pairMessage = car.saveCurrentAsCar() ? "Saved!" : "Connect to your car's Bluetooth first."
                    }
                    if car.hasSavedCar { Button("Forget car", role: .destructive) { car.forgetCar() } }
                    if let pairMessage { Text(pairMessage).font(.caption).foregroundStyle(Theme.secondary) }
                } header: { Text("Car connection") } footer: {
                    Text("With your car set, a drive starts when it connects and ends only when it disconnects. Stops at lights or signs never end a drive.")
                }

                Section("Tracking") {
                    Toggle("Auto-detect drives", isOn: $autoDetect)
                    Picker("Default vehicle", selection: $defaultVehicleID) {
                        Text("None").tag("")
                        ForEach(vehicles) { Text($0.name).tag($0.id.uuidString) }
                    }
                    LabeledContent("Location access", value: authText)
                    Button("Open iOS Settings") {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    }
                }

                Section("Voice alerts") {
                    Toggle("Traffic camera alerts", isOn: $voiceAlerts)
                    Picker("Warn at", selection: $alertFeet) {
                        Text("1,000 ft").tag(1000.0)
                        Text("1,500 ft").tag(1500.0)
                        Text("2,500 ft").tag(2500.0)
                    }
                    Button("Test voice") { SpeechService.shared.speak("Traffic camera ahead, Interstate 90, 1500 feet.") }
                }

                RoaditAISettingsSection()

                Section("Appearance") {
                    Picker("Map style", selection: $mapStyleRaw) {
                        ForEach(MapStyleOption.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Text("Alternate app icons arrive in Phase 2.").font(.caption).foregroundStyle(Theme.secondary)
                }

                Section("Data") {
                    Button("Load sample data") { SampleData.seed(ctx) }
                    Button("Delete all drives", role: .destructive) {
                        try? ctx.delete(model: Drive.self)
                        try? ctx.save()
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
