import AppKit
import SwiftUI

/// Design tokens. Dark only, graphite palette with a muted red accent used sparingly.
enum Theme {
    static let background = Color(hex: 0x1C1C1E)
    static let panel = Color(hex: 0x252527)
    static let panelRaised = Color(hex: 0x2E2E31)
    static let hover = Color(hex: 0x2A2A2D)
    static let divider = Color(hex: 0x333336)
    static let accent = Color(hex: 0xC2453D)
    static let accentPressed = Color(hex: 0xA93B34)

    static let textPrimary = Color(white: 0.93)
    static let textSecondary = Color(white: 0.64)
    static let textTertiary = Color(white: 0.46)

    static let success = Color(hex: 0x6DB37E)
    static let warning = Color(hex: 0xD6A548)
    static let danger = Color(hex: 0xD7685F)

    static let cornerRadius: CGFloat = 8
    static let smallRadius: CGFloat = 6
    static let spacing: CGFloat = 12
    static let padding: CGFloat = 20
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

/// Main accent button (Boom etc.).
struct AccentButtonStyle: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 15 : 13, weight: .semibold))
            .foregroundStyle(Color.white.opacity(isEnabled ? 1 : 0.5))
            .padding(.horizontal, large ? 22 : 14)
            .padding(.vertical, large ? 10 : 6)
            .frame(minHeight: large ? 40 : 28)
            .background(
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .fill(isEnabled ? (configuration.isPressed ? Theme.accentPressed : Theme.accent) : Theme.accent.opacity(0.35))
            )
            .contentShape(Rectangle())
    }
}

/// Neutral button on dark panels.
struct SecondaryButtonStyle: ButtonStyle {
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .medium))
            .foregroundStyle(isEnabled ? Theme.textPrimary : Theme.textTertiary)
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, compact ? 4 : 6)
            .frame(minHeight: compact ? 24 : 28)
            .background(
                RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                    .fill(configuration.isPressed ? Theme.divider : Theme.panelRaised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                    .strokeBorder(Theme.divider, lineWidth: 1)
            )
            .contentShape(Rectangle())
    }
}

/// Borderless icon/text button.
struct PlainIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? (configuration.isPressed ? Theme.textPrimary : Theme.textSecondary) : Theme.textTertiary)
            .contentShape(Rectangle())
    }
}

extension View {
    /// Rounded panel background used for cards and side panels.
    func panelBackground(_ color: Color = Theme.panel, radius: CGFloat = Theme.cornerRadius) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(color))
    }
}

/// Guards destructive actions against stray keystrokes: a key press (Space/Return) that lands in
/// the window while it comes to the front must never start processing files.
enum InputGuard {
    @MainActor
    static var isKeyboardEvent: Bool {
        guard let event = NSApp.currentEvent else { return false }
        return event.type == .keyDown || event.type == .keyUp
    }
}

extension View {
    /// For buttons that change files: no keyboard focus, so Space/Return cannot press them.
    func mouseOnlyAction() -> some View {
        focusable(false).focusEffectDisabled()
    }
}
