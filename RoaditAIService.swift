import Foundation
import CoreLocation

// MARK: - Future LLM hook

/// Facts about the driver's real data, handed to a language model so it answers from them rather
/// than inventing numbers.
struct RoaditAssistantContext {
    var facts: [String: String]
    var recentTurns: [(user: String, assistant: String)]
}

/// Plug a large language model in here later (on-device Foundation Models, or a server LLM).
/// It is only consulted for requests the deterministic parser doesn't understand, and receives
/// grounded facts in `context`. Return nil to fall back to Roadit's default reply.
protocol RoaditLanguageModel {
    func respond(to utterance: String, context: RoaditAssistantContext) async throws -> String?
}

// MARK: - Responses

enum AssistantCard: Equatable {
    case drive(UUID)
    case cameras([TrafficCamera])
    case incidents([OHGOIncident])
    case reminders([String])
    case stat(title: String, value: String)
}

struct AssistantResponse: Equatable {
    var text: String
    var card: AssistantCard? = nil
    /// Roadit asked a question and should listen again straight away.
    var expectsFollowUp = false
    /// The user asked to stop; end the conversation silently.
    var endsConversation = false
}

// MARK: - Service

/// Turns what the driver said into an answer built from real Roadit data.
@MainActor
final class RoaditAIService {
    private let data: RoaditDataProvider
    var languageModel: RoaditLanguageModel?

    /// Multi-turn slot filling ("Add a maintenance reminder." → "What for?" → "Oil change").
    private enum Pending {
        case reminderTitle(dueDate: Date?, inMiles: Double?, atOdometer: Double?, vehicle: UUID?)
        case reminderDue(title: String, vehicle: UUID?)
    }
    private var pending: Pending?
    private var turns: [(user: String, assistant: String)] = []

    init(data: RoaditDataProvider) { self.data = data }

    var hasPendingQuestion: Bool { pending != nil }
    func resetConversation() { pending = nil; turns.removeAll() }

    func respond(to utterance: String) async -> AssistantResponse {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            pending = nil
            return AssistantResponse(text: "", endsConversation: true)
        }
        let command = RoaditCommandParser.parse(text, vehicleAliases: data.vehicleAliases)
        if command == .stop { pending = nil; return AssistantResponse(text: "", endsConversation: true) }

