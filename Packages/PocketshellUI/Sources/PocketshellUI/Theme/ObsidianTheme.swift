import SwiftUI

public extension Color {
    /// Creates an sRGB `Color` from a 24-bit RGB hex integer (e.g. `0x0B0E14`).
    init(hex: UInt32, opacity: Double = 1.0) {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }
}

/// Core obsidian/mint design tokens for Pocketshell's hybrid SSHHIP + Termius UI.
public enum ObsidianTheme {
    // MARK: - Color Tokens

    /// Deep obsidian canvas background (`#0B0E14`).
    public static let background = Color(hex: 0x0B0E14)

    /// Elevated card and bar surface (`#141922`).
    public static let surface = Color(hex: 0x141922)

    /// Secondary elevated surface for keycaps, badges, and pills (`#1B2230`).
    public static let elevatedSurface = Color(hex: 0x1B2230)

    /// Subtle `1px` structural hairline border (`#232B38`).
    public static let border = Color(hex: 0x232B38)

    /// Crisp mint-green primary accent (`#6EF2A6`).
    public static let mintAccent = Color(hex: 0x6EF2A6)

    /// Coral-red accent for active voice, destructive actions, and cancel (`#F87171`).
    public static let coralAccent = Color(hex: 0xF87171)

    /// Warm amber accent for connecting / reconnecting states (`#FBBF24`).
    public static let amberAccent = Color(hex: 0xFBBF24)

    /// Primary legible foreground ink (`#E6EDF3`).
    public static let textPrimary = Color(hex: 0xE6EDF3)

    /// Secondary metadata ink (`#8B949E`).
    public static let textSecondary = Color(hex: 0x8B949E)

    /// Muted caption ink (`#6E7681`).
    public static let textMuted = Color(hex: 0x6E7681)

    // MARK: - Typography Scale

    public static var screenTitleFont: Font {
        .system(size: 32, weight: .bold, design: .default)
    }

    public static var sectionHeaderFont: Font {
        .system(size: 12, weight: .semibold, design: .default)
    }

    public static var cardTitleFont: Font {
        .system(size: 16, weight: .semibold, design: .default)
    }

    public static var bodyFont: Font {
        .system(size: 15, weight: .regular, design: .default)
    }

    public static var monoAddressFont: Font {
        .system(size: 13, weight: .regular, design: .monospaced)
    }

    public static var monoCodeFont: Font {
        .system(size: 13, weight: .medium, design: .monospaced)
    }

    public static var keycapFont: Font {
        .system(size: 13, weight: .semibold, design: .monospaced)
    }

    public static var captionFont: Font {
        .system(size: 12, weight: .regular, design: .default)
    }

    public static var breadcrumbFont: Font {
        .system(size: 13, weight: .semibold, design: .rounded)
    }

    // MARK: - Radii & Spacing

    public static let cardCornerRadius: CGFloat = 16
    public static let badgeCornerRadius: CGFloat = 12
    public static let keycapCornerRadius: CGFloat = 10
    public static let pillCornerRadius: CGFloat = 999
}

/// Terminal color preset including its 5-dot swatch preview used on host cards and pickers.
public struct TerminalThemePreset: Identifiable, Equatable, Hashable, Sendable, Codable {
    public let id: String
    public let name: String
    public let backgroundHex: UInt32
    public let foregroundHex: UInt32
    public let cursorHex: UInt32
    public let swatchHexes: [UInt32]

    public init(
        id: String,
        name: String,
        backgroundHex: UInt32,
        foregroundHex: UInt32,
        cursorHex: UInt32,
        swatchHexes: [UInt32]
    ) {
        self.id = id
        self.name = name
        self.backgroundHex = backgroundHex
        self.foregroundHex = foregroundHex
        self.cursorHex = cursorHex
        self.swatchHexes = swatchHexes
    }

    public var backgroundColor: Color { Color(hex: backgroundHex) }
    public var foregroundColor: Color { Color(hex: foregroundHex) }
    public var cursorColor: Color { Color(hex: cursorHex) }
    public var swatchColors: [Color] { swatchHexes.map { Color(hex: $0) } }

    // MARK: - Built-in Presets

    public static let obsidianMint = TerminalThemePreset(
        id: "obsidian-mint",
        name: "Obsidian Mint",
        backgroundHex: 0x0B0E14,
        foregroundHex: 0xE6EDF3,
        cursorHex: 0x6EF2A6,
        swatchHexes: [0xF87171, 0x6EF2A6, 0x60A5FA, 0xC084FC, 0x38BDF8]
    )

