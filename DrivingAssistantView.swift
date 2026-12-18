import SwiftUI
import SwiftData

/// Roadit AI's full-screen voice interface.
///
/// Built for a phone in a mount: the whole screen is one tap target (tap = talk, tap again = stop),
/// text is large, and anything detailed (maps, camera snapshots, lists) is shown only when the car
/// is stopped.
struct DrivingAssistantView: View {
    @EnvironmentObject private var voice: RoaditVoiceService
    @EnvironmentObject private var tracker: DriveTracker
    @EnvironmentObject private var drivingMode: RoaditDrivingMode
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var driveToShow: Drive?
    @State private var cameraToShow: TrafficCamera?

    private var parked: Bool { tracker.state == .idle || tracker.liveSpeedMps < 2 }
    private var busy: Bool { [.listening, .thinking, .speaking].contains(voice.state) }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            LinearGradient(colors: [Theme.accent.opacity(0.18), .clear], startPoint: .top, endPoint: .center)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 12)
                AssistantVisuals(recognition: voice.recognition, state: voice.state, muted: voice.isMuted) {
                    stateLabel.padding(.top, 8)
                }
                conversation.padding(.top, 18)
                Spacer(minLength: 12)
                if let notice = voice.notice { noticeBanner(notice) }
                controls.padding(.bottom, 8)
            }
            .padding(.horizontal, 20)
        }
        .contentShape(Rectangle())
        .onTapGesture { primaryAction() }
        .foregroundStyle(.white)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = tracker.state == .driving }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .sheet(item: $driveToShow) { d in NavigationStack { DriveDetailView(drive: d) } }
        .sheet(item: $cameraToShow) { c in CameraDetailSheet(camera: c).presentationDetents([.medium]) }
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Roadit AI").font(.system(size: 22, weight: .heavy, design: .rounded)).italic()
                Text(drivingMode.isActive ? "Driving Mode" : "Assistant")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            Spacer()
            MicStatusChip(live: voice.isMicLive, muted: voice.isMuted)
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Close assistant")
        }
        .padding(.top, 8)
    }

    private var stateLabel: some View {
        Text(stateText)
            .font(.title3.weight(.semibold))
            .foregroundStyle(voice.state == .listening ? .white : Theme.secondary)
            .animation(.easeInOut(duration: 0.2), value: voice.state)
    }

    private var stateText: String {
        if voice.isMuted { return "Microphone muted" }
        switch voice.state {
        case .off, .ready: return "Tap anywhere to talk"
        case .wakeListening: return "Say \u{201C}Hey Roadit\u{201D}"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .speaking: return "Tap to stop"
        }
    }

    private var conversation: some View {
        VStack(spacing: 12) {
            if !voice.transcript.isEmpty {
                Text("\u{201C}\(voice.transcript)\u{201D}")
                    .font(.title3.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            if let r = voice.lastResponse, !r.text.isEmpty, voice.state != .listening {
                Text(r.text)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .lineLimit(parked ? 8 : 4)
                if let card = r.card { cardView(card) }
            } else if voice.transcript.isEmpty && (voice.state == .ready || voice.state == .off) {
                suggestions
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var suggestions: some View {
        VStack(spacing: 6) {
            ForEach(["\u{201C}How far have I driven this week?\u{201D}",
                     "\u{201C}How\u{2019}s traffic ahead?\u{201D}",
                     "\u{201C}Remind me to change the oil in 3,000 miles\u{201D}"], id: \.self) {
                Text($0).font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }
    }

    @ViewBuilder
    private func cardView(_ card: AssistantCard) -> some View {
        switch card {
        case .stat(let title, let value):
            VStack(spacing: 2) {
                Text(value).font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                Text(title).font(.caption).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity)
            .glassCard()
        case .drive(let id):
            if parked, let d = fetchDrive(id) {
                Button { driveToShow = d } label: {
                    Label("View drive · \(Fmt.miles(d.distanceMeters))", systemImage: "map")
                        .font(.headline).frame(maxWidth: .infinity).glassCard()
                }
                .buttonStyle(.plain)
            } else if !parked {
                parkedHint("Drive map available when you're stopped")
            }
        case .cameras(let cams):
            if parked {
                VStack(spacing: 8) {
                    ForEach(cams.prefix(3)) { c in
                        Button { cameraToShow = c } label: {
                            HStack {
                                Image(systemName: "video.fill").foregroundStyle(Theme.accent)
                                Text(c.name).lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                            }
                            .font(.subheadline)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .glassCard()
            } else {
                parkedHint("Camera snapshots available when you're stopped")
            }
        case .incidents(let items):
            if parked && !items.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items.prefix(3)) { i in
                        Label("\(i.category ?? "Incident") · \(i.routeName ?? i.location ?? "")",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline).lineLimit(1)
                            .foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard()
            }
        case .reminders(let titles):
            if parked && !titles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(titles.prefix(4), id: \.self) { t in
                        Label(t, systemImage: "wrench.and.screwdriver").font(.subheadline).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard()
            }
        }
    }

    private func parkedHint(_ text: String) -> some View {
        Label(text, systemImage: "parkingsign.circle").font(.caption).foregroundStyle(Theme.secondary)
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(.yellow)
            Text(text).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            Button { voice.notice = nil } label: { Image(systemName: "xmark").font(.caption.bold()) }
                .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
        .padding(.bottom, 12)
    }

    private var controls: some View {
        HStack(alignment: .top, spacing: 28) {
            AssistantControlButton(systemImage: voice.isMuted ? "mic.slash.fill" : "mic.slash",
                                   label: voice.isMuted ? "Unmute" : "Mute",
                                   tint: voice.isMuted ? .red : .white, filled: voice.isMuted) {
                voice.toggleMute()
            }
            AssistantControlButton(systemImage: busy ? "stop.fill" : "mic.fill",
                                   label: busy ? "Stop" : "Talk",
                                   tint: busy ? .red : Theme.accent, size: 84, filled: true) {
                primaryAction()
            }
            AssistantControlButton(systemImage: "xmark", label: "Close") { dismiss() }
        }
    }

    // MARK: Actions

    private func primaryAction() {
        if busy {
            voice.stopEverything()
            voice.startHandsFreeIfPossible()
        } else {
            Task { await voice.startListening() }
        }
    }

    private func fetchDrive(_ id: UUID) -> Drive? {
        var d = FetchDescriptor<Drive>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? ctx.fetch(d).first
    }
}

/// Observes the recognizer directly so only the orb and waveform redraw with the mic level.
private struct AssistantVisuals<Caption: View>: View {
    @ObservedObject var recognition: RoaditSpeechRecognition
    let state: RoaditVoiceService.State
    let muted: Bool
    @ViewBuilder let label: () -> Caption

    var body: some View {
        VStack(spacing: 0) {
            AssistantOrb(state: state, level: recognition.level, muted: muted)
            label()
            AssistantWaveform(level: recognition.level, state: state)
                .padding(.horizontal, 40).padding(.top, 14)
        }
    }
}
