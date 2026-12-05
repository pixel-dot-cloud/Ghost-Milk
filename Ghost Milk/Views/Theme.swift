import SwiftUI

/// Ghost Milk palette: midnight ink, one cold cyan accent, no gradients.
enum Theme {
    static let ink = Color(red: 0.030, green: 0.047, blue: 0.082)      // background
    static let card = Color(red: 0.067, green: 0.094, blue: 0.149)     // surfaces
    static let cardStroke = Color.white.opacity(0.08)
    static let accent = Color(red: 0.490, green: 0.847, blue: 1.000)   // cold cyan
    static let accentDim = Color(red: 0.310, green: 0.560, blue: 0.700)
    static let textPrimary = Color.white.opacity(0.92)
    static let textSecondary = Color.white.opacity(0.55)
    static let danger = Color(red: 1.000, green: 0.416, blue: 0.420)

    static func cardBackground() -> some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(card)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(cardStroke, lineWidth: 1)
            )
    }
}

extension View {
    func ghostCard() -> some View {
        padding(16)
            .background(Theme.cardBackground())
    }
}
