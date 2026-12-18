import SwiftUI
import SwiftData
import MapKit

struct HistoryView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Drive.startDate, order: .reverse) private var drives: [Drive]
    private var completed: [Drive] { drives.filter { $0.endDate != nil } }

    var body: some View {
        NavigationStack {
            List {
                ForEach(completed) { d in
                    NavigationLink { DriveDetailView(drive: d) } label: { row(d) }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .onDelete { idx in idx.map { completed[$0] }.forEach(ctx.delete) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .screenBackground()
            .overlay {
                if completed.isEmpty {
                    ContentUnavailableView("No drives yet", systemImage: "car.fill",
                                           description: Text("Drives are saved automatically when your car connects."))
                }
            }
            .navigationTitle("History")
        }
    }

    private func row(_ d: Drive) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                .font(.title2).foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44)
                .background(Theme.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(Fmt.miles(d.distanceMeters)).font(.headline)
                Text("\(Fmt.duration(d.duration)) • avg \(Fmt.mph(d.avgSpeedMps))")
                    .font(.caption).foregroundStyle(Theme.secondary)
                Text(d.startDate.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2).foregroundStyle(Theme.secondary)
            }
            Spacer()
            if let v = d.vehicle { Text(v.name).font(.caption).foregroundStyle(Theme.secondary) }
        }
        .foregroundStyle(.white)
        .glassCard(padding: 12)
    }
}

struct DriveDetailView: View {
    @Bindable var drive: Drive
    @Query(sort: \Vehicle.createdAt) private var vehicles: [Vehicle]

    private var coords: [CLLocationCoordinate2D] { drive.route.map(\.coordinate) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Map(initialPosition: .rect(Self.rect(coords))) {
                    if coords.count > 1 {
                        MapPolyline(coordinates: coords).stroke(Theme.accent, lineWidth: 5)
                        Annotation("Start", coordinate: coords[0]) { Circle().fill(.green).frame(width: 14, height: 14) }
                        Annotation("End", coordinate: coords[coords.count - 1]) { Circle().fill(.red).frame(width: 14, height: 14) }
                    }
                }
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    StatTile(icon: "road.lanes", value: Fmt.miles(drive.distanceMeters), label: "Distance")
                    StatTile(icon: "clock", value: Fmt.duration(drive.duration), label: "Duration")
                    StatTile(icon: "speedometer", value: Fmt.mph(drive.maxSpeedMps), label: "Top Speed")
                    StatTile(icon: "gauge.with.dots.needle.50percent", value: Fmt.mph(drive.avgSpeedMps), label: "Avg Speed")
                }

                VStack(alignment: .leading, spacing: 8) {
                    row("Started", drive.startDate.formatted(date: .abbreviated, time: .shortened))
                    row("Ended", drive.endDate?.formatted(date: .abbreviated, time: .shortened) ?? "In progress")
                    HStack {
                        Text("Vehicle").foregroundStyle(Theme.secondary)
                        Spacer()
                        Picker("Vehicle", selection: $drive.vehicle) {
                            Text("None").tag(Vehicle?.none)
                            ForEach(vehicles) { Text($0.name).tag(Optional($0)) }
                        }
                        .tint(Theme.accent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard()
            }
            .padding()
        }
        .screenBackground()
        .navigationTitle("Drive")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(Theme.secondary); Spacer(); Text(v) }
    }

    static func rect(_ c: [CLLocationCoordinate2D]) -> MKMapRect {
        guard c.count > 1 else {
            return MKMapRect(origin: MKMapPoint(CLLocationCoordinate2D(latitude: 41.4993, longitude: -81.6944)),
                             size: MKMapSize(width: 20000, height: 20000))
        }
        let r = MKPolyline(coordinates: c, count: c.count).boundingMapRect
        return r.insetBy(dx: -r.width * 0.25 - 500, dy: -r.height * 0.25 - 500)
    }
}
