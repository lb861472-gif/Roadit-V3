import SwiftUI
import SwiftData
import MapKit

struct HomeView: View {
    @EnvironmentObject private var tracker: DriveTracker
    @EnvironmentObject private var car: CarConnectionMonitor
    @EnvironmentObject private var drivingMode: RoaditDrivingMode
    @EnvironmentObject private var voice: RoaditVoiceService
    @Query(sort: \Drive.startDate, order: .reverse) private var drives: [Drive]
    @AppStorage("mapStyle") private var mapStyleRaw = MapStyleOption.standard.rawValue
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showSettings = false

    private var completed: [Drive] { drives.filter { $0.endDate != nil } }
    private var totalMeters: Double { completed.reduce(0) { $0 + $1.distanceMeters } }
    private var longest: Double { completed.map(\.distanceMeters).max() ?? 0 }
    private var style: MapStyle { (MapStyleOption(rawValue: mapStyleRaw) ?? .standard).style }
    private var driving: Bool { tracker.state == .driving }

    var body: some View {
        NavigationStack {
            ZStack {
                Map(position: $position) {
                    UserAnnotation()
                    if tracker.liveCoordinates.count > 1 {
                        MapPolyline(coordinates: tracker.liveCoordinates).stroke(Theme.accent, lineWidth: 5)
                    }
                }
                .mapStyle(style)
                .ignoresSafeArea()

                VStack(spacing: 12) {
                    header
                    trackingPill
                    Spacer()
                    if driving { currentCard }
                    HStack(spacing: 10) {
                        StatTile(icon: "road.lanes", value: Fmt.miles(totalMeters), label: "Total")
                        StatTile(icon: "mappin.and.ellipse", value: "\(completed.count)", label: "Drives")
                        StatTile(icon: "trophy.fill", value: Fmt.miles(longest), label: "Longest")
                    }
                    if let last = completed.first { recentCard(last) }
                }
                .padding(.horizontal, 16)
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
    }

    private var header: some View {
        HStack {
            Text("Roadit")
                .font(.system(size: 34, weight: .heavy, design: .rounded))
                .italic()
                .foregroundStyle(.white)
                .shadow(radius: 6)
            Spacer()
            if voice.isMicLive { MicStatusChip(live: true, muted: false, compact: true) }
            Button { drivingMode.openAssistant(listen: false) } label: {
                Image(systemName: "waveform").foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Open Roadit AI")
            Button { showSettings = true } label: {
                Image(systemName: "person.fill").foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
    }

    private var pillSubtitle: String {
        if driving, let s = tracker.currentDrive?.startDate {
            return "Since \(s.formatted(date: .omitted, time: .shortened))"
        }
        if car.isCarConnected, let n = car.savedCarName { return "Connected to \(n)" }
        if let n = car.savedCarName { return "Waiting for \(n)" }
        return "Auto-detecting by speed"
    }

    private var trackingPill: some View {
        HStack(spacing: 10) {
            Circle().fill(driving ? Color.green : Color.orange).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(driving ? "Tracking drive…" : "Ready to drive").font(.subheadline.weight(.semibold))
                Text(pillSubtitle).font(.caption).foregroundStyle(Theme.secondary)
            }
            Spacer()
            Button {
                if driving { tracker.endManually() } else { tracker.startManually() }
            } label: {
                Image(systemName: driving ? "stop.fill" : "play.fill")
                    .frame(width: 40, height: 40)
                    .background(Theme.accent.opacity(0.25), in: Circle())
            }
        }
        .foregroundStyle(.white)
        .glassCard(padding: 12)
        .frame(maxWidth: 320, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var currentCard: some View {
        HStack {
            Image(systemName: "car.side.fill").font(.system(size: 44)).foregroundStyle(Theme.accent)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("Current Drive").font(.subheadline).foregroundStyle(Theme.secondary)
                Text(Fmt.miles(tracker.liveDistanceMeters))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    let d = Date().timeIntervalSince(tracker.currentDrive?.startDate ?? Date())
                    Text("\(Fmt.duration(d)) • \(Fmt.mph(tracker.liveSpeedMps))")
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
        }
        .foregroundStyle(.white)
        .glassCard()
    }

    private func recentCard(_ d: Drive) -> some View {
        NavigationLink { DriveDetailView(drive: d) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recent Drive").font(.headline)
                    Text("\(Fmt.miles(d.distanceMeters)) • \(Fmt.duration(d.duration)) • \(Fmt.mph(d.avgSpeedMps))")
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    Text(d.startDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
            }
            .foregroundStyle(.white)
            .glassCard()
        }
        .padding(.bottom, 6)
    }
}
