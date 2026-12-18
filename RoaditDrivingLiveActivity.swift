import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

/// Lock Screen + Dynamic Island for Roadit Driving Mode.
/// Large, high-contrast, two controls only: Talk (opens Roadit listening) and Stop (mic off).
struct RoaditDrivingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RoaditDrivingAttributes.self) { context in
            LockScreenView(context: context)
                .activityBackgroundTint(Palette.background)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Palette.miles(context.state.distanceMeters)).font(.title2.bold()).monospacedDigit()
                        Text("This drive").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        ElapsedText(start: context.attributes.startDate, ended: context.state.ended)
                            .font(.title3.bold())
                        Text(Palette.mph(context.state.speedMps)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    PhasePill(phase: context.state.phase)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        Text(context.state.message).font(.footnote).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !context.state.ended { Controls(phase: context.state.phase) }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.phase.micLive ? "mic.fill" : "car.side.fill")
                    .foregroundStyle(context.state.phase.micLive ? Palette.live : Palette.accent)
            } compactTrailing: {
                Text(Palette.miles(context.state.distanceMeters)).monospacedDigit().font(.caption.bold())
            } minimal: {
                Image(systemName: context.state.phase.micLive ? "mic.fill" : "car.side.fill")
                    .foregroundStyle(context.state.phase.micLive ? Palette.live : Palette.accent)
            }
            .widgetURL(URL(string: "roadit://assistant"))
            .keylineTint(Palette.accent)
        }
    }
}

private struct LockScreenView: View {
    let context: ActivityViewContext<RoaditDrivingAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Roadit").font(.system(size: 20, weight: .heavy, design: .rounded)).italic()
                if let v = context.attributes.vehicleName {
                    Text(v).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                Spacer()
                PhasePill(phase: context.state.phase)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(Palette.miles(context.state.distanceMeters))
                    .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    ElapsedText(start: context.attributes.startDate, ended: context.state.ended)
                        .font(.headline)
                    if !context.state.ended {
                        Text(Palette.mph(context.state.speedMps)).font(.caption).foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
            Text(context.state.message).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
            if !context.state.ended { Controls(phase: context.state.phase) }
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

private struct Controls: View {
    let phase: RoaditAssistantPhase

    var body: some View {
        HStack(spacing: 10) {
            Link(destination: URL(string: "roadit://assistant?listen=1")!) {
                Label("Talk", systemImage: "mic.fill")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Palette.accent, in: Capsule())
            }
            Button(intent: StopRoaditAssistantIntent()) {
                Label(phase.micLive || phase == .speaking ? "Stop" : "Mic off", systemImage: "stop.fill")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(.white.opacity(0.15), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
    }
}

private struct PhasePill: View {
    let phase: RoaditAssistantPhase
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(phase.micLive ? Palette.live : (phase == .muted ? Color.gray : Palette.ready))
                .frame(width: 8, height: 8)
            Text(phase.label).font(.caption.bold()).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.white.opacity(0.12), in: Capsule())
    }
}

private struct ElapsedText: View {
    let start: Date
    let ended: Bool
    var body: some View {
        if ended {
            Text("Done")
        } else {
            Text(timerInterval: start...Date.distantFuture, countsDown: false)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }
}

/// Mirrors Roadit's Theme (the app's Theme type isn't compiled into the extension).
private enum Palette {
    static let background = Color(red: 0.035, green: 0.043, blue: 0.07)
    static let accent = Color(red: 0.10, green: 0.50, blue: 1.0)
    static let live = Color.red
    static let ready = Color.green

    static func miles(_ m: Double) -> String { String(format: "%.1f mi", m / 1609.344) }
    static func mph(_ mps: Double) -> String { "\(Int((max(0, mps) * 2.23694).rounded())) mph" }
}
