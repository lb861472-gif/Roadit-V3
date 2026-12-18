import SwiftUI
import MapKit

struct CameraMapView: View {
    @EnvironmentObject private var repo: CameraRepository
    @AppStorage("mapStyle") private var mapStyleRaw = MapStyleOption.standard.rawValue
    @State private var selected: TrafficCamera?
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)

    var body: some View {
        Map(position: $position) {
            UserAnnotation()
            ForEach(repo.cameras) { cam in
                Annotation(cam.name, coordinate: cam.coordinate) {
                    Button { selected = cam } label: {
                        Image(systemName: "video.fill").font(.caption).foregroundStyle(.white)
                            .padding(8).background(Theme.accent, in: Circle())
                    }
                }
            }
        }
        .mapStyle((MapStyleOption(rawValue: mapStyleRaw) ?? .standard).style)
        .sheet(item: $selected) { cam in
            CameraDetailSheet(camera: cam).presentationDetents([.medium])
        }
    }
}

struct CameraDetailSheet: View {
    let camera: TrafficCamera
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(camera.name).font(.title3.bold())
            if let url = camera.snapshotURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let img): img.resizable().scaledToFit()
                    case .failure: Label("Snapshot unavailable", systemImage: "exclamationmark.triangle")
                    default: ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            } else {
                Label("No snapshot for this camera", systemImage: "video.slash")
                    .foregroundStyle(Theme.secondary)
            }
            Text("Source: \(camera.source)").font(.caption).foregroundStyle(Theme.secondary)
            if let t = camera.updatedAt {
                Text("Updated \(t.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.secondary)
            }
            Spacer()
        }
        .padding()
    }
}
