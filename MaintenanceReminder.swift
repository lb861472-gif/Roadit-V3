import Foundation
import SwiftData

/// A maintenance reminder created by voice ("remind me to change the oil in 3,000 miles") or by hand.
/// Due by date, by distance, both, or neither.
@Model
final class MaintenanceReminder {
    var id: UUID = UUID()
    var title: String
    var createdAt: Date = Date()
    /// Vehicle.id, stored as a plain value so the existing Vehicle model keeps its shape.
    var vehicleID: UUID?
    var dueDate: Date?
    /// Due when the vehicle's Roadit-tracked total reaches this many miles.
    var dueTrackedMiles: Double?
    var isDone: Bool = false
    /// Set once Roadit has announced that a distance-based reminder is due.
    var announcedDue: Bool = false

    init(title: String, vehicleID: UUID?, dueDate: Date? = nil, dueTrackedMiles: Double? = nil) {
        self.title = title
        self.vehicleID = vehicleID
        self.dueDate = dueDate
        self.dueTrackedMiles = dueTrackedMiles
    }
}

extension Vehicle {
    /// Miles Roadit has recorded for this vehicle.
    var trackedMiles: Double { totalMeters / 1609.344 }

    /// Best estimate of the odometer: the reading the user gave, plus everything tracked since.
    /// nil when no reading has been entered, so the assistant never invents a number.
    var estimatedOdometerMiles: Double? {
        guard let base = odometerMiles else { return nil }
        let since = odometerSetAt ?? .distantPast
        let added = drives.filter { $0.startDate >= since && $0.endDate != nil }
            .reduce(0) { $0 + $1.distanceMeters } / 1609.344
        return base + added
    }
}