        let response: AssistantResponse
        if let p = pending, !isTopicChange(command) {
            pending = nil
            response = continuePending(p, answer: text)
        } else {
            pending = nil
            response = await handle(command, original: text)
        }
        turns.append((text, response.text))
        if turns.count > 6 { turns.removeFirst() }
        return response
    }

    /// A clear new question abandons a half-finished reminder.
    private func isTopicChange(_ c: RoaditCommand) -> Bool {
        switch c {
        case .unknown, .addReminder: return false
        default: return true
        }
    }

    func handle(_ command: RoaditCommand, original: String = "") async -> AssistantResponse {
        switch command {
        case .totalDistance(let p): return totalDistance(p)
        case .averageDistance(let p): return averageDistance(p)
        case .driveCount(let p): return driveCount(p)
        case .longestDrive(let p): return longestDrive(p)
        case .lastDriveSummary: return lastDrive()
        case .currentDrive: return currentDrive()
        case .trafficAhead: return await trafficAhead()
        case .nearbyCameras: return await nearbyCameras()
        case let .addReminder(title, date, inMiles, atOdo, vehicle):
            return addReminder(title: title, date: date, inMiles: inMiles, atOdometer: atOdo, vehicle: vehicle)
        case .listReminders: return listReminders()
        case .vehicleMileage(let v): return vehicleMileage(v)
        case let .setOdometer(miles, v): return setOdometer(miles, v)
        case .help: return help()
        case .stop: return AssistantResponse(text: "", endsConversation: true)
        case .unknown(let raw): return await unknown(raw)
        }
    }

    // MARK: Distance & drives

    private func totalDistance(_ period: RoaditPeriod?) -> AssistantResponse {
        let p = period ?? .allTime
        let iv = p.interval(now: Date())
        let drives = data.completedDrives(in: iv)
        var meters = drives.reduce(0) { $0 + $1.distanceMeters }
        var count = drives.count
        var prefix = ""
        if data.isDriving {
            let liveInPeriod = iv.map { iv in data.liveDriveStart.map { iv.contains($0) } ?? false } ?? true
            if liveInPeriod { meters += data.liveDistanceMeters; count += 1 }
            if period == nil { prefix = "This drive is \(Spoken.miles(data.liveDistanceMeters)) so far. " }
        }
        guard count > 0 else {
            return AssistantResponse(text: "You haven't recorded any drives \(p.spoken == "in total" ? "yet" : p.spoken).",
                                     card: .stat(title: "Distance \(p.spoken)", value: "0 mi"))
        }
        let scope = p == .allTime ? "in total" : p.spoken
        let text = prefix + "You've driven \(Spoken.miles(meters)) \(scope), across \(Spoken.count(count, "drive"))."
        return AssistantResponse(text: text, card: .stat(title: "Distance \(scope)", value: Fmt.miles(meters)))
    }

    private func averageDistance(_ period: RoaditPeriod?) -> AssistantResponse {
        let p = period ?? .allTime
        let drives = data.completedDrives(in: p.interval(now: Date()))
        guard !drives.isEmpty else {
            return AssistantResponse(text: "There aren't any completed drives \(p == .allTime ? "yet" : p.spoken) to average.")
        }
        let avg = drives.reduce(0) { $0 + $1.distanceMeters } / Double(drives.count)
        let avgTime = drives.reduce(0) { $0 + $1.duration } / Double(drives.count)
        let scope = p == .allTime ? "" : " \(p.spoken)"
        return AssistantResponse(
            text: "Your average drive\(scope) is \(Spoken.miles(avg)) and about \(Spoken.duration(avgTime)), based on \(Spoken.count(drives.count, "drive")).",
            card: .stat(title: "Average drive\(scope)", value: Fmt.miles(avg)))
    }

    private func driveCount(_ period: RoaditPeriod?) -> AssistantResponse {
        let p = period ?? .allTime
        let n = data.completedDrives(in: p.interval(now: Date())).count
        let scope = p == .allTime ? "in total" : p.spoken
        return AssistantResponse(text: "You've taken \(Spoken.count(n, "drive")) \(scope).",
                                 card: .stat(title: "Drives \(scope)", value: "\(n)"))
    }

    private func longestDrive(_ period: RoaditPeriod?) -> AssistantResponse {
        let p = period ?? .allTime
        guard let d = data.completedDrives(in: p.interval(now: Date())).max(by: { $0.distanceMeters < $1.distanceMeters }) else {
            return AssistantResponse(text: "There aren't any completed drives \(p == .allTime ? "yet" : p.spoken).")
        }
        let scope = p == .allTime ? "" : " \(p.spoken)"
        let car = d.vehicle.map { " in the \($0.name)" } ?? ""
        return AssistantResponse(
            text: "Your longest drive\(scope) was \(Spoken.miles(d.distanceMeters)), \(Spoken.day(d.startDate))\(car). It took \(Spoken.duration(d.duration)). It's on screen when you're parked.",
            card: .drive(d.id))
    }

    private func lastDrive() -> AssistantResponse {
        guard let d = data.lastCompletedDrive else {
            return AssistantResponse(text: "You don't have any completed drives yet.")
        }
        let car = d.vehicle.map { " in the \($0.name)" } ?? ""
        var s = "Your last drive was \(Spoken.day(d.startDate))\(car): \(Spoken.miles(d.distanceMeters)) in \(Spoken.duration(d.duration))"
        if d.avgSpeedMps > 0 { s += ", averaging \(Spoken.mph(d.avgSpeedMps))" }
        if d.maxSpeedMps > 0 { s += ", with a top speed of \(Spoken.mph(d.maxSpeedMps))" }
        return AssistantResponse(text: s + ".", card: .drive(d.id))
    }

    private func currentDrive() -> AssistantResponse {
        guard data.isDriving, let start = data.liveDriveStart else {
            return AssistantResponse(text: "You're not on a drive right now.")
        }
        let dur = Date().timeIntervalSince(start)
        var s = "You've been driving for \(Spoken.duration(dur)) and covered \(Spoken.miles(data.liveDistanceMeters))"
        if data.liveMaxSpeedMps > 0 { s += ". Top speed so far is \(Spoken.mph(data.liveMaxSpeedMps))" }
        return AssistantResponse(text: s + ".", card: .stat(title: "This drive", value: Fmt.miles(data.liveDistanceMeters)))
    }

    // MARK: Traffic & cameras (OHGO)

    private static func inOhio(_ c: CLLocationCoordinate2D) -> Bool {
        (38.3...42.1).contains(c.latitude) && (-84.9 ... -80.4).contains(c.longitude)
    }

    private func trafficAhead() async -> AssistantResponse {
        guard let loc = data.location else {
            return AssistantResponse(text: "I don't have your location yet. Check that Roadit has location access.")
        }
        guard OHGOClient.shared.hasAPIKey else {
            return AssistantResponse(text: "Live traffic needs your OHGO API key. Add it in Settings under Roadit AI when you're parked.")
        }
        guard Self.inOhio(loc.coordinate) else {
            return AssistantResponse(text: "Roadit's traffic data comes from Ohio DOT, and you're outside Ohio, so I don't have incident reports here.")
        }
        let radius = 15.0
        do {
            let all = try await OHGOClient.shared.incidents(near: loc.coordinate, radiusMiles: radius)
            let moving = loc.speed > 3 && loc.course >= 0
            let ranked = all.map { inc -> (OHGOIncident, Double, Bool) in
                let dist = loc.distance(from: CLLocation(latitude: inc.latitude, longitude: inc.longitude))
                let ahead = !moving || abs(Geo.angleDiff(Geo.bearing(loc.coordinate, inc.coordinate), loc.course)) <= 50
                return (inc, dist, ahead)
            }
            .filter { $0.2 }
            .sorted { $0.1 < $1.1 }
            let whereText = moving ? "ahead of you" : "near you"
            guard !ranked.isEmpty else {
                return AssistantResponse(text: "Ohio DOT has no reported incidents within \(Int(radius)) miles \(whereText).",
                                         card: .incidents([]))
            }
            let parts = ranked.prefix(3).map { inc, dist, _ in
                Spoken.incident(inc, miles: dist / 1609.344, ahead: moving)
            }
            let intro = ranked.count == 1 ? "There's 1 reported incident \(whereText)." :
                "There are \(ranked.count) reported incidents \(whereText) within \(Int(radius)) miles."
            return AssistantResponse(text: intro + " " + parts.joined(separator: " "),
                                     card: .incidents(ranked.prefix(5).map { $0.0 }))
        } catch {
            return AssistantResponse(text: "I couldn't get traffic from Ohio DOT right now. \(error.localizedDescription)")
        }
    }

    private func nearbyCameras() async -> AssistantResponse {
        guard let loc = data.location else {
            return AssistantResponse(text: "I don't have your location yet, so I can't find nearby cameras.")
        }
        var cams = data.cameras.cameras
        let isSample = cams.contains { $0.source == "Sample" }
        if cams.isEmpty, OHGOClient.shared.hasAPIKey, Self.inOhio(loc.coordinate) {
            cams = (try? await OHGOClient.shared.cameras(near: loc.coordinate, radiusMiles: 10).map(\.asTrafficCamera)) ?? []
        }
        let moving = loc.speed > 3 && loc.course >= 0
        let near = cams.map { ($0, loc.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))) }
            .filter { $0.1 <= 16_000 }
            .sorted { $0.1 < $1.1 }
        guard !near.isEmpty else {
            let why = OHGOClient.shared.hasAPIKey ? "Roadit's cameras come from Ohio DOT." : "Add your OHGO API key in Settings to load Ohio DOT cameras."
            return AssistantResponse(text: "There are no public traffic cameras within 10 miles. \(why)")
        }
        let top = near.prefix(3).map { cam, d -> String in
            let dir: String
            if moving {
                let diff = abs(Geo.angleDiff(Geo.bearing(loc.coordinate, cam.coordinate), loc.course))
                dir = diff <= 45 ? " ahead" : diff >= 135 ? " behind you" : " to the side"
            } else { dir = " away" }
            return "\(cam.name), \(Spoken.miles(d))\(dir)"
        }
        var text = "The nearest public traffic cameras are: " + top.joined(separator: "; ") + "."
        if near.count == 1 { text = "The nearest public traffic camera is \(top[0])." }
        if isSample { text += " These are Roadit's sample cameras; add an OHGO key for real ones." }
        return AssistantResponse(text: text, card: .cameras(near.prefix(6).map { $0.0 }))
    }

    // MARK: Maintenance & vehicles

    private func addReminder(title: String?, date: Date?, inMiles: Double?, atOdometer: Double?, vehicle: UUID?) -> AssistantResponse {
        guard let title else {
            pending = .reminderTitle(dueDate: date, inMiles: inMiles, atOdometer: atOdometer, vehicle: vehicle)
            return AssistantResponse(text: "Sure. What should I remind you about?", expectsFollowUp: true)
        }
        if date == nil && inMiles == nil && atOdometer == nil {
            pending = .reminderDue(title: title, vehicle: vehicle)
            return AssistantResponse(text: "When is \(title.lowercased()) due? Say a date, a distance like in 3,000 miles, or say no date.",
                                     expectsFollowUp: true)
        }
        return createReminder(title: title, date: date, inMiles: inMiles, atOdometer: atOdometer, vehicleID: vehicle)
    }

    private func continuePending(_ p: Pending, answer: String) -> AssistantResponse {
        switch p {
        case let .reminderTitle(date, inMiles, atOdo, vehicle):
            // The answer may itself carry a due time: "oil change in 3000 miles".
            let parsed = RoaditCommandParser.parse("remind me to " + answer, vehicleAliases: data.vehicleAliases)
            if case let .addReminder(t?, d, m, o, v) = parsed {
                return addReminder(title: t, date: date ?? d, inMiles: inMiles ?? m, atOdometer: atOdo ?? o, vehicle: vehicle ?? v)
            }
            return AssistantResponse(text: "Sorry, I didn't catch that. Try again later by saying add a maintenance reminder.")
        case let .reminderDue(title, vehicle):
            if RoaditCommandParser.matches(RoaditCommandParser.normalize(answer), #"^(no|none|no date|never|skip|whenever|not sure|no due date)\b"#) {
                return createReminder(title: title, date: nil, inMiles: nil, atOdometer: nil, vehicleID: vehicle)
            }
            let due = RoaditCommandParser.parseDue(answer)
            if due.date == nil && due.inMiles == nil && due.atOdometer == nil {
                return createReminder(title: title, date: nil, inMiles: nil, atOdometer: nil, vehicleID: vehicle,
                                      note: "I couldn't understand the due time, so I saved it without one.")
            }
            return createReminder(title: title, date: due.date, inMiles: due.inMiles, atOdometer: due.atOdometer, vehicleID: vehicle)
        }
    }

    private func createReminder(title: String, date: Date?, inMiles: Double?, atOdometer: Double?, vehicleID: UUID?,
                                note: String? = nil) -> AssistantResponse {
        let vehicle = data.resolveVehicle(vehicleID)
        let trackedNow = data.trackedMiles(vehicleID: vehicle?.id)
        var dueTracked: Double?
        var extra = note.map { " " + $0 } ?? ""
        if let inMiles { dueTracked = trackedNow + inMiles }
        if let atOdometer {
            if let odo = vehicle?.estimatedOdometerMiles {
                if atOdometer > odo { dueTracked = trackedNow + (atOdometer - odo) }
                else { extra += " Your odometer is already past \(Spoken.number(atOdometer)) miles, so I didn't set a mileage." }
            } else {
                extra += " I don't know the odometer reading yet, so I couldn't set it for \(Spoken.number(atOdometer)) miles. You can say set my odometer to, and the reading."
            }
        }
        data.addReminder(title: title, vehicle: vehicle, dueDate: date, dueTrackedMiles: dueTracked)
        var when = ""
        if let date { when += " for \(Spoken.day(date, withTime: false))" }
        if let dueTracked {
            when += (when.isEmpty ? " in " : " or in ") + Spoken.miles((dueTracked - trackedNow) * 1609.344)
        }
        let car = vehicle.map { " for the \($0.name)" } ?? ""
        let titles = data.openReminders.map(\.title)
        return AssistantResponse(text: "Done. I added \(title.lowercased())\(car)\(when).\(extra)", card: .reminders(titles))
    }

    /// For the Siri intent, where the title and due time arrive as parameters (no follow-up turn).
    func addReminderDirect(title: String, due: String?) -> AssistantResponse {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return AssistantResponse(text: "I need to know what the reminder is for.") }
        var date: Date?, inMiles: Double?, atOdo: Double?
        if let due, !due.isEmpty {
            let parsed = RoaditCommandParser.parseDue(due)
            date = parsed.date; inMiles = parsed.inMiles; atOdo = parsed.atOdometer
        }
        return createReminder(title: t.prefix(1).uppercased() + t.dropFirst(), date: date, inMiles: inMiles,
                              atOdometer: atOdo, vehicleID: nil)
    }

    private func listReminders() -> AssistantResponse {
        let open = data.openReminders
        guard !open.isEmpty else { return AssistantResponse(text: "You don't have any maintenance reminders.") }
        let items = open.prefix(3).map { r -> String in
            var s = r.title
            if let d = r.dueDate { s += ", due \(Spoken.day(d, withTime: false))" }
            if let target = r.dueTrackedMiles {
                let left = target - data.trackedMiles(vehicleID: r.vehicleID)
                s += left > 0 ? ", due in \(Spoken.miles(left * 1609.344))" : ", due now"
            }
            return s
        }
        let head = open.count == 1 ? "You have 1 reminder: " : "You have \(open.count) reminders. "
        return AssistantResponse(text: head + items.joined(separator: ". ") + ".", card: .reminders(open.map(\.title)))
    }

    private func vehicleMileage(_ id: UUID?) -> AssistantResponse {
        guard let v = data.resolveVehicle(id) else {
            if data.vehicles.isEmpty {
                return AssistantResponse(text: "You haven't added a vehicle to your Garage yet.")
            }
            return AssistantResponse(text: "Which car? You can say, for example, how many miles are on my \(data.vehicles[0].name).")
        }
        if let odo = v.estimatedOdometerMiles {
            let since = odo - (v.odometerMiles ?? odo)
            var s = "Your \(v.name) is at about \(Spoken.number(odo.rounded())) miles"
            if since >= 1 { s += ": your reading of \(Spoken.number(v.odometerMiles ?? 0)) plus \(Spoken.miles(since * 1609.344)) Roadit has tracked since" }
            return AssistantResponse(text: s + ".", card: .stat(title: v.name, value: "\(Int(odo.rounded()).formatted()) mi"))
        }
        let tracked = v.totalMeters
        return AssistantResponse(
            text: "Roadit has tracked \(Spoken.miles(tracked)) on your \(v.name) across \(Spoken.count(v.drives.count, "drive")). I don't know its odometer reading yet. You can tell me, for example, set my odometer to 84,000.",
            card: .stat(title: "\(v.name) tracked", value: Fmt.miles(tracked)))
    }

    private func setOdometer(_ miles: Double, _ id: UUID?) -> AssistantResponse {
        guard miles > 0, miles < 2_000_000 else {
            return AssistantResponse(text: "That doesn't sound like an odometer reading. Try again with the number of miles.")
        }
        guard let v = data.resolveVehicle(id) else {
            return AssistantResponse(text: data.vehicles.isEmpty ? "Add your car to the Garage first, then I can track its odometer."
                                     : "Which car is that for? Say the car's name with the reading.")
        }
        data.setOdometer(miles, for: v)
        return AssistantResponse(text: "Got it. Your \(v.name)'s odometer is set to \(Spoken.number(miles)) miles. I'll add every drive to that.",
                                 card: .stat(title: v.name, value: "\(Int(miles).formatted()) mi"))
    }

    // MARK: Help / unknown

    private func help() -> AssistantResponse {
        AssistantResponse(text: "You can ask me how far you've driven this week, to summarize your last drive, about traffic ahead, for nearby traffic cameras, how many miles are on your car, or to add a maintenance reminder.")
    }

    private func unknown(_ raw: String) async -> AssistantResponse {
        if let lm = languageModel, let answer = try? await lm.respond(to: raw, context: groundedContext()), !answer.isEmpty {
            return AssistantResponse(text: answer)
        }
        return AssistantResponse(text: "Sorry, I can't help with that yet. Try asking how far you've driven, about traffic ahead, or say add a maintenance reminder.")
    }

    /// Real numbers for a language model to ground its answer in.
    func groundedContext() -> RoaditAssistantContext {
        var f: [String: String] = [:]
        let all = data.completedDrives(in: nil)
        f["total_miles"] = String(format: "%.1f", all.reduce(0) { $0 + $1.distanceMeters } / 1609.344)
        f["drive_count"] = "\(all.count)"
        if let last = all.first {
            f["last_drive"] = "\(Fmt.miles(last.distanceMeters)), \(Fmt.duration(last.duration)), \(last.startDate.formatted())"
        }
        f["is_driving"] = data.isDriving ? "yes" : "no"
        if data.isDriving { f["current_drive_miles"] = String(format: "%.1f", data.liveDistanceMeters / 1609.344) }
        f["vehicles"] = data.vehicles.map { "\($0.name) (\($0.subtitle))" }.joined(separator: "; ")
        f["open_reminders"] = data.openReminders.map(\.title).joined(separator: "; ")
        return RoaditAssistantContext(facts: f, recentTurns: turns)
    }
}

