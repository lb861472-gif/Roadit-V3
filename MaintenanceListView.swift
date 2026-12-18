import SwiftUI
import SwiftData

/// Maintenance reminders (created by voice or here).
struct MaintenanceListView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<MaintenanceReminder> { !$0.isDone }, sort: \MaintenanceReminder.createdAt)
    private var open: [MaintenanceReminder]
    @Query(sort: \Vehicle.createdAt) private var vehicles: [Vehicle]
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            List {
                if open.isEmpty {
                    Text("No reminders. Add one here, or say \u{201C}Remind me to change the oil in 3,000 miles.\u{201D}")
                        .foregroundStyle(Theme.secondary)
                }
                ForEach(open) { r in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(r.title).font(.headline)
                        Text(detail(r)).font(.caption).foregroundStyle(Theme.secondary)
                    }
                    .swipeActions {
                        Button("Done") { complete(r) }.tint(.green)
                        Button("Delete", role: .destructive) { delete(r) }
                    }
                }
            }
            .navigationTitle("Maintenance")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button { showAdd = true } label: { Image(systemName: "plus") } }
            }
            .sheet(isPresented: $showAdd) { AddReminderView(vehicles: vehicles) }
        }
    }

    private func detail(_ r: MaintenanceReminder) -> String {
        var parts: [String] = []
        if let id = r.vehicleID, let v = vehicles.first(where: { $0.id == id }) { parts.append(v.name) }
        if let d = r.dueDate { parts.append("Due \(d.formatted(date: .abbreviated, time: .omitted))") }
        if let target = r.dueTrackedMiles {
            let current = r.vehicleID.flatMap { id in vehicles.first { $0.id == id } }?.trackedMiles
                ?? vehicles.reduce(0) { $0 + $1.trackedMiles }
            let left = target - current
            parts.append(left > 0 ? "Due in \(Int(left.rounded()).formatted()) mi" : "Due now")
        }
        return parts.isEmpty ? "No due date" : parts.joined(separator: " · ")
    }

    private func complete(_ r: MaintenanceReminder) {
        r.isDone = true
        RoaditReminderNotifier.cancel(r)
        try? ctx.save()
    }

    private func delete(_ r: MaintenanceReminder) {
        RoaditReminderNotifier.cancel(r)
        ctx.delete(r)
        try? ctx.save()
    }
}

private struct AddReminderView: View {
    let vehicles: [Vehicle]
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var vehicleID = ""
    @State private var hasDate = false
    @State private var date = Calendar.current.date(byAdding: .month, value: 3, to: .now) ?? .now
    @State private var miles = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("What needs doing? (e.g. Oil change)", text: $title)
                Picker("Vehicle", selection: $vehicleID) {
                    Text("Any").tag("")
                    ForEach(vehicles) { Text($0.name).tag($0.id.uuidString) }
                }
                Toggle("Due date", isOn: $hasDate)
                if hasDate { DatePicker("Date", selection: $date, displayedComponents: .date) }
                TextField("Due in miles (optional)", text: $miles).keyboardType(.numberPad)
            }
            .navigationTitle("New Reminder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save() {
        let vehicle = vehicles.first { $0.id.uuidString == vehicleID }
        let tracked = vehicle?.trackedMiles ?? vehicles.reduce(0) { $0 + $1.trackedMiles }
        let inMiles = RoaditCommandParser.number(miles)
        let r = MaintenanceReminder(title: title.trimmingCharacters(in: .whitespaces), vehicleID: vehicle?.id,
                                    dueDate: hasDate ? date : nil, dueTrackedMiles: inMiles.map { tracked + $0 })
        ctx.insert(r)
        try? ctx.save()
        if hasDate { RoaditReminderNotifier.schedule(r, at: date) }
        dismiss()
    }
}
