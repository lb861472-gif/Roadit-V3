import SwiftUI
import SwiftData
import Charts

enum StatRange: String, CaseIterable, Identifiable {
    case all = "All Time", year = "12 Months", month = "30 Days"
    var id: String { rawValue }
    var cutoff: Date? {
        switch self {
        case .all: return nil
        case .year: return Calendar.current.date(byAdding: .month, value: -12, to: Date())
        case .month: return Calendar.current.date(byAdding: .day, value: -30, to: Date())
        }
    }
}

struct StatsView: View {
    @Query private var allDrives: [Drive]
    @State private var range: StatRange = .all

    private var done: [Drive] { allDrives.filter { $0.endDate != nil } }
    private var drives: [Drive] {
        guard let c = range.cutoff else { return done }
        return done.filter { $0.startDate >= c }
    }
    private var totalMeters: Double { drives.reduce(0) { $0 + $1.distanceMeters } }

    private struct Bucket: Identifiable { let id = UUID(); let date: Date; let miles: Double }
    private var unit: Calendar.Component { range == .month ? .day : .month }
    private var buckets: [Bucket] {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: drives) { cal.dateInterval(of: unit, for: $0.startDate)?.start ?? $0.startDate }
        return grouped.map { Bucket(date: $0.key, miles: $0.value.reduce(0) { $0 + $1.distanceMeters } / 1609.344) }
            .sorted { $0.date < $1.date }
    }
    private func miles(since comp: Calendar.Component) -> Double {
        guard let start = Calendar.current.dateInterval(of: comp, for: Date())?.start else { return 0 }
        return done.filter { $0.startDate >= start }.reduce(0) { $0 + $1.distanceMeters }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Picker("Range", selection: $range) {
                        ForEach(StatRange.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        StatTile(icon: "road.lanes", value: Fmt.miles(totalMeters), label: "Total Distance")
                        StatTile(icon: "steeringwheel", value: "\(drives.count)", label: "Total Drives")
                        StatTile(icon: "clock", value: Fmt.duration(drives.reduce(0) { $0 + $1.duration }), label: "Drive Time")
                        StatTile(icon: "speedometer", value: Fmt.mph(drives.map(\.maxSpeedMps).max() ?? 0), label: "Top Speed")
                        StatTile(icon: "trophy.fill", value: Fmt.miles(drives.map(\.distanceMeters).max() ?? 0), label: "Longest")
                        StatTile(icon: "divide", value: Fmt.miles(drives.isEmpty ? 0 : totalMeters / Double(drives.count)), label: "Avg Drive")
                    }

                    HStack(spacing: 10) {
                        StatTile(icon: "calendar", value: Fmt.miles(miles(since: .weekOfYear)), label: "This Week")
                        StatTile(icon: "calendar.badge.clock", value: Fmt.miles(miles(since: .month)), label: "This Month")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Mileage Trend").font(.headline)
                        if buckets.isEmpty {
                            Text("No drives in this range").font(.caption).foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, minHeight: 140)
                        } else {
                            Chart(buckets) { b in
                                BarMark(x: .value("Date", b.date, unit: unit), y: .value("Miles", b.miles))
                                    .foregroundStyle(Theme.accent.gradient)
                                    .cornerRadius(4)
                            }
                            .frame(height: 180)
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard()
                }
                .padding()
            }
            .screenBackground()
            .navigationTitle("Stats")
        }
    }
}
