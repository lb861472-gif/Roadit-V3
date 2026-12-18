import AppIntents
import Foundation

// Siri and Shortcuts entry points for Roadit AI.
//
// These are the fully hands-free path when Roadit isn't on screen: "Hey Siri, ask Roadit…" works
// with the phone locked and Roadit in the background, because Siri owns the microphone and Roadit
// only computes the answer. Every intent answers from the same RoaditAIService as the in-app
// assistant, so the numbers are identical.

enum RoaditPeriodOption: String, AppEnum {
    case today, thisWeek, lastWeek, thisMonth, thisYear, allTime

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Time Period"
    static var caseDisplayRepresentations: [RoaditPeriodOption: DisplayRepresentation] = [
        .today: "today",
        .thisWeek: "this week",
        .lastWeek: "last week",
        .thisMonth: "this month",
        .thisYear: "this year",
        .allTime: "all time",
    ]

    var period: RoaditPeriod {
        switch self {
        case .today: return .today
        case .thisWeek: return .thisWeek
        case .lastWeek: return .lastWeek
        case .thisMonth: return .thisMonth
        case .thisYear: return .thisYear
        case .allTime: return .allTime
        }
    }
}

/// Runs a command through the shared AI service and returns Siri's spoken dialog.
@MainActor
private func answer(_ command: RoaditCommand) async -> IntentDialog {
    let r = await RoaditServices.shared.ai.handle(command)
    return IntentDialog(stringLiteral: r.text)
}

/// "Hey Siri, ask Roadit" → "What would you like to know?" → any Roadit question.
struct AskRoaditIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Roadit"
    static var description = IntentDescription("Ask Roadit AI about your drives, traffic, cameras, or maintenance.")

    @Parameter(title: "Question", requestValueDialog: "What would you like to know?")
    var question: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let ai = RoaditServices.shared.ai
        ai.resetConversation()
        var r = await ai.respond(to: question)
        // Roadit asked something back (e.g. "What should I remind you about?"): keep the
        // conversation going inside Siri, up to two more turns.
        var turns = 0
        while r.expectsFollowUp && turns < 2 {
            let reply = try await $question.requestValue(IntentDialog(stringLiteral: r.text))
            r = await ai.respond(to: reply)
            turns += 1
        }
        if r.endsConversation || r.text.isEmpty { return .result(dialog: "Okay.") }
        return .result(dialog: IntentDialog(stringLiteral: r.text))
    }
}

/// Opens Roadit straight into the listening assistant. Opening the app is what lets iOS turn
/// Roadit's own microphone on.
struct OpenRoaditAssistantIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Roadit Assistant"
    static var description = IntentDescription("Opens Roadit AI and starts listening.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        RoaditServices.shared.drivingMode.openAssistant(listen: true)
        return .result()
    }
}

struct DrivingDistanceIntent: AppIntent {
    static var title: LocalizedStringResource = "How Far Have I Driven"
    static var description = IntentDescription("Tells you how many miles you've driven.")

    @Parameter(title: "Period", default: .allTime)
    var period: RoaditPeriodOption

    static var parameterSummary: some ParameterSummary { Summary("Distance driven \(\.$period)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await answer(.totalDistance(period.period)))
    }
}

struct AverageDriveIntent: AppIntent {
    static var title: LocalizedStringResource = "Average Drive Distance"
    static var description = IntentDescription("Tells you your average drive distance.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await answer(.averageDistance(nil)))
    }
}

struct LongestDriveIntent: AppIntent {
    static var title: LocalizedStringResource = "Longest Drive"
    static var description = IntentDescription("Tells you about your longest drive.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await answer(.longestDrive(nil)))
    }
}

struct LastDriveSummaryIntent: AppIntent {
    static var title: LocalizedStringResource = "Summarize Last Drive"
    static var description = IntentDescription("Summarizes your most recent drive.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await answer(.lastDriveSummary))
    }
}

struct TrafficAheadIntent: AppIntent {
    static var title: LocalizedStringResource = "Traffic Ahead"
    static var description = IntentDescription("Reads reported Ohio DOT incidents ahead of you.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await answer(.trafficAhead))
    }
}

struct NearbyCamerasIntent: AppIntent {
    static var title: LocalizedStringResource = "Nearby Traffic Cameras"
    static var description = IntentDescription("Finds the nearest public traffic cameras.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await answer(.nearbyCameras))
    }
}

struct CarMileageIntent: AppIntent {
    static var title: LocalizedStringResource = "Miles on My Car"
    static var description = IntentDescription("Tells you your car's mileage from its odometer reading and tracked drives.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await answer(.vehicleMileage(vehicle: nil)))
    }
}

struct AddMaintenanceReminderIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Maintenance Reminder"
    static var description = IntentDescription("Adds a maintenance reminder, due by date or mileage.")

