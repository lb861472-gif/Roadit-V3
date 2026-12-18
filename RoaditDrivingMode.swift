import Foundation
import Combine
import UIKit

/// Roadit Driving Mode. Follows the EXISTING DriveTracker (car Bluetooth, or sustained speed with
/// the walking check) instead of running a second detector, so trips and Driving Mode can't
/// disagree. Walking or cycling never starts it, because DriveTracker requires either your car's
/// Bluetooth or a sustained speed above about 13 mph.
///
/// When a drive starts:
///  - Roadit AI becomes ready (no microphone yet).
///  - Live Activity starts if Roadit is on screen; otherwise a notification explains how to reach
///    the assistant, and the Live Activity starts as soon as Roadit is opened.
///  - If Roadit is on screen, the assistant screen opens and (if enabled) hands-free listening
///    begins.
/// When it ends: mic off, Live Activity shows a summary, distance-based reminders are checked.
@MainActor
final class RoaditDrivingMode: ObservableObject {
    @Published private(set) var isActive = false
    @Published var isAssistantPresented = false

    private let tracker: DriveTracker
    private let voice: RoaditVoiceService
    private let liveActivity: RoaditLiveActivityManager
    private let data: RoaditDataProvider
    private var cancellables: Set<AnyCancellable> = []
    private var presentedThisDrive = false
    private var listenWhenActive = false

    private var autoOpen: Bool { UserDefaults.standard.object(forKey: "ai.autoOpen") as? Bool ?? true }
    private var notifyInBackground: Bool { UserDefaults.standard.object(forKey: "ai.notifyOnDrive") as? Bool ?? true }

    init(tracker: DriveTracker, voice: RoaditVoiceService, liveActivity: RoaditLiveActivityManager, data: RoaditDataProvider) {
        self.tracker = tracker
        self.voice = voice
        self.liveActivity = liveActivity
        self.data = data

        tracker.$state
            .removeDuplicates()
            .sink { [weak self] s in
                // Defer one runloop: DriveTracker finishes its own bookkeeping after publishing.
                DispatchQueue.main.async { self?.trackerStateChanged(s) }
            }
            .store(in: &cancellables)

        // Keep the Live Activity current. Throttling lives in the manager.
        Publishers.CombineLatest4(tracker.$liveDistanceMeters, tracker.$liveSpeedMps, voice.$state, voice.$isMuted)
            .sink { [weak self] _, _, _, _ in
                DispatchQueue.main.async { self?.pushLiveActivity() }
            }
            .store(in: &cancellables)
        voice.$lastResponse
            .sink { [weak self] _ in DispatchQueue.main.async { self?.pushLiveActivity() } }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.appBecameActive() }
            .store(in: &cancellables)

        // A Live Activity left over from a previous launch with no drive running.
        if tracker.state == .idle { liveActivity.end(final: nil) }
    }

    // MARK: Drive lifecycle

    private func trackerStateChanged(_ s: DriveTracker.State) {
        switch s {
        case .driving: activate()
        case .idle: deactivate()
        }
    }

    private func activate() {
        guard !isActive else { return }
        isActive = true
        presentedThisDrive = false
        voice.enterDrivingMode()
        let started = liveActivity.start(startDate: tracker.currentDrive?.startDate ?? Date(),
                                         vehicleName: tracker.currentDrive?.vehicle?.name,
                                         state: contentState())
        if UIApplication.shared.applicationState == .active {
            presentAssistantIfWanted()
        } else if !started && notifyInBackground {
            RoaditNotifications.postDrivingModeReady()
        }
    }

    private func deactivate() {
        guard isActive else { return }
        isActive = false
        voice.exitDrivingMode()
        RoaditNotifications.clearDrivingModeReady()
        var summary = contentState()
        if let last = data.lastCompletedDrive, let end = last.endDate, Date().timeIntervalSince(end) < 120 {
            summary.distanceMeters = last.distanceMeters
            summary.message = "Drive saved: \(Fmt.miles(last.distanceMeters)) in \(Fmt.duration(last.duration))"
        } else {
            summary.message = "Drive ended"
        }
        summary.speedMps = 0
        summary.phase = .ready
        summary.ended = true
        liveActivity.end(final: summary)

        let due = data.takeNewlyDueMileageReminders()
        RoaditNotifications.postMaintenanceDue(due.map(\.title))
    }

    // MARK: Foreground

    private func appBecameActive() {
        let wantsListen = listenWhenActive
        listenWhenActive = false
        if isActive {
            RoaditNotifications.clearDrivingModeReady()
            if !liveActivity.isRunning {
                liveActivity.start(startDate: tracker.currentDrive?.startDate ?? Date(),
                                   vehicleName: tracker.currentDrive?.vehicle?.name, state: contentState())
            }
            presentAssistantIfWanted()
        }
        voice.appBecameActive()
        if wantsListen { Task { await voice.startListening() } }
    }

    private func presentAssistantIfWanted() {
        guard autoOpen, !presentedThisDrive else { return }
        presentedThisDrive = true
        isAssistantPresented = true
    }

    /// From Siri ("Open Roadit assistant"), the Live Activity Talk button, or a notification tap.
    func openAssistant(listen: Bool) {
        isAssistantPresented = true
        presentedThisDrive = true
        guard listen else { return }
        // .inactive (mid-transition from a URL or Siri) already counts as foreground for the mic.
        if UIApplication.shared.applicationState != .background {
            Task { await voice.startListening() }
        } else {
            listenWhenActive = true
        }
    }

    // MARK: Live Activity content

    private func contentState() -> RoaditDrivingAttributes.ContentState {
        let phase: RoaditAssistantPhase
        if voice.isMuted { phase = .muted } else {
            switch voice.state {
            case .off, .ready: phase = .ready
            case .wakeListening: phase = .wakeListening
            case .listening: phase = .listening
            case .thinking: phase = .thinking
            case .speaking: phase = .speaking
            }
        }
        let message: String
        if let r = voice.lastResponse, !r.text.isEmpty, phase == .speaking || phase == .ready || phase == .wakeListening {
            message = r.text
        } else if phase == .ready {
            message = "Say \u{201C}Hey Siri, ask Roadit\u{201D} or tap Talk"
        } else {
            message = phase.label
        }
        return .init(distanceMeters: tracker.liveDistanceMeters, speedMps: tracker.liveSpeedMps,
                     phase: phase, message: String(message.prefix(140)))
    }

    private func pushLiveActivity() {
        guard isActive else { return }
        liveActivity.update(contentState())
    }
}
