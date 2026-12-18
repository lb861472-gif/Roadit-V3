import Foundation
import SwiftData
import Combine
import UserNotifications

/// Builds and owns Roadit's long-lived objects once, whether the app launched normally, was
/// relaunched in the background by location services, or was launched by Siri for an App Intent.
@MainActor
final class RoaditServices {
    static let shared = RoaditServices()

    let container: ModelContainer
    let car: CarConnectionMonitor
    let tracker: DriveTracker
    let cameras: CameraRepository
    let data: RoaditDataProvider
    let ai: RoaditAIService
    let voice: RoaditVoiceService
    let liveActivity: RoaditLiveActivityManager
    let drivingMode: RoaditDrivingMode

    private let notificationDelegate = RoaditNotificationDelegate()
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        // MaintenanceReminder is new; Vehicle gained two optional fields. Both migrate automatically.
        let container = try! ModelContainer(for: Vehicle.self, Drive.self, MaintenanceReminder.self)
        let car = CarConnectionMonitor()
        let tracker = DriveTracker(car: car)
        let cameras = CameraRepository()
        // Same order as before: attach immediately so background relaunches keep tracking.
        tracker.attach(context: container.mainContext)
        tracker.requestPermissions()

        let data = RoaditDataProvider(context: container.mainContext, tracker: tracker, cameras: cameras)
        let ai = RoaditAIService(data: data)
        let voice = RoaditVoiceService.shared
        voice.ai = ai
        let liveActivity = RoaditLiveActivityManager()
        let drivingMode = RoaditDrivingMode(tracker: tracker, voice: voice, liveActivity: liveActivity, data: data)

        self.container = container
        self.car = car
        self.tracker = tracker
        self.cameras = cameras
        self.data = data
        self.ai = ai
        self.voice = voice
        self.liveActivity = liveActivity
        self.drivingMode = drivingMode

        cameras.$cameras
            .sink { [weak tracker] list in tracker?.alerts.cameras = list }
            .store(in: &cancellables)
        reloadCameras()

        UNUserNotificationCenter.current().delegate = notificationDelegate
    }

    /// Call after the OHGO key changes.
    func reloadCameras() {
        let cameras = self.cameras
        Task { await cameras.load() }
    }
}

/// Opens the assistant when the driver taps the "Driving Mode is on" notification.
final class RoaditNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.userInfo["route"] as? String == "assistant" else { return }
        await MainActor.run { RoaditServices.shared.drivingMode.openAssistant(listen: false) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // Roadit is on screen: the Driving Mode banner is redundant, but reminders should show.
        notification.request.identifier == "roadit.driving.ready" ? [] : [.banner, .sound]
    }
}
