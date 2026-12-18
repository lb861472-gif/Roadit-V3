import Foundation

/// A time range spoken by the driver.
enum RoaditPeriod: Equatable {
    case today, yesterday, thisWeek, lastWeek, thisMonth, lastMonth, thisYear, allTime

    /// nil means "all time".
    func interval(now: Date, calendar: Calendar = .current) -> DateInterval? {
        let cal = calendar
        func start(of c: Calendar.Component, offset: Int = 0) -> DateInterval? {
            guard let base = cal.date(byAdding: c, value: offset, to: now),
                  let iv = cal.dateInterval(of: c, for: base) else { return nil }
            return iv
        }
        switch self {
        case .today: return start(of: .day)
        case .yesterday: return start(of: .day, offset: -1)
        case .thisWeek: return start(of: .weekOfYear)
        case .lastWeek: return start(of: .weekOfYear, offset: -1)
        case .thisMonth: return start(of: .month)
        case .lastMonth: return start(of: .month, offset: -1)
        case .thisYear: return start(of: .year)
        case .allTime: return nil
        }
    }

    var spoken: String {
        switch self {
        case .today: return "today"
        case .yesterday: return "yesterday"
        case .thisWeek: return "this week"
        case .lastWeek: return "last week"
        case .thisMonth: return "this month"
        case .lastMonth: return "last month"
        case .thisYear: return "this year"
        case .allTime: return "in total"
        }
    }
}

/// Everything Roadit AI knows how to do. Each case is answered from real Roadit data.
enum RoaditCommand: Equatable {
    case totalDistance(RoaditPeriod?)
    case averageDistance(RoaditPeriod?)
    case driveCount(RoaditPeriod?)
    case longestDrive(RoaditPeriod?)
    case lastDriveSummary
    case currentDrive
    case trafficAhead
    case nearbyCameras
    case addReminder(title: String?, dueDate: Date?, dueInMiles: Double?, dueAtOdometer: Double?, vehicle: UUID?)
    case listReminders
    case vehicleMileage(vehicle: UUID?)
    case setOdometer(miles: Double, vehicle: UUID?)
    case stop
    case help
    case unknown(String)
}