// MARK: - Spoken formatting

/// Formatting tuned for text-to-speech ("12.4 miles", not "12.4 mi").
enum Spoken {
    static func miles(_ meters: Double) -> String {
        let mi = meters / 1609.344
        if mi < 0.1 { return "less than a tenth of a mile" }
        if abs(mi - 1) < 0.05 { return "1 mile" }
        if mi < 10 { return String(format: "%.1f miles", mi) }
        return "\(Int(mi.rounded()).formatted()) miles"
    }

    static func number(_ v: Double) -> String { Int(v.rounded()).formatted() }

    static func mph(_ mps: Double) -> String { "\(Int((mps * 2.23694).rounded())) miles per hour" }

    static func duration(_ s: TimeInterval) -> String {
        let m = max(1, Int((s / 60).rounded()))
        if m < 60 { return m == 1 ? "1 minute" : "\(m) minutes" }
        let h = m / 60, r = m % 60
        let hs = h == 1 ? "1 hour" : "\(h) hours"
        return r == 0 ? hs : "\(hs) \(r) minute\(r == 1 ? "" : "s")"
    }

    static func count(_ n: Int, _ noun: String) -> String { n == 1 ? "1 \(noun)" : "\(n) \(noun)s" }

    static func day(_ d: Date, withTime: Bool = true) -> String {
        let cal = Calendar.current
        let time = withTime ? " at \(d.formatted(date: .omitted, time: .shortened))" : ""
        if cal.isDateInToday(d) { return "today" + time }
        if cal.isDateInYesterday(d) { return "yesterday" + time }
        if cal.isDateInTomorrow(d) { return "tomorrow" + time }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: d)).day, abs(days) < 7 {
            return (days < 0 ? "on " : "this ") + d.formatted(.dateTime.weekday(.wide)) + time
        }
        return "on " + d.formatted(.dateTime.month(.wide).day()) + time
    }

    static func incident(_ i: OHGOIncident, miles: Double, ahead: Bool) -> String {
        let what = (i.category?.isEmpty == false ? i.category! : "Incident")
        var s = what
        if let r = i.routeName, !r.isEmpty {
            s += " on \(RoadNames.spoken(r))"
            if let dir = i.direction, !dir.isEmpty { s += " \(dir.lowercased())" }
        } else if let loc = i.location, !loc.isEmpty {
            s += " at \(loc)"
        }
        s += ", " + (miles < 0.1 ? "right here" : String(format: "%.1f miles", miles) + (ahead ? " ahead" : " away"))
        if let st = i.roadStatus, !st.isEmpty, st.lowercased() != "open" { s += ". \(st)" }
        return s + "."
    }
}

enum Geo {
    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }
}
