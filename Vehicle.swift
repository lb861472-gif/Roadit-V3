import Foundation
import SwiftData

@Model
final class Vehicle {
    var id: UUID = UUID()
    var name: String
    var make: String
    var model: String
    var year: Int
    var colorHex: String
    @Attribute(.externalStorage) var photoData: Data?
    var isFavorite: Bool = false
    var createdAt: Date = Date()
    /// Odometer reading the user entered (Garage or "set my odometer to 84,000"), and when.
    /// Optional with no value by default, so existing stores migrate automatically.
    var odometerMiles: Double?
    var odometerSetAt: Date?
    @Relationship(deleteRule: .nullify, inverse: \Drive.vehicle) var drives: [Drive] = []

    init(name: String, make: String, model: String, year: Int, colorHex: String, photoData: Data? = nil) {
        self.name = name; self.make = make; self.model = model
        self.year = year; self.colorHex = colorHex; self.photoData = photoData
    }

    var totalMeters: Double { drives.reduce(0) { $0 + $1.distanceMeters } }
    var subtitle: String { "\(year) • \(make) \(model)" }
}
