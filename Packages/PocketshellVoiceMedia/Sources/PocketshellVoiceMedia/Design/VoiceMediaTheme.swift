import SwiftUI

/// Visual tokens matching Pocketshell's obsidian / mint / coral dark-glass theme.
public enum VoiceMediaTheme {
    /// Deep obsidian canvas (`#0B0E14`).
    public static let obsidianBackground = Color(hex: 0x0B0E14)
    /// Elevated glass capsule & sheet surface (`#141922`).
    public static let elevatedSurface = Color(hex: 0x141922)
    /// Slightly lifted circular control fill (`#1A212C`).
    public static let controlFill = Color(hex: 0x1A212C)
    /// Hairline border stroke (`#232B38`).
    public static let hairlineBorder = Color(hex: 0x232B38)
    /// Primary mint-green accent (`#6EF2A6`).
    public static let mintAccent = Color(hex: 0x6EF2A6)
    /// Active voice waveform & cancel/error coral-red (`#F87171`).
    public static let coralAccent = Color(hex: 0xF87171)
    /// Primary foreground text (`#F3F6FA`).
    public static let primaryText = Color(hex: 0xF3F6FA)
    /// Muted secondary text (`#94A3B8`).
    public static let secondaryText = Color(hex: 0x94A3B8)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}
