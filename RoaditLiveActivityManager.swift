import Foundation
import ActivityKit
import UIKit

/// Shows Roadit's driving status on the Lock Screen and Dynamic Island.
///
/// iOS rule: a Live Activity can only be *started* while the app is in the foreground (otherwise
/// ActivityKit throws `.visibility`). Updating and ending work from the background, which Roadit
/// can do because it runs with background location during a drive. So when a drive is detected
/// in the background, `start` returns false and RoaditDrivingMode starts it the next time Roadit
/// is opened (and posts a notification in the meantime).
@MainActor
final class RoaditLiveActivityManager {
    private var activity: Activity<RoaditDrivingAttributes>?
    private var lastState: RoaditDrivingAttributes.ContentState?
    private var lastUpdate = Date.distantPast

    init() {
        // Re-adopt an activity left running if iOS relaunched the app mid-drive.
        activity = Activity<RoaditDrivingAttributes>.activities.first { $0.activityState == .active }
    }

    var isRunning: Bool { activity?.activityState == .active }

    var areActivitiesEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// Returns true if an activity is running after this call.
    @discardableResult
    func start(startDate: Date, vehicleName: String?, state: RoaditDrivingAttributes.ContentState) -> Bool {
        if isRunning { update(state, force: true); return true }
        guard areActivitiesEnabled, UIApplication.shared.applicationState != .background else { return false }
        do {
            activity = try Activity.request(
                attributes: RoaditDrivingAttributes(startDate: startDate, vehicleName: vehicleName),
                content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(30 * 60)),
                pushType: nil)
            lastState = state
            lastUpdate = Date()
            return true
        } catch {
            return false
        }
    }

    /// Throttled: distance-only changes go out at most every 15 s; phase changes immediately.
    func update(_ state: RoaditDrivingAttributes.ContentState, force: Bool = false) {
        guard let activity, isRunning, state != lastState else { return }
        let phaseChanged = state.phase != lastState?.phase || state.message != lastState?.message
        guard force || phaseChanged || Date().timeIntervalSince(lastUpdate) >= 15 else { return }
        lastState = state
        lastUpdate = Date()
        Task {
            await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(30 * 60)))
        }
    }

    /// Ends with a final summary that stays on the Lock Screen for a few minutes.
    func end(final state: RoaditDrivingAttributes.ContentState?) {
        let all = Activity<RoaditDrivingAttributes>.activities
        activity = nil
        lastState = nil
        Task {
            for a in all {
                if let state {
                    await a.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(5 * 60)))
                } else {
                    await a.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
    }
}
