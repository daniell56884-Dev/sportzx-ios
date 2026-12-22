import SwiftUI

/// Central brand palette so screens stay visually consistent.
enum Theme {
    static let brand = Color(red: 0.18, green: 0.878, blue: 0.416)   // SportzX green
    static let bgTop = Color(red: 0.043, green: 0.063, blue: 0.125)  // deep navy
    static let bgBottom = Color(red: 0.063, green: 0.235, blue: 0.133)
    static let card = Color.white.opacity(0.06)

    static var background: LinearGradient {
        LinearGradient(colors: [bgTop, bgBottom], startPoint: .top, endPoint: .bottom)
    }
}

/// Applies the brand gradient behind a screen's content.
struct BrandBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.background(Theme.background.ignoresSafeArea())
    }
}

extension View {
    func brandBackground() -> some View { modifier(BrandBackground()) }
}
