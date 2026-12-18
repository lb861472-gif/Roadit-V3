import Foundation
import CoreLocation
import CoreMotion
import SwiftData

/// Drive lifecycle:
///  START  -> your car's Bluetooth connects (or, if no car is set, sustained speed > ~13 mph)
///  END    -> your car's Bluetooth disconnects (30s grace), or, with no car set, you start walking.
///  Sitting at lights / stop signs / in traffic NEVER ends a drive.
final class DriveTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum State { case idle, driving }

    @Published private(set) var state: State = .idle
    @Published private(set) var currentDrive: Drive?
    @Published private(set) var liveCoordinates: [CLLocationCoordinate2D] = []
    @Published private(set) var liveDistanceMeters = 0.0
    @Published private(set) var liveSpeedMps = 0.0
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    /// Most recent accurate fix from the existing location pipeline. Roadit AI reads this for
    /// "traffic ahead" and "nearby cameras" instead of running a second location manager.
    @Published private(set) var lastLocation: CLLocation?

    let car: CarConnectionMonitor
    let alerts = CameraAlertService()

    private let manager = CLLocationManager()
    private let motion = CMMotionActivityManager()
    private var context: ModelContext?
    private var points: [RoutePoint] = []
    private var lastAccepted: CLLocation?
    private var fastCount = 0
    private var pendingEnd: DispatchWorkItem?
    private var walkEnd: DispatchWorkItem?

    private let minSavedMeters = 160.0       // ~0.1 mi; shorter "drives" are discarded
    private let disconnectGrace: TimeInterval = 30

    private var autoDetect: Bool { UserDefaults.standard.object(forKey: "autoDetect") as? Bool ?? true }

    init(car: CarConnectionMonitor) {
        self.car = car
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false   // critical: never pause at red lights
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        authorization = manager.authorizationStatus
        car.onConnect = { [weak self] in self?.carConnected() }
        car.onDisconnect = { [weak self] in self?.carDisconnected() }
    }

    // MARK: Setup

    func attach(context: ModelContext) {
        self.context = context
        let open = (try? context.fetch(FetchDescriptor<Drive>(predicate: #Predicate<Drive> { $0.endDate == nil }))) ?? []
        for d in open {
            let lastT = d.route.last.map { Date(timeIntervalSince1970: $0.t) } ?? d.startDate
            if state == .idle && (car.isCarConnected || Date().timeIntervalSince(lastT) < 300) {
                resume(d)
            } else {
                finalize(d, at: lastT)
            }
        }
        if state == .idle {
            enterIdle()
            if car.isCarConnected && autoDetect { begin() }
        }
        startMotionUpdates()
    }

    func requestPermissions() { manager.requestWhenInUseAuthorization() }

    // MARK: Public controls

    func startManually() { begin() }
    func endManually() { end(at: Date()) }

    // MARK: State machine

    private func carConnected() {
        pendingEnd?.cancel(); pendingEnd = nil
        if state == .idle && autoDetect { begin() }
    }

    private func carDisconnected() {
        guard state == .driving else { return }
        let t = Date()
        pendingEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.end(at: t) }
        pendingEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + disconnectGrace, execute: work)
    }

    private func begin() {
        guard state == .idle, let context else { return }
        let drive = Drive(startDate: Date())
        drive.vehicle = defaultVehicle(in: context)
        context.insert(drive)
        try? context.save()
        currentDrive = drive
        points = []; liveCoordinates = []; liveDistanceMeters = 0; lastAccepted = nil; fastCount = 0
        state = .driving
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 5
        manager.startUpdatingLocation()
    }

    private func resume(_ drive: Drive) {
        currentDrive = drive
        points = drive.route
        liveCoordinates = points.map(\.coordinate)
        liveDistanceMeters = drive.distanceMeters
        lastAccepted = nil
        state = .driving
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 5
        manager.startUpdatingLocation()
    }

    private func end(at date: Date) {
        guard state == .driving, let drive = currentDrive else { return }
        pendingEnd?.cancel(); pendingEnd = nil
        walkEnd?.cancel(); walkEnd = nil
        drive.distanceMeters = liveDistanceMeters
        drive.setRoute(points)
        finalize(drive, at: date)
        state = .idle
        currentDrive = nil
        liveCoordinates = []
        liveSpeedMps = 0
        enterIdle()
    }

    private func finalize(_ drive: Drive, at date: Date) {
        drive.endDate = max(date, drive.startDate)
        if drive.distanceMeters < minSavedMeters { context?.delete(drive) }
        try? context?.save()
    }

    private func enterIdle() {
        guard autoDetect else { manager.stopUpdatingLocation(); return }
        let hasCar = car.hasSavedCar
        // Low-power continuous updates keep the app alive in the background so it can see the car connect.
        manager.desiredAccuracy = hasCar ? kCLLocationAccuracyThreeKilometers : kCLLocationAccuracyHundredMeters
        manager.distanceFilter = hasCar ? 500 : 50
        manager.startUpdatingLocation()
        manager.startMonitoringSignificantLocationChanges() // relaunch safety net if iOS kills the app
    }

    private func defaultVehicle(in ctx: ModelContext) -> Vehicle? {
        let id = UserDefaults.standard.string(forKey: "defaultVehicleID") ?? ""
        let all = (try? ctx.fetch(FetchDescriptor<Vehicle>())) ?? []
        return all.first { $0.id.uuidString == id }
    }

    // MARK: Location

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let newest = locations.last(where: { $0.horizontalAccuracy >= 0 }) {
            if lastLocation == nil || newest.horizontalAccuracy <= 1000 { lastLocation = newest }
        }
        for loc in locations {
            guard loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 65 else { continue }
            if state == .idle {
                considerFallbackStart(loc)
            } else {
                record(loc)
            }
        }
    }

    private func considerFallbackStart(_ loc: CLLocation) {
        guard autoDetect, !car.hasSavedCar else { return }
        fastCount = loc.speed > 6 ? fastCount + 1 : 0
        if fastCount >= 2 {
            begin()
            record(loc)
        }
    }

    private func record(_ loc: CLLocation) {
        guard let drive = currentDrive else { return }
        liveSpeedMps = max(0, loc.speed)

        // Stopped (light, stop sign, traffic): drive stays open, we just don't log GPS jitter.
        if loc.speed >= 0 && loc.speed < 0.8 && lastAccepted != nil { return }

        if let last = lastAccepted {
            let d = loc.distance(from: last)
            let dt = loc.timestamp.timeIntervalSince(last.timestamp)
            guard dt > 0, d / dt < 90 else { return }   // reject GPS glitches
            liveDistanceMeters += d
        }
        lastAccepted = loc
        points.append(RoutePoint(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                 t: loc.timestamp.timeIntervalSince1970, speed: max(0, loc.speed)))
        liveCoordinates.append(loc.coordinate)
        drive.maxSpeedMps = max(drive.maxSpeedMps, loc.speed)
        alerts.update(location: loc)
        if points.count % 20 == 0 {   // checkpoint so a crash/kill doesn't lose the trip
            drive.distanceMeters = liveDistanceMeters
            drive.setRoute(points)
            try? context?.save()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        if authorization == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
        if state == .idle { enterIdle() }
    }

    // MARK: "Got out of the car" fallback (only when the car Bluetooth isn't the authority)

    private func startMotionUpdates() {
        guard CMMotionActivityManager.isActivityAvailable() else { return }
        motion.startActivityUpdates(to: .main) { [weak self] activity in
            self?.handleMotion(activity)
        }
    }

    private func handleMotion(_ a: CMMotionActivity?) {
        guard let a, state == .driving, !car.isCarConnected else { walkEnd?.cancel(); walkEnd = nil; return }
        if a.walking && a.confidence != .low {
            guard walkEnd == nil else { return }
            let t = Date()
            let work = DispatchWorkItem { [weak self] in self?.end(at: t) }
            walkEnd = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
        } else if a.automotive {
            walkEnd?.cancel(); walkEnd = nil
        }
    }
}