    public static let dracula = TerminalThemePreset(
        id: "dracula",
        name: "Dracula",
        backgroundHex: 0x282A36,
        foregroundHex: 0xF8F8F2,
        cursorHex: 0x50FA7B,
        swatchHexes: [0xFF5555, 0x50FA7B, 0xBD93F9, 0xFF79C6, 0x8BE9FD]
    )

    public static let tokyoNight = TerminalThemePreset(
        id: "tokyo-night",
        name: "Tokyo Night",
        backgroundHex: 0x1A1B26,
        foregroundHex: 0xC0CAF5,
        cursorHex: 0x7AA2F7,
        swatchHexes: [0xF7768E, 0x9ECE6A, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF]
    )

    public static let solarizedDark = TerminalThemePreset(
        id: "solarized-dark",
        name: "Solarized Dark",
        backgroundHex: 0x002B36,
        foregroundHex: 0x93A1A1,
        cursorHex: 0x2AA198,
        swatchHexes: [0xDC322F, 0x859900, 0x268BD2, 0xD33682, 0x2AA198]
    )

    public static let gruvboxDark = TerminalThemePreset(
        id: "gruvbox-dark",
        name: "Gruvbox Dark",
        backgroundHex: 0x282828,
        foregroundHex: 0xEBDBB2,
        cursorHex: 0xFABD2F,
        swatchHexes: [0xFB4934, 0xB8BB26, 0xFABD2F, 0xD3869B, 0x8EC07C]
    )

    public static let allPresets: [TerminalThemePreset] = [
        .obsidianMint,
        .dracula,
        .tokyoNight,
        .solarizedDark,
        .gruvboxDark
    ]

    public static func preset(forID id: String) -> TerminalThemePreset {
        allPresets.first { $0.id == id } ?? .obsidianMint
    }
}

// MARK: - Reusable Theme Modifiers & Swatch View

public struct ObsidianCardModifier: ViewModifier {
    public let cornerRadius: CGFloat
    public let fill: Color
    public let borderColor: Color

    public init(
        cornerRadius: CGFloat = ObsidianTheme.cardCornerRadius,
        fill: Color = ObsidianTheme.surface,
        borderColor: Color = ObsidianTheme.border
    ) {
        self.cornerRadius = cornerRadius
        self.fill = fill
        self.borderColor = borderColor
    }

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
    }
}

public struct ObsidianGlassPillModifier: ViewModifier {
    public let isHighlighted: Bool

    public init(isHighlighted: Bool = false) {
        self.isHighlighted = isHighlighted
    }

    public func body(content: Content) -> some View {
        content
            .background(
                Capsule(style: .continuous)
                    .fill(ObsidianTheme.surface.opacity(0.92))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isHighlighted
                            ? ObsidianTheme.mintAccent.opacity(0.55)
                            : ObsidianTheme.border,
                        lineWidth: 1
                    )
            )
    }
}

public extension View {
    func obsidianCard(
        cornerRadius: CGFloat = ObsidianTheme.cardCornerRadius,
        fill: Color = ObsidianTheme.surface,
        borderColor: Color = ObsidianTheme.border
    ) -> some View {
        modifier(ObsidianCardModifier(cornerRadius: cornerRadius, fill: fill, borderColor: borderColor))
    }

    func obsidianGlassPill(isHighlighted: Bool = false) -> some View {
        modifier(ObsidianGlassPillModifier(isHighlighted: isHighlighted))
    }
}

/// 5-dot overlapping terminal theme swatch preview (SSHHIP card aesthetic).
public struct ThemeSwatchDotsView: View {
    public let preset: TerminalThemePreset
    public let dotSize: CGFloat

    public init(preset: TerminalThemePreset, dotSize: CGFloat = 13) {
        self.preset = preset
        self.dotSize = dotSize
    }

    public var body: some View {
        HStack(spacing: -(dotSize * 0.22)) {
            ForEach(Array(preset.swatchColors.prefix(5).enumerated()), id: \.offset) { _, color in
                Circle()
                    .fill(color)
                    .frame(width: dotSize, height: dotSize)
                    .overlay(
                        Circle()
                            .strokeBorder(ObsidianTheme.surface, lineWidth: 1)
                    )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(preset.name) theme")
    }
}
