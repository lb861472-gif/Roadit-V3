import Foundation
import CoreLocation

struct TrafficCamera: Identifiable, Hashable, Codable {
    let id: String
    let name: String        // "I-90 @ E 55th St"
    let street: String      // spoken: "I-90"
    let latitude: Double
    let longitude: Double
    let snapshotURL: URL?
    let source: String
    var updatedAt: Date?
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

/// Add a new public camera feed by conforming to this and appending it to CameraRepository.extraSources.
protocol CameraSource {
    var name: String { get }
    func fetchCameras() async throws -> [TrafficCamera]
}

/// SAMPLE DATA ONLY (approximate coordinates). Replace with real DOT feeds in Phase 3.
struct SampleCameraSource: CameraSource {
    let name = "Sample"
    func fetchCameras() async throws -> [TrafficCamera] {
        [
            TrafficCamera(id: "s1", name: "I-90 @ E 55th St", street: "Interstate 90", latitude: 41.5309, longitude: -81.6360, snapshotURL: nil, source: name, updatedAt: nil),
            TrafficCamera(id: "s2", name: "I-77 @ Broadway Ave", street: "Interstate 77", latitude: 41.4695, longitude: -81.6470, snapshotURL: nil, source: name, updatedAt: nil),
            TrafficCamera(id: "s3", name: "I-480 @ Ridge Rd", street: "Interstate 480", latitude: 41.4390, longitude: -81.7330, snapshotURL: nil, source: name, updatedAt: nil),
            TrafficCamera(id: "s4", name: "SR-2 @ W 117th St", street: "State Route 2", latitude: 41.4920, longitude: -81.7770, snapshotURL: nil, source: name, updatedAt: nil),
        ]
    }
}

final class CameraRepository: ObservableObject {
    @Published private(set) var cameras: [TrafficCamera] = []
    /// Extra feeds (other states' DOTs) can be appended here.
    var extraSources: [CameraSource] = []
    /// Real Ohio DOT cameras when an OHGO key is configured; the sample set otherwise, so the app
    /// never mixes made-up camera positions with real ones.
    var sources: [CameraSource] {
        (OHGOClient.shared.hasAPIKey ? [OHGOCameraSource()] : [SampleCameraSource()]) + extraSources
    }

    @MainActor
    func load() async {
        var all: [TrafficCamera] = []
        for s in sources {
            if let c = try? await s.fetchCameras() { all += c }
        }
        cameras = all
    }
}
