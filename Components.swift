import SwiftUI

struct StatTile: View {
    let icon: String
    let value: String
    let label: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title3).foregroundStyle(Theme.accent)
            Text(value).font(.headline.bold()).foregroundStyle(.white)
            Text(label).font(.caption).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
        .glassCard()
    }
}

struct ScreenBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.background(Theme.background.ignoresSafeArea())
    }
}
extension View { func screenBackground() -> some View { modifier(ScreenBackground()) } }
