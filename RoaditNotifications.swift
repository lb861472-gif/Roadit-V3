import Foundation
import UserNotifications

/// Local notifications used by Roadit AI. Permission is requested only from user actions
/// (turning on Driving Mode alerts, or creating a dated reminder), never from a GPS event.
enum RoaditNotifications {
    static let drivingCategory = "roadit.driving"

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Fallback when a drive starts in the background: iOS won't let Roadit start a Live Activity or
    /// the microphone from there, so tell the driver how to reach the assistant instead.
    static func postDrivingModeReady() {
        let c = UNMutableNotificationContent()
        c.title = "Roadit Driving Mode is on"
        c.body = "Say \"Hey Siri, ask Roadit\" for hands-free answers, or tap to open the assistant."
        c.categoryIdentifier = drivingCategory
        c.interruptionLevel = .active
        c.userInfo = ["route": "assistant"]
        let req = UNNotificationRequest(identifier: "roadit.driving.ready", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    static func clearDrivingModeReady() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["roadit.driving.ready"])
    }

    static func postMaintenanceDue(_ titles: [String]) {
        guard !titles.isEmpty else { return }
        let c = UNMutableNotificationContent()
        c.title = titles.count == 1 ? "Maintenance due" : "\(titles.count) maintenance items due"
        c.body = titles.joined(separator: ", ")
        c.sound = .default
        let req = UNNotificationRequest(identifier: "roadit.maintenance.\(UUID().uuidString)", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

enum RoaditReminderNotifier {
    /// Schedules a 9 AM notification on the reminder's due date.
    static func schedule(_ r: MaintenanceReminder, at date: Date) {
        let title = r.title, id = r.id.uuidString
        Task {
            guard await RoaditNotifications.requestPermission() else { return }
            var comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
            comps.hour = 9
            guard let fire = Calendar.current.date(from: comps), fire > Date() else { return }
            let c = UNMutableNotificationContent()
            c.title = "Maintenance reminder"
            c.body = title
            c.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "roadit.reminder.\(id)", content: c, trigger: trigger))
        }
    }

    static func cancel(_ r: MaintenanceReminder) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["roadit.reminder.\(r.id.uuidString)"])
    }
}
