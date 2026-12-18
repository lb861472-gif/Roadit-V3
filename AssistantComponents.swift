import SwiftUI

/// Always-truthful microphone indicator. Red whenever audio is being captured.
struct MicStatusChip: View {
    let live: Bool
    let muted: Bool
    var compact = false

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                if live {
                    Circle().fill(Color.red.opacity(0.35)).frame(width: 16, height: 16)
                        .scaleEffect(pulse ? 1.4 : 0.8).opacity(pulse ? 0 : 1)
                }
                Image(systemName: muted ? "mic.slash.fill" : (live ? "mic.fill" : "mic"))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(live ? Color.red : Theme.secondary)
            }
            .frame(width: 16, height: 16)
            if !compact {
                Text(muted ? "Muted" : (live ? "Mic on" : "Mic off"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(live ? .white : Theme.secondary)
            }
        }
        .padding(.horizontal, compact ? 6 : 10).padding(.vertical, 6)
        .background(live ? Color.red.opacity(0.22) : Color.white.opacity(0.08), in: Capsule())
        .overlay(Capsule().strokeBorder(live ? Color.red.opacity(0.6) : .clear, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(muted ? "Microphone muted" : (live ? "Microphone on" : "Microphone off"))
        .onAppear { withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) { pulse = true } }
    }
}

/// The animated centerpiece: breathes when ready, reacts to your voice when listening, ripples
/// when Roadit is speaking, spins while thinking.
struct AssistantOrb: View {
    let state: RoaditVoiceService.State
    let level: Float
    let muted: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: state == .off || muted)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .stroke(ringColor.opacity(0.35 - Double(i) * 0.09), lineWidth: 2)
                        .scaleEffect(ringScale(i, t))
                }
                if state == .thinking {
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(t * 240))
                        .padding(-10)
                }
                Circle()
                    .fill(RadialGradient(colors: [coreColor.opacity(0.95), coreColor.opacity(0.35), .clear],
                                         center: .center, startRadius: 4, endRadius: 90))
                    .scaleEffect(coreScale(t))
                Image(systemName: icon)
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 180, height: 180)
        }
        .accessibilityHidden(true)
    }

    private var icon: String {
        if muted { return "mic.slash.fill" }
        switch state {
        case .listening, .wakeListening: return "mic.fill"
        case .speaking: return "waveform"
        case .thinking: return "ellipsis"
        default: return "mic"
        }
    }

    private var coreColor: Color {
        if muted { return .gray }
        switch state {
        case .listening: return Theme.accent
        case .speaking: return Color(red: 0.55, green: 0.75, blue: 1.0)
        case .wakeListening: return Theme.accent.opacity(0.7)
        default: return Theme.accent.opacity(0.5)
        }
    }

    private var ringColor: Color { state == .listening ? Theme.accent : .white }

    private func ringScale(_ i: Int, _ t: TimeInterval) -> CGFloat {
        let base = 0.62 + CGFloat(i) * 0.16
        switch state {
        case .listening: return base + CGFloat(level) * 0.35 * CGFloat(i + 1) / 3
        case .speaking: return base + 0.06 * CGFloat(sin(t * 4 + Double(i)))
        case .wakeListening: return base + 0.03 * CGFloat(sin(t * 1.4 + Double(i)))
        default: return base
        }
    }

    private func coreScale(_ t: TimeInterval) -> CGFloat {
        switch state {
        case .listening: return 0.85 + CGFloat(level) * 0.4
        case .speaking: return 0.9 + 0.06 * CGFloat(sin(t * 6))
        case .ready, .wakeListening: return 0.85 + 0.03 * CGFloat(sin(t * 1.5))
        default: return 0.85
        }
    }
}

/// Bar waveform. Live mic level while listening; a gentle animated pattern while Roadit speaks
/// (iOS doesn't expose the synthesizer's output level).
struct AssistantWaveform: View {
    let level: Float
    let state: RoaditVoiceService.State

    @State private var history: [CGFloat] = Array(repeating: 0.04, count: 36)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: state != .speaking)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { gc, size in
                let n = history.count
                let gap: CGFloat = 4
                let w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
                for i in 0..<n {
                    let v: CGFloat
                    switch state {
                    case .speaking:
                        v = 0.18 + 0.32 * abs(CGFloat(sin(t * 5 + Double(i) * 0.5) * cos(t * 2.3 + Double(i) * 0.21)))
                    case .listening, .wakeListening:
                        v = history[i]
                    default:
                        v = 0.04
                    }
                    let h = max(3, v * size.height)
                    let rect = CGRect(x: CGFloat(i) * (w + gap), y: (size.height - h) / 2, width: w, height: h)
                    gc.fill(Path(roundedRect: rect, cornerRadius: w / 2),
                            with: .color(state == .listening ? Theme.accent : .white.opacity(0.7)))
                }
            }
        }
        .frame(height: 56)
        .onChange(of: level) { _, new in
            history.append(CGFloat(new))
            if history.count > 36 { history.removeFirst(history.count - 36) }
        }
        .accessibilityHidden(true)
    }
}

/// Round icon button used in the assistant's control bar.
struct AssistantControlButton: View {
    let systemImage: String
    let label: String
    var tint: Color = .white
    var size: CGFloat = 64
    var filled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.36, weight: .bold))
                    .foregroundStyle(filled ? .white : tint)
                    .frame(width: size, height: size)
                    .background(filled ? AnyShapeStyle(tint) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
                Text(label).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
