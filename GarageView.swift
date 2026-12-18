import SwiftUI
import SwiftData
import PhotosUI

struct GarageView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Vehicle.createdAt) private var vehicles: [Vehicle]
    @State private var onlyFavorites = false
    @State private var showAdd = false
    @State private var showMaintenance = false
    @State private var odometerVehicle: Vehicle?
    @State private var odometerText = ""

    private var shown: [Vehicle] { onlyFavorites ? vehicles.filter(\.isFavorite) : vehicles }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Picker("Filter", selection: $onlyFavorites) {
                        Text("All Cars").tag(false)
                        Text("Favorites").tag(true)
                    }
                    .pickerStyle(.segmented)

                    ForEach(shown) { v in card(v) }

                    Button { showAdd = true } label: {
                        Label("Add Vehicle", systemImage: "plus.circle.fill")
                            .font(.headline).foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity)
                            .glassCard()
                    }
                }
                .padding()
            }
            .screenBackground()
            .navigationTitle("Garage")
            .toolbar {
                Button { showMaintenance = true } label: { Image(systemName: "wrench.and.screwdriver") }
                    .accessibilityLabel("Maintenance reminders")
                Button { showAdd = true } label: { Image(systemName: "plus") }
            }
            .sheet(isPresented: $showAdd) { AddVehicleView() }
            .sheet(isPresented: $showMaintenance) { MaintenanceListView() }
            .alert("Odometer reading", isPresented: Binding(get: { odometerVehicle != nil },
                                                            set: { if !$0 { odometerVehicle = nil } })) {
                TextField("Miles", text: $odometerText).keyboardType(.numberPad)
                Button("Save") {
                    if let v = odometerVehicle, let miles = RoaditCommandParser.number(odometerText), miles > 0 {
                        v.odometerMiles = miles
                        v.odometerSetAt = Date()
                        try? ctx.save()
                    }
                    odometerVehicle = nil
                }
                Button("Cancel", role: .cancel) { odometerVehicle = nil }
            } message: {
                Text("Roadit adds every tracked drive to this reading.")
            }
        }
    }

    private func card(_ v: Vehicle) -> some View {
        HStack(spacing: 14) {
            Group {
                if let data = v.photoData, let img = UIImage(data: data) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: "car.side.fill").font(.system(size: 40)).foregroundStyle(Color(hex: v.colorHex))
                }
            }
            .frame(width: 100, height: 64)
            .background(Color.black.opacity(0.25))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 3) {
                Text(v.name).font(.headline)
                Text(v.subtitle).font(.caption).foregroundStyle(Theme.secondary)
                Label(Fmt.miles(v.totalMeters), systemImage: "speedometer")
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if let odo = v.estimatedOdometerMiles {
                    Label("\(Int(odo.rounded()).formatted()) mi odometer", systemImage: "gauge.with.dots.needle.67percent")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            Spacer()
            Button { v.isFavorite.toggle() } label: {
                Image(systemName: v.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(Theme.accent)
            }
        }
        .foregroundStyle(.white)
        .glassCard()
        .contextMenu {
            Button("Set odometer…") {
                odometerText = v.odometerMiles.map { String(Int($0)) } ?? ""
                odometerVehicle = v
            }
            Button("Delete", role: .destructive) { ctx.delete(v) }
        }
    }
}

struct AddVehicleView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var make = ""
    @State private var model = ""
    @State private var year = Calendar.current.component(.year, from: .now)
    @State private var color = Color.blue
    @State private var pickerItem: PhotosPickerItem?
    @State private var photo: Data?
    @State private var odometer = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Vehicle") {
                    TextField("Nickname (optional)", text: $name)
                    TextField("Make", text: $make)
                    TextField("Model", text: $model)
                    Stepper("Year \(year)", value: $year, in: 1950...2035)
                    ColorPicker("Color", selection: $color)
                    TextField("Odometer miles (optional)", text: $odometer).keyboardType(.numberPad)
                }
                Section("Photo (optional)") {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label(photo == nil ? "Choose photo" : "Change photo", systemImage: "photo")
                    }
                    if let photo, let img = UIImage(data: photo) {
                        Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 120)
                    }
                }
            }
            .navigationTitle("Add Vehicle")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(make.isEmpty && model.isEmpty && name.isEmpty)
                }
            }
            .onChange(of: pickerItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let ui = UIImage(data: data) {
                        photo = ui.jpegData(compressionQuality: 0.7)
                    }
                }
            }
        }
    }

    private func save() {
        let display = name.isEmpty ? "\(make) \(model)".trimmingCharacters(in: .whitespaces) : name
        let vehicle = Vehicle(name: display, make: make, model: model, year: year, colorHex: color.hexString, photoData: photo)
        if let miles = RoaditCommandParser.number(odometer), miles > 0 {
            vehicle.odometerMiles = miles
            vehicle.odometerSetAt = Date()
        }
        ctx.insert(vehicle)
        try? ctx.save()
        dismiss()
    }
}