    @Parameter(title: "Reminder", requestValueDialog: "What should I remind you about?")
    var reminder: String

    @Parameter(title: "Due", description: "A date or distance, like \"next month\" or \"in 3,000 miles\".",
               requestValueDialog: "When is it due? Say a date, a distance, or no date.")
    var due: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let normalized = RoaditCommandParser.normalize(due)
        let noDue = RoaditCommandParser.matches(normalized, #"^(no|none|no date|never|skip|whenever|not sure)\b"#)
        let r = RoaditServices.shared.ai.addReminderDirect(title: reminder, due: noDue ? nil : due)
        return .result(dialog: IntentDialog(stringLiteral: r.text))
    }
}

struct RoaditShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor = .navy

    // iOS allows at most 10 App Shortcuts per app.
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskRoaditIntent(),
                    phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) a question"],
                    shortTitle: "Ask Roadit", systemImageName: "waveform")
        AppShortcut(intent: OpenRoaditAssistantIntent(),
                    phrases: ["Open \(.applicationName) assistant", "Talk to \(.applicationName)", "Start \(.applicationName) assistant"],
                    shortTitle: "Talk to Roadit", systemImageName: "mic.fill")
        AppShortcut(intent: DrivingDistanceIntent(),
                    phrases: ["How far have I driven in \(.applicationName)",
                              "How many miles did I drive \(\.$period) in \(.applicationName)",
                              "\(.applicationName) miles \(\.$period)"],
                    shortTitle: "Distance Driven", systemImageName: "road.lanes")
        AppShortcut(intent: LastDriveSummaryIntent(),
                    phrases: ["Summarize my last drive in \(.applicationName)", "\(.applicationName) last drive"],
                    shortTitle: "Last Drive", systemImageName: "clock.arrow.circlepath")
        AppShortcut(intent: TrafficAheadIntent(),
                    phrases: ["How's traffic in \(.applicationName)", "\(.applicationName) traffic ahead", "Check traffic with \(.applicationName)"],
                    shortTitle: "Traffic Ahead", systemImageName: "exclamationmark.triangle")
        AppShortcut(intent: NearbyCamerasIntent(),
                    phrases: ["Find traffic cameras in \(.applicationName)", "\(.applicationName) nearby cameras"],
                    shortTitle: "Nearby Cameras", systemImageName: "video.fill")
        AppShortcut(intent: CarMileageIntent(),
                    phrases: ["How many miles are on my car in \(.applicationName)", "\(.applicationName) odometer"],
                    shortTitle: "Car Mileage", systemImageName: "speedometer")
        AppShortcut(intent: AddMaintenanceReminderIntent(),
                    phrases: ["Add a maintenance reminder in \(.applicationName)", "\(.applicationName) maintenance reminder"],
                    shortTitle: "Maintenance Reminder", systemImageName: "wrench.and.screwdriver")
        AppShortcut(intent: LongestDriveIntent(),
                    phrases: ["Show my longest drive in \(.applicationName)", "\(.applicationName) longest drive"],
                    shortTitle: "Longest Drive", systemImageName: "trophy.fill")
        AppShortcut(intent: AverageDriveIntent(),
                    phrases: ["What's my average drive in \(.applicationName)", "\(.applicationName) average drive"],
                    shortTitle: "Average Drive", systemImageName: "chart.bar.fill")
    }
}
