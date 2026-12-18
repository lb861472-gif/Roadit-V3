import XCTest
@testable import Roadit

/// The parser decides which real-data query answers a spoken question, so it is tested directly.
final class RoaditCommandParserTests: XCTestCase {
    private func parse(_ s: String) -> RoaditCommand { RoaditCommandParser.parse(s) }

    func testRequiredPhrases() {
        XCTAssertEqual(parse("How far have I driven?"), .totalDistance(nil))
        XCTAssertEqual(parse("How many miles did I drive this week?"), .totalDistance(.thisWeek))
        XCTAssertEqual(parse("What's my average driving distance?"), .averageDistance(nil))
        XCTAssertEqual(parse("Show my longest drive."), .longestDrive(nil))
        XCTAssertEqual(parse("How's traffic ahead?"), .trafficAhead)
        XCTAssertEqual(parse("Find nearby public traffic cameras."), .nearbyCameras)
        XCTAssertEqual(parse("Summarize my last drive."), .lastDriveSummary)
        XCTAssertEqual(parse("How many miles are on my car?"), .vehicleMileage(vehicle: nil))
        if case .addReminder(nil, nil, nil, nil, nil) = parse("Add a maintenance reminder.") {} else {
            XCTFail("Add a maintenance reminder should ask for details")
        }
    }

    func testReminderSlots() {
        guard case let .addReminder(title, _, inMiles, _, _) = parse("Remind me to change the oil in 3,000 miles") else {
            return XCTFail()
        }
        XCTAssertEqual(title, "Change the oil")
        XCTAssertEqual(inMiles, 3000)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        guard case let .addReminder(t2, date, _, _, _) = RoaditCommandParser.parse("add a reminder for tire rotation in 2 weeks", now: now) else {
            return XCTFail()
        }
        XCTAssertEqual(t2, "Tire rotation")
        XCTAssertEqual(date, Calendar.current.date(byAdding: .weekOfYear, value: 2, to: now))
    }

    func testOdometerAndLists() {
        XCTAssertEqual(parse("set my odometer to 84,000"), .setOdometer(miles: 84_000, vehicle: nil))
        XCTAssertEqual(parse("my car has 120k miles on it"), .setOdometer(miles: 120_000, vehicle: nil))
        XCTAssertEqual(parse("what reminders do I have"), .listReminders)
        XCTAssertEqual(parse("any maintenance due"), .listReminders)
    }

    func testVehicleMatching() {
        let id = UUID()
        XCTAssertEqual(RoaditCommandParser.parse("how many miles are on my mazda", vehicleAliases: ["mazda": id]),
                       .vehicleMileage(vehicle: id))
    }

    func testStopAndUnknown() {
        XCTAssertEqual(parse("stop"), .stop)
        XCTAssertEqual(parse("thanks"), .stop)
        XCTAssertEqual(parse("what's the weather"), .unknown("what's the weather"))
    }

    func testWakePhrase() {
        XCTAssertNotNil(RoaditWakePhrase.matchEnd(in: "Hey Roadit how far have I driven"))
        XCTAssertNotNil(RoaditWakePhrase.matchEnd(in: "hey road it"))
        XCTAssertNil(RoaditWakePhrase.matchEnd(in: "how far have I driven"))
    }

    func testSpokenRoadNames() {
        XCTAssertEqual(RoadNames.spoken("I-90"), "Interstate 90")
        XCTAssertEqual(RoadNames.spoken("IR 71"), "Interstate 71")
        XCTAssertEqual(RoadNames.spoken("US-20"), "U.S. 20")
        XCTAssertEqual(RoadNames.spoken("SR-2"), "State Route 2")
    }
}
