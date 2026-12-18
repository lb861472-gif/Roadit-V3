import Foundation
import SwiftData
import CoreLocation

struct RoutePoint: Codable {
    var lat: Double
    var lon: Double
    var t: Double      // unix time
    var speed: Double  // m/s
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

@Model
final class Drive {
    var id: UUID = UUID()
    var startDate: Date
    var endDate: Date?
    var distanceMeters: Double = 0
    var maxSpeedMps: Double = 0
    var routeData: Data = Data()
    var vehicle: Vehicle?

    init(startDate: Date) { self.startDate = startDate }

    var duration: TimeInterval { (endDate ?? Date()).timeIntervalSince(startDate) }
    var avgSpeedMps: Double { duration > 0 ? distanceMeters / duration : 0 }
    var route: [RoutePoint] { (try? JSONDecoder().decode([RoutePoint].self, from: routeData)) ?? [] }
    func setRoute(_ pts: [RoutePoint]) { routeData = (try? JSONEncoder().encode(pts)) ?? Data() }
}
