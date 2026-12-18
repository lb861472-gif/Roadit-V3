import Foundation
import SwiftData
import CoreLocation

/// Read/write access to Roadit's real data for the assistant: SwiftData drives, vehicles and
/// reminders, plus live state from the existing DriveTracker and CameraRepository.
/// Nothing here generates or estimates data that doesn't exist.
@MainActor
final class RoaditDataProvider {
    let context: ModelContext
    let tracker: DriveTracker
    let cameras: CameraRepository

    init(context: ModelContext, tracker: DriveTracker, cameras: CameraRepository) {
        self.context = context
        self.tracker = tracker
        self.cameras = cameras
    }

    // MARK: Drives

    func completedDrives(in interval: DateInterval?) -> [Drive] {
        let descriptor: FetchDescriptor<Drive>
        if let iv = interval {
            let start = iv.start, end = iv.end
            descriptor = FetchDescriptor<Drive>(
                predicate: #Predicate { $0.endDate != nil && $0.startDate >= start && $0.startDate < end },
                sortBy: [SortDescriptor(\.startDate, order: .reverse)])
        } else {
            descriptor = FetchDescriptor<Drive>(
                predicate: #Predicate { $0.endDate != nil },
                sortBy: [SortDescriptor(\.startDate, order: .reverse)])
        }
        return (try? context.fetch(descriptor)) ?? []
    }

    var lastCompletedDrive: Drive? {
        var d = FetchDescriptor<Drive>(predicate: #Predicate { $0.endDate != nil },
                                       sortBy: [SortDescriptor(\.startDate, order: .reverse)])
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    func drive(id: UUID) -> Drive? {
        var d = FetchDescriptor<Drive>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    var isDriving: Bool { tracker.state == .driving }
    var liveDistanceMeters: Double { tracker.liveDistanceMeters }
    var liveDriveStart: Date? { tracker.currentDrive?.startDate }
    var liveSpeedMps: Double { tracker.liveSpeedMps }
    var liveMaxSpeedMps: Double { tracker.currentDrive?.maxSpeedMps ?? 0 }
    var location: CLLocation? { tracker.lastLocation }

    // MARK: Vehicles

    var vehicles: [Vehicle] {
        (try? context.fetch(FetchDescriptor<Vehicle>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    /// Lowercased words that identify each vehicle, for the parser.
    var vehicleAliases: [String: UUID] {
        var out: [String: UUID] = [:]
        for v in vehicles {
            for alias in [v.name, v.make, v.model, "\(v.make) \(v.model)"] {
                let a = alias.lowercased().trimmingCharacters(in: .whitespaces)
                if a.count >= 2, !["car", "my car", "the car"].contains(a) { out[a] = v.id }
            }
        }
        return out
    }

    /// The vehicle the user means: named one, else Settings default, else favorite, else the only one.
    func resolveVehicle(_ id: UUID?) -> Vehicle? {
        let all = vehicles
        if let id, let v = all.first(where: { $0.id == id }) { return v }
        if let current = tracker.currentDrive?.vehicle { return current }
        let def = UserDefaults.standard.string(forKey: "defaultVehicleID") ?? ""
        if let v = all.first(where: { $0.id.uuidString == def }) { return v }
        if let v = all.first(where: \.isFavorite) { return v }
        return all.count == 1 ? all.first : nil
    }

    func setOdometer(_ miles: Double, for vehicle: Vehicle) {
        vehicle.odometerMiles = miles
        vehicle.odometerSetAt = Date()
        try? context.save()
    }

    // MARK: Reminders

    var openReminders: [MaintenanceReminder] {
        let d = FetchDescriptor<MaintenanceReminder>(predicate: #Predicate { !$0.isDone },
                                                     sortBy: [SortDescriptor(\.createdAt)])
        return (try? context.fetch(d)) ?? []
    }

    /// Roadit-tracked miles for a reminder's vehicle (or all vehicles when it has none).
    func trackedMiles(vehicleID: UUID?) -> Double {
        if let vehicleID, let v = vehicles.first(where: { $0.id == vehicleID }) { return v.trackedMiles }
        return completedDrives(in: nil).reduce(0) { $0 + $1.distanceMeters } / 1609.344
    }

    @discardableResult
    func addReminder(title: String, vehicle: Vehicle?, dueDate: Date?, dueTrackedMiles: Double?) -> MaintenanceReminder {
        let r = MaintenanceReminder(title: title, vehicleID: vehicle?.id, dueDate: dueDate, dueTrackedMiles: dueTrackedMiles)
        context.insert(r)
        try? context.save()
        if let dueDate { RoaditReminderNotifier.schedule(r, at: dueDate) }
        return r
    }

    /// Distance-based reminders that have just come due. Marks them so each is announced once.
    func takeNewlyDueMileageReminders() -> [MaintenanceReminder] {
        var due: [MaintenanceReminder] = []
        for r in openReminders where !r.announcedDue {
            guard let target = r.dueTrackedMiles else { continue }
            if trackedMiles(vehicleID: r.vehicleID) >= target {
                r.announcedDue = true
                due.append(r)
            }
        }
        if !due.isEmpty { try? context.save() }
        return due
    }

    func vehicleName(_ id: UUID?) -> String? {
        guard let id else { return nil }
        return vehicles.first { $0.id == id }?.name
    }
}
