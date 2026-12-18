import CoreLocation

/// Speaks "Traffic camera ahead, <street>, <n> feet" for cameras in front of you.
final class CameraAlertService {
    var cameras: [TrafficCamera] = []
    private var lastSpoken: [String: Date] = [:]

    private var enabled: Bool { UserDefaults.standard.object(forKey: "voiceAlerts") as? Bool ?? true }
    private var radiusFeet: Double {
        let v = UserDefaults.standard.double(forKey: "alertFeet")
        return v > 0 ? v : 1500
    }

    func update(location: CLLocation) {
        guard enabled, location.speed > 2, location.course >= 0 else { return }
        let trigger = max(radiusFeet, location.speed * 3.28084 * 12) // at least ~12s of warning
        var best: (TrafficCamera, Double)?
        for cam in cameras {
            let feet = location.distance(from: CLLocation(latitude: cam.latitude, longitude: cam.longitude)) * 3.28084
            guard feet <= trigger, feet >= 75 else { continue }
            let diff = abs(angleDiff(bearing(from: location.coordinate, to: cam.coordinate), location.course))
            guard diff <= 30 else { continue }   // only cameras in front of you
            if let t = lastSpoken[cam.id], Date().timeIntervalSince(t) < 600 { continue }
            if best == nil || feet < best!.1 { best = (cam, feet) }
        }
        if let (cam, feet) = best {
            lastSpoken[cam.id] = Date()
            let rounded = max(100, Int((feet / 100).rounded()) * 100)
            SpeechService.shared.speak("Traffic camera ahead, \(cam.street), \(rounded) feet.")
        }
    }

    private func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    private func angleDiff(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }
}
