import SwiftUI
import MapKit
import UIKit

enum Theme {
    static let background = Color(red: 0.035, green: 0.043, blue: 0.07)
    static let card = Color(red: 0.08, green: 0.095, blue: 0.14)
    static let accent = Color(red: 0.10, green: 0.50, blue: 1.0)
    static let secondary = Color.white.opacity(0.6)
}

enum MapStyleOption: String, CaseIterable, Identifiable {
    case standard = "Standard", hybrid = "Satellite"
    var id: String { rawValue }
    var style: MapStyle {
        switch self {
        case .standard: return .standard(elevation: .flat)
        case .hybrid: return .hybrid(elevation: .flat)
        }
    }
}

struct GlassCard: ViewModifier {
    var padding: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card.opacity(0.65))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.14), .white.opacity(0.03)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            )
    }
}

extension View {
    func glassCard(padding: CGFloat = 14) -> some View { modifier(GlassCard(padding: padding)) }
}

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

enum Fmt {
    static func miles(_ meters: Double) -> String { String(format: "%.1f mi", meters / 1609.344) }
    static func mph(_ mps: Double) -> String { "\(Int((mps * 2.23694).rounded())) mph" }
    static func duration(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m) min"
    }
}
