import SwiftUI
import UIKit

// MARK: - Color helpers

extension Color {
    /// "#RRGGBB" / "RRGGBB" initializer.
    init(hex: String) {
        var hexString = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if hexString.hasPrefix("#") { hexString.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: hexString).scanHexInt64(&value)
        let r, g, b: Double
        if hexString.count == 8 {
            r = Double((value >> 24) & 0xFF) / 255
            g = Double((value >> 16) & 0xFF) / 255
            b = Double((value >> 8) & 0xFF) / 255
        } else if hexString.count == 6 {
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
        } else {
            r = 0.5; g = 0.5; b = 0.55
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }

    /// Dynamic color with explicit light/dark variants.
    static func adaptive(light: String, dark: String) -> Color {
        Color(uiColor: UIColor { traits in
            let hexString = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(Color(hex: hexString))
        })
    }
}

// MARK: - Theme

/// Premium dark-first design system. Light variants are provided for every
/// surface so the app adapts to the user's appearance choice.
enum Theme {
    static let cornerRadius: CGFloat = 20

    // Surfaces
    static let background = Color.adaptive(light: "F4F4F6", dark: "0A0A0C")
    static let surface = Color.adaptive(light: "FFFFFF", dark: "141417")
    static let surfaceAlt = Color.adaptive(light: "EFEFF2", dark: "1B1B21")
    static let border = Color.adaptive(light: "E3E3E8", dark: "26262D")

    // Brand
    static let accent = Color.adaptive(light: "0E9F6E", dark: "34D399")
    static let accentSoft = Color.adaptive(light: "D9F5E8", dark: "10352A")
    static let danger = Color.adaptive(light: "E11D48", dark: "F43F5E")
    static let dangerSoft = Color.adaptive(light: "FCE1E7", dark: "3A1723")
    static let amber = Color.adaptive(light: "D97706", dark: "F59E0B")
    static let amberSoft = Color.adaptive(light: "FDEBD2", dark: "33270F")
    static let gray = Color.adaptive(light: "8B8B93", dark: "6B6B75")

    // Text
    static let textPrimary = Color.adaptive(light: "0B0B0F", dark: "F2F2F7")
    static let textSecondary = Color.adaptive(light: "5B6068", dark: "9CA3AF")
    static let textTertiary = Color.adaptive(light: "8A8F98", dark: "6E727B")

    // Gradients
    static let cardGradient = LinearGradient(
        colors: [
            Color.adaptive(light: "FFFFFF", dark: "1A1A20"),
            Color.adaptive(light: "EDEDF0", dark: "141417"),
        ],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    static let callGradient = LinearGradient(
        colors: [
            Color(hex: "12291F"),
            Color(hex: "0A0A0C"),
            Color(hex: "1A1229"),
        ],
        startPoint: .top, endPoint: .bottom
    )

    static let accentGradient = LinearGradient(
        colors: [Color.adaptive(light: "10B981", dark: "34D399"), Color.adaptive(light: "0E9F6E", dark: "0E9F6E")],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    // Typography — SF Pro rounded for headings.
    static func heading(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static func body(_ size: CGFloat = 15, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func mono(_ size: CGFloat = 13) -> Font {
        .system(size: size, weight: .regular, design: .monospaced)
    }

    static func title() -> Font { heading(24) }
    static func headline() -> Font { heading(17, weight: .semibold) }
    static func caption() -> Font { .system(size: 12, weight: .medium) }
}

// MARK: - Card style

struct CardBackground: ViewModifier {
    var gradient: LinearGradient = Theme.cardGradient

    func body(content: Content) -> some View {
        content
            .background(gradient)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .strokeBorder(Theme.border.opacity(0.6), lineWidth: 1)
            )
    }
}

extension View {
    func cardStyle(gradient: LinearGradient = Theme.cardGradient) -> some View {
        modifier(CardBackground(gradient: gradient))
    }
}
