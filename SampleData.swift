import Foundation
import SwiftData
import CoreLocation

enum SampleData {
    static func seed(_ ctx: ModelContext) {
        let cars = [
            Vehicle(name: "BMW 335i", make: "BMW", model: "335i", year: 2011, colorHex: "C0C5CE"),
            Vehicle(name: "Mazda 6", make: "Mazda", model: "6", year: 2014, colorHex: "D32F2F"),
            Vehicle(name: "Porsche 911", make: "Porsche", model: "911", year: 1998, colorHex: "1E40FF"),
            Vehicle(name: "Honda Civic", make: "Honda", model: "Civic", year: 2017, colorHex: "A0A4AA"),
        ]
        cars.forEach { ctx.insert($0) }
        cars[0].isFavorite = true

        let base = CLLocationCoordinate2D(latitude: 41.4993, longitude: -81.6944)
        for i in 0..<24 {
            let start = Calendar.current.date(byAdding: .hour, value: -(i * 30 + 5), to: Date())!
            let h = Double.random(in: 0...(2 * .pi))
            let length = Double.random(in: 0.02...0.15)
            let dur = Double.random(in: 600...2400)
            var pts: [RoutePoint] = []
            var dist = 0.0
            var prev: CLLocation?
            for k in 0..<30 {
                let f = Double(k) / 29
                let lat = base.latitude + length * f * cos(h) + 0.008 * sin(f * .pi * 3) * sin(h)
                let lon = base.longitude + length * f * sin(h) - 0.008 * sin(f * .pi * 3) * cos(h)
                let loc = CLLocation(latitude: lat, longitude: lon)
                if let p = prev { dist += loc.distance(from: p) }
                prev = loc
                pts.append(RoutePoint(lat: lat, lon: lon, t: start.timeIntervalSince1970 + f * dur, speed: 12 + Double.random(in: 0...14)))
            }
            let d = Drive(startDate: start)
            d.endDate = start.addingTimeInterval(dur)
            d.distanceMeters = dist
            d.maxSpeedMps = 26 + Double.random(in: 0...8)
            d.setRoute(pts)
            d.vehicle = cars.randomElement()
            ctx.insert(d)
        }
        try? ctx.save()
    }
}
