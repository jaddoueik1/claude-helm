import SwiftUI

/// Helm's visual design system — a modern dark "dev-tool" look with a violet
/// accent. Centralizes colors, radii, spacing, and reusable component styles so
/// every screen stays cohesive.
enum Theme {
    // Accent
    static let accent = Color(red: 0.47, green: 0.40, blue: 0.96)      // #7866F5
    static let accentSoft = accent.opacity(0.16)
    static let accentBorder = accent.opacity(0.45)

    // Surfaces (deepest → most raised)
    static let bg = Color(red: 0.067, green: 0.067, blue: 0.086)        // #111116
    static let sidebar = Color(red: 0.090, green: 0.090, blue: 0.110)   // #17171C
    static let surface = Color(red: 0.118, green: 0.118, blue: 0.141)   // #1E1E24
    static let surfaceHover = Color(red: 0.157, green: 0.157, blue: 0.184) // #28282F
    static let stroke = Color.white.opacity(0.08)
    static let strokeStrong = Color.white.opacity(0.14)

    // Text
    static let textPrimary = Color.white.opacity(0.92)
    static let textSecondary = Color.white.opacity(0.55)
    static let textTertiary = Color.white.opacity(0.35)

    // Status
    static let running = Color(red: 0.30, green: 0.80, blue: 0.46)      // green
    static let warn = Color(red: 0.95, green: 0.66, blue: 0.20)         // amber
    static let danger = Color(red: 0.95, green: 0.40, blue: 0.38)       // red

    // Geometry
    static let radius: CGFloat = 12
    static let radiusSmall: CGFloat = 8
}

// MARK: - Reusable component styles

/// A raised surface card with rounded corners, hairline border, and soft shadow.
struct CardBackground: ViewModifier {
    var hover = false
    var accent = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .fill(hover ? Theme.surfaceHover : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .stroke(accent ? Theme.accentBorder : Theme.stroke, lineWidth: accent ? 1.5 : 1))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }
}

extension View {
    func card(hover: Bool = false, accent: Bool = false) -> some View {
        modifier(CardBackground(hover: hover, accent: accent))
    }

    /// A small rounded pill (badges/chips).
    func pill(_ color: Color = Theme.accent, filled: Bool = false) -> some View {
        self
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(filled ? color : color.opacity(0.16)))
            .foregroundStyle(filled ? Color.white : color)
    }
}

/// Filled violet primary button.
struct HelmPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                .fill(Theme.accent.opacity(configuration.isPressed ? 0.7 : 1)))
            .foregroundStyle(.white)
            .opacity(isEnabledOpacity(configuration))
    }
    private func isEnabledOpacity(_ c: Configuration) -> Double { 1 }
}

/// Soft (tinted, borderless) secondary button.
struct HelmSoftButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                .fill(tint.opacity(configuration.isPressed ? 0.28 : 0.16)))
            .foregroundStyle(tint)
    }
}

extension ButtonStyle where Self == HelmPrimaryButtonStyle {
    static var helmPrimary: HelmPrimaryButtonStyle { HelmPrimaryButtonStyle() }
}
extension ButtonStyle where Self == HelmSoftButtonStyle {
    static var helmSoft: HelmSoftButtonStyle { HelmSoftButtonStyle() }
    static func helmSoft(_ tint: Color) -> HelmSoftButtonStyle { HelmSoftButtonStyle(tint: tint) }
}

/// A small status dot.
struct StatusDot: View {
    var color: Color
    var glow: Bool = false
    var size: CGFloat = 8
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .shadow(color: glow ? color.opacity(0.7) : .clear, radius: glow ? 4 : 0)
    }
}