/// Rule-based natural-language understanding for driving questions.
///
/// Deterministic on purpose: answers about the driver's own data must never be guessed. A future
/// LLM (see RoaditLanguageModel) only handles what this parser returns `.unknown` for.
enum RoaditCommandParser {
    /// - Parameter vehicleAliases: lowercased words that identify a vehicle ("bmw", "335i", "mazda").
    static func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current,
                      vehicleAliases: [String: UUID] = [:]) -> RoaditCommand {
        let t = normalize(raw)
        guard !t.isEmpty else { return .unknown(raw) }
        let vehicle = matchVehicle(t, vehicleAliases)

        if matches(t, #"^(stop|cancel|never ?mind|be quiet|quiet|shut up|that'?s all|that is all|nothing|no thanks?|thank you|thanks)$"#) {
            return .stop
        }
        if matches(t, #"\b(what can you do|help me|what do you know|help)\b"#) { return .help }

        // Odometer: "set my odometer to 84,000", "my mazda has 120k miles on it"
        if let n = firstNumber(in: t, after: #"(?:odometer|mileage)\b[^0-9]*?(?:to|is|at|reads|says|of)?\s*"#),
           matches(t, #"\b(set|update|change|reads|says|is at|is now|at)\b"#) {
            return .setOdometer(miles: n, vehicle: vehicle)
        }
        if let n = firstNumber(in: t, after: #"\b(?:has|have|got|with)\s+"#), matches(t, #"\bmiles on (it|her|him|the|my)\b"#) {
            return .setOdometer(miles: n, vehicle: vehicle)
        }

        if matches(t, #"\bremind(er|ers)?\b"#) || matches(t, #"\b(add|create|new|set|schedule)\b.*\bmaintenance\b"#) {
            if matches(t, #"\b(what|which|list|show|read|any|upcoming|due|my reminders|my maintenance)\b"#)
                && !matches(t, #"\b(add|create|new|set|schedule|remind me)\b"#) {
                return .listReminders
            }
            return parseReminder(t, now: now, calendar: calendar, vehicle: vehicle)
        }
        if matches(t, #"\bmaintenance\b"#) { return .listReminders }

        if matches(t, #"\b(on my|on the|on it|on your|odometer|mileage on|miles does (my|the)|miles is (my|the)|miles are on)\b"#)
            && matches(t, #"\b(miles|odometer|mileage)\b"#) && !matches(t, #"\b(drive|drove|driven)\b"#) {
            return .vehicleMileage(vehicle: vehicle)
        }

        // Cameras before traffic: "find nearby traffic cameras" is about cameras.
        if matches(t, #"\bcam(era|eras)\b"#) { return .nearbyCameras }
        if matches(t, #"\b(traffic|accident|accidents|crash|crashes|incident|incidents|road ahead|construction|closure|closures|delay|delays|backup|backed up|slowdown)\b"#) {
            return .trafficAhead
        }

        let period = parsePeriod(t)
        if matches(t, #"\b(this drive|this trip|current drive|current trip|so far|how long have i been driving)\b"#) {
            return .currentDrive
        }
        if matches(t, #"\b(last|previous|recent|latest|most recent)\s+(drive|trip)\b"#) || matches(t, #"\b(summari[sz]e|summary|recap)\b"#) {
            return .lastDriveSummary
        }
        if matches(t, #"\b(longest|furthest|farthest|biggest)\b"#) { return .longestDrive(period) }
        if matches(t, #"\b(average|typical|mean|usually)\b"#) { return .averageDistance(period) }
        if matches(t, #"\bhow many (drives|trips|times)\b|\bnumber of (drives|trips)\b|\bcount\b"#) { return .driveCount(period) }
        if matches(t, #"\b(how far|how many miles|distance|total miles|miles did i|miles have i|driven|mileage)\b"#) {
            return .totalDistance(period)
        }
        return .unknown(raw)
    }

    // MARK: Reminders

    private static func parseReminder(_ t: String, now: Date, calendar: Calendar, vehicle: UUID?) -> RoaditCommand {
        var rest = t
        var dueInMiles: Double?
        var dueAtOdometer: Double?
        var dueDate: Date?

        if let n = extractNumber(&rest, #"\b(?:in|after|every)\s+(?:another\s+)?([\d.,]+\s*(?:k|thousand)?)\s*(?:more\s+)?miles\b"#) {
            dueInMiles = n
        } else if let n = extractNumber(&rest, #"\b(?:at|when (?:it|the odometer|i) (?:hits|reaches|gets to))\s+([\d.,]+\s*(?:k|thousand)?)\s*miles\b"#) {
            dueAtOdometer = n
        }

        // Relative dates the data detector doesn't handle well.
        let rel = try! NSRegularExpression(pattern: #"\bin\s+(a|an|one|two|three|four|five|six|\d+)\s+(day|days|week|weeks|month|months|year|years)\b"#)
        if let m = rel.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
           let qr = Range(m.range(at: 1), in: rest), let ur = Range(m.range(at: 2), in: rest), let whole = Range(m.range, in: rest) {
            let q = wordNumber(String(rest[qr])) ?? 1
            let unit = String(rest[ur])
            let comp: Calendar.Component = unit.hasPrefix("day") ? .day : unit.hasPrefix("week") ? .weekOfYear : unit.hasPrefix("month") ? .month : .year
            dueDate = calendar.date(byAdding: comp, value: Int(q), to: now)
            rest.removeSubrange(whole)
        } else if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
                  let m = detector.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
                  let d = m.date, let r = Range(m.range, in: rest) {
            dueDate = d
            rest.removeSubrange(r)
        }

        // Strip the command words to leave the thing to remember.
        let prefixes = [
            #"^(please\s+)?(can you\s+)?(add|create|make|set|schedule|new)\s+(a\s+|an\s+|another\s+)?(new\s+)?(maintenance\s+)?(reminder|maintenance item|maintenance)\b"#,
            #"^(please\s+)?remind me\b"#,
            #"^(a\s+)?(maintenance\s+)?reminder\b"#,
        ]
        for p in prefixes { rest = rest.replacingOccurrences(of: p, with: "", options: .regularExpression) }
        rest = rest.replacingOccurrences(of: #"\b(for|on|of)\s+(my|the)\s+\w+\s*$"#, with: "", options: .regularExpression)
        rest = rest.replacingOccurrences(of: #"^\s*(to|for|about|that|i need to|i should|:)\s+"#, with: "", options: .regularExpression)
        rest = rest.replacingOccurrences(of: #"\s+(on|by|at|in|for)\s*$"#, with: "", options: .regularExpression)
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;-"))
        let title: String? = rest.isEmpty || matches(rest, #"^(a|an|the|it|one|something)$"#) ? nil : rest.prefix(1).uppercased() + rest.dropFirst()
        return .addReminder(title: title, dueDate: dueDate, dueInMiles: dueInMiles, dueAtOdometer: dueAtOdometer, vehicle: vehicle)
    }

    /// Parses a follow-up answer to "When is it due?" (e.g. "in 3000 miles", "next month", "no").
    static func parseDue(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> (date: Date?, inMiles: Double?, atOdometer: Double?) {
        if case let .addReminder(_, d, m, o, _) = parseReminder(normalize(raw), now: now, calendar: calendar, vehicle: nil) {
            return (d, m, o)
        }
        return (nil, nil, nil)
    }

    // MARK: Helpers

    static func parsePeriod(_ t: String) -> RoaditPeriod? {
        if matches(t, #"\btoday\b"#) { return .today }
        if matches(t, #"\byesterday\b"#) { return .yesterday }
        if matches(t, #"\b(last|past|previous) week\b"#) { return .lastWeek }
        if matches(t, #"\bthis week\b|\bweek\b"#) { return .thisWeek }
        if matches(t, #"\b(last|past|previous) month\b"#) { return .lastMonth }
        if matches(t, #"\bthis month\b|\bmonth\b"#) { return .thisMonth }
        if matches(t, #"\bthis year\b|\byear\b"#) { return .thisYear }
        if matches(t, #"\b(all time|ever|total|overall|altogether|lifetime)\b"#) { return .allTime }
        return nil
    }

    static func normalize(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"[?!]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }

    static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "3,000" → 3000, "84k" → 84000, "120 thousand" → 120000.
    static func number(_ s: String) -> Double? {
        var x = s.lowercased().replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        var mult = 1.0
        if x.hasSuffix("thousand") { mult = 1000; x = String(x.dropLast(8)).trimmingCharacters(in: .whitespaces) }
        else if x.hasSuffix("k") { mult = 1000; x = String(x.dropLast()).trimmingCharacters(in: .whitespaces) }
        if let v = Double(x) { return v * mult }
        return wordNumber(x).map { $0 * mult }
    }

    private static func wordNumber(_ s: String) -> Double? {
        let words = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
                     "seven": 7, "eight": 8, "nine": 9, "ten": 10, "twelve": 12]
        if let w = words[s] { return Double(w) }
        return Double(s)
    }

    private static func firstNumber(in t: String, after prefix: String) -> Double? {
        let re = try! NSRegularExpression(pattern: prefix + #"([\d][\d,.]*\s*(?:k|thousand)?)"#)
        guard let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let r = Range(m.range(at: 1), in: t) else { return nil }
        return number(String(t[r]))
    }

    /// Finds `pattern`, returns its first capture as a number and removes the whole match from `s`.
    private static func extractNumber(_ s: inout String, _ pattern: String) -> Double? {
        let re = try! NSRegularExpression(pattern: pattern)
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let nr = Range(m.range(at: 1), in: s), let whole = Range(m.range, in: s),
              let n = number(String(s[nr])) else { return nil }
        s.removeSubrange(whole)
        return n
    }

    private static func matchVehicle(_ t: String, _ aliases: [String: UUID]) -> UUID? {
        // Longest alias first so "honda civic" beats "civic".
        for alias in aliases.keys.sorted(by: { $0.count > $1.count }) where alias.count >= 2 {
            let escaped = NSRegularExpression.escapedPattern(for: alias)
            if matches(t, "\\b\(escaped)\\b") { return aliases[alias] }
        }
        return nil
    }
}
