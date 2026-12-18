import SwiftUI
import SwiftData

@main
@MainActor
struct RoaditApp: App {
    let container: ModelContainer
    @StateObject private var car: CarConnectionMonitor
    @StateObject private var tracker: DriveTracker
    @StateObject private var cameras: CameraRepository
    @StateObject private var drivingMode: RoaditDrivingMode
    @StateObject private var voice: RoaditVoiceService

    init() {
        // RoaditServices builds the same objects as before (container, car monitor, tracker,
        // camera repository) and attaches the tracker immediately, so tracking still works when iOS
        // relaunches the app in the background. Siri intents share the same instance.
        let s = RoaditServices.shared
        self.container = s.container
        _car = StateObject(wrappedValue: s.car)
        _tracker = StateObject(wrappedValue: s.tracker)
        _cameras = StateObject(wrappedValue: s.cameras)
        _drivingMode = StateObject(wrappedValue: s.drivingMode)
        _voice = StateObject(wrappedValue: s.voice)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(car)
                .environmentObject(tracker)
                .environmentObject(cameras)
                .environmentObject(drivingMode)
                .environmentObject(voice)
                .modelContainer(container)
                .preferredColorScheme(.dark)
        }
    }
}
