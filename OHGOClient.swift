import Foundation
import CoreLocation
import Security

/// Ohio DOT OHGO public API (https://publicapi.ohgo.com). Public-domain traffic data:
/// cameras and reported incidents. Ohio only.
///
/// API key lookup order:
///  1. Key entered in Settings → Roadit AI (stored in the iOS Keychain).
///  2. `OHGOAPIKey` in Info.plist, filled at build time from the `OHGO_API_KEY` build setting
///     (the GitHub Actions workflow passes the `OHGO_API_KEY` repository secret).
/// The key is never committed to source.
final class OHGOClient {
    static let shared = OHGOClient()

    enum OHGOError: LocalizedError {
        case noAPIKey, unauthorized, http(Int), network(String)
        var errorDescription: String? {
            switch self {
            case .noAPIKey: return "No OHGO API key is set. Add it in Settings under Roadit AI."
            case .unauthorized: return "The OHGO API key was rejected."
            case .http(let c): return "OHGO returned an error (\(c))."
            case .network(let m): return "Couldn't reach OHGO: \(m)"
            }
        }
    }

    private let base = URL(string: "https://publicapi.ohgo.com/api/v1/")!
    private let session: URLSession
    private var incidentCache: (key: String, at: Date, items: [OHGOIncident])?

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        session = URLSession(configuration: cfg)
    }

    // MARK: Key

    static let keychainAccount = "ohgo-api-key"

    var apiKey: String? {
        if let k = KeychainStore.get(Self.keychainAccount), !k.isEmpty { return k }
        if let k = Bundle.main.object(forInfoDictionaryKey: "OHGOAPIKey") as? String,
           !k.isEmpty, !k.hasPrefix("$(") { return k }
        return nil
    }

    var hasAPIKey: Bool { apiKey != nil }

    func setAPIKey(_ key: String?) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { KeychainStore.delete(Self.keychainAccount) }
        else { KeychainStore.set(trimmed, for: Self.keychainAccount) }
        incidentCache = nil
    }

    // MARK: Endpoints

    /// Every OHGO camera in Ohio.
    func cameras() async throws -> [OHGOCamera] {
        try await get("cameras", query: [URLQueryItem(name: "page-all", value: "true")])
    }

    func cameras(near c: CLLocationCoordinate2D, radiusMiles: Double) async throws -> [OHGOCamera] {
        try await get("cameras", query: [radius(c, radiusMiles)])
    }

    /// Reported incidents (crashes, closures, hazards) within `radiusMiles`. Cached for 60 s.
    func incidents(near c: CLLocationCoordinate2D, radiusMiles: Double) async throws -> [OHGOIncident] {
        let key = String(format: "%.2f,%.2f,%.0f", c.latitude, c.longitude, radiusMiles)
        if let cache = incidentCache, cache.key == key, Date().timeIntervalSince(cache.at) < 60 { return cache.items }
        let items: [OHGOIncident] = try await get("incidents", query: [radius(c, radiusMiles)])
        incidentCache = (key, Date(), items)
        return items
    }

    private func radius(_ c: CLLocationCoordinate2D, _ miles: Double) -> URLQueryItem {
        URLQueryItem(name: "radius", value: String(format: "%.5f,%.5f,%.1f", c.latitude, c.longitude, miles))
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem]) async throws -> [T] {
        guard let key = apiKey else { throw OHGOError.noAPIKey }
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        comps.queryItems = query
        var req = URLRequest(url: comps.url!)
        req.setValue("APIKEY \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) }
        catch { throw OHGOError.network(error.localizedDescription) }
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 { throw OHGOError.unauthorized }
            guard (200..<300).contains(http.statusCode) else { throw OHGOError.http(http.statusCode) }
        }
        let envelope = try Self.decoder.decode(OHGOEnvelope<T>.self, from: data)
        return envelope.results.compactMap(\.value)
    }

    /// OHGO documents PascalCase fields (`CameraViews`); accept that or camelCase.
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .custom { keys in
            let raw = keys.last!.stringValue
            return AnyKey(raw.prefix(1).lowercased() + raw.dropFirst())
        }
        return d
    }()
}

// MARK: - Models

struct OHGOCamera: Decodable {
    struct View: Decodable {
        let direction: String?
        let smallUrl: String?
        let largeUrl: String?
        let mainRoute: String?
    }
    let id: String
    let latitude: Double
    let longitude: Double
    let location: String?
    let description: String?
    let cameraViews: [View]?

    var asTrafficCamera: TrafficCamera {
        let view = cameraViews?.first
        let name = location ?? description ?? "OHGO camera"
        let route = view?.mainRoute ?? name
        let url = (view?.largeUrl ?? view?.smallUrl).flatMap(URL.init(string:))
        return TrafficCamera(id: "ohgo-\(id)", name: name, street: RoadNames.spoken(route),
                             latitude: latitude, longitude: longitude, snapshotURL: url,
                             source: "OHGO (Ohio DOT)", updatedAt: nil)
    }
}

struct OHGOIncident: Decodable, Identifiable, Hashable {
    let id: String
    let latitude: Double
    let longitude: Double
    let location: String?
    let description: String?
    let category: String?
    let direction: String?
    let routeName: String?
    let roadStatus: String?

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

private struct OHGOEnvelope<T: Decodable>: Decodable {
    let results: [Lossy<T>]
}

/// Skips individual records that fail to decode instead of failing the whole response.
private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
}

/// Camera source for CameraRepository backed by OHGO.
struct OHGOCameraSource: CameraSource {
    let name = "OHGO"
    func fetchCameras() async throws -> [TrafficCamera] {
        try await OHGOClient.shared.cameras().map(\.asTrafficCamera)
    }
}

/// Turns sign-style route names into something that sounds right when spoken.
enum RoadNames {
    static func spoken(_ route: String) -> String {
        let r = route.trimmingCharacters(in: .whitespaces)
        let rules: [(String, String)] = [
            (#"^(?:I|IR)[\s-]*(\d+)"#, "Interstate $1"),
            (#"^US[\s-]*(\d+)"#, "U.S. $1"),
            (#"^(?:SR|OH)[\s-]*(\d+)"#, "State Route $1"),
        ]
        for (pattern, template) in rules {
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(r.startIndex..., in: r)
                if re.firstMatch(in: r, range: range) != nil {
                    return re.stringByReplacingMatches(in: r, range: range, withTemplate: template)
                }
            }
        }
        return r
    }
}

/// Minimal Keychain wrapper for small secrets.
enum KeychainStore {
    private static let service = "com.roadit.app"

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ value: String, for account: String) {
        delete(account)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
                                kSecValueData as String: Data(value.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}
