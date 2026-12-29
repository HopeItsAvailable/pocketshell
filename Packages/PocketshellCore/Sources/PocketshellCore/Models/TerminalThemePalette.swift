import Foundation
import SwiftTerm
#if canImport(UIKit)
import UIKit
#endif

/// Immutable 8-bit sRGB color representation usable across SwiftUI, UIKit, and SwiftTerm.
public struct RGBColor: Codable, Hashable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// Parses `#RRGGBB` or `RRGGBB` hex strings. Falls back to black on malformed input.
    public init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            self.r = 0
            self.g = 0
            self.b = 0
            return
        }
        self.r = UInt8((value >> 16) & 0xFF)
        self.g = UInt8((value >> 8) & 0xFF)
        self.b = UInt8(value & 0xFF)
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    public var swiftTermColor: SwiftTerm.Color {
        SwiftTerm.Color(red8: UInt16(r), green8: UInt16(g), blue8: UInt16(b))
    }

    #if canImport(UIKit)
    public var uiColor: UIColor {
        UIColor(
            red: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: 1.0
        )
    }
    #endif
}

/// Terminal theme palette with obsidian/mint default and 5-dot swatch color sets.
public struct TerminalThemePalette: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let background: RGBColor
    public let surface: RGBColor
    public let border: RGBColor
    public let foreground: RGBColor
    public let accent: RGBColor
    public let cursor: RGBColor
    public let selection: RGBColor
    public let selectionForeground: RGBColor
    public let ansiColors: [RGBColor]
    public let swatchColors: [RGBColor]

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case background
        case surface
        case border
        case foreground
        case accent
        case cursor
        case selection
        case selectionForeground
        case ansiColors
        case swatchColors
    }

    public init(
        id: String,
        name: String,
        background: RGBColor,
        surface: RGBColor,
        border: RGBColor,
        foreground: RGBColor,
        accent: RGBColor,
        cursor: RGBColor,
        selection: RGBColor,
        selectionForeground: RGBColor? = nil,
        ansiColors: [RGBColor],
        swatchColors: [RGBColor]
    ) {
        self.id = id
        self.name = name
        self.background = background
        self.surface = surface
        self.border = border
        self.foreground = foreground
        self.accent = accent
        self.cursor = cursor
        self.selection = selection
        self.selectionForeground = selectionForeground ?? foreground
        self.ansiColors = ansiColors
        self.swatchColors = swatchColors
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.background = try container.decode(RGBColor.self, forKey: .background)
        self.surface = try container.decode(RGBColor.self, forKey: .surface)
        self.border = try container.decode(RGBColor.self, forKey: .border)
        let decodedForeground = try container.decode(RGBColor.self, forKey: .foreground)
        self.foreground = decodedForeground
        self.accent = try container.decode(RGBColor.self, forKey: .accent)
        self.cursor = try container.decode(RGBColor.self, forKey: .cursor)
        self.selection = try container.decode(RGBColor.self, forKey: .selection)
        self.selectionForeground = try container.decodeIfPresent(RGBColor.self, forKey: .selectionForeground)
            ?? decodedForeground
        self.ansiColors = try container.decode([RGBColor].self, forKey: .ansiColors)
        self.swatchColors = try container.decode([RGBColor].self, forKey: .swatchColors)
    }

    public var swiftTermAnsiColors: [SwiftTerm.Color] {
        ansiColors.map(\.swiftTermColor)
    }

    /// Default SSHHIP-inspired obsidian/mint theme.
    public static let obsidianMint = TerminalThemePalette(
        id: "obsidian-mint",
        name: "Obsidian Mint",
        background: RGBColor(hex: "#0B0E14"),
        surface: RGBColor(hex: "#141922"),
        border: RGBColor(hex: "#232B38"),
        foreground: RGBColor(hex: "#E6EDF3"),
        accent: RGBColor(hex: "#6EF2A6"),
        cursor: RGBColor(hex: "#6EF2A6"),
        selection: RGBColor(hex: "#2B4C6F"),
        selectionForeground: RGBColor(hex: "#F8FAFC"),
        ansiColors: [
            RGBColor(hex: "#141922"), // black
            RGBColor(hex: "#F87171"), // red
            RGBColor(hex: "#6EF2A6"), // green
            RGBColor(hex: "#FBBF24"), // yellow
            RGBColor(hex: "#60A5FA"), // blue
            RGBColor(hex: "#C084FC"), // magenta
            RGBColor(hex: "#2DD4BF"), // cyan
            RGBColor(hex: "#CBD5E1"), // white
            RGBColor(hex: "#475569"), // bright black
            RGBColor(hex: "#FCA5A5"), // bright red
            RGBColor(hex: "#86EFAC"), // bright green
            RGBColor(hex: "#FDE68A"), // bright yellow
            RGBColor(hex: "#93C5FD"), // bright blue
            RGBColor(hex: "#D8B4FE"), // bright magenta
            RGBColor(hex: "#5EEAD4"), // bright cyan
            RGBColor(hex: "#F8FAFC")  // bright white
        ],
        swatchColors: [
            RGBColor(hex: "#0B0E14"),
            RGBColor(hex: "#6EF2A6"),
            RGBColor(hex: "#60A5FA"),
            RGBColor(hex: "#F87171"),
            RGBColor(hex: "#FBBF24")
        ]
    )

    public static let tokyoNight = TerminalThemePalette(
        id: "tokyo-night",
        name: "Tokyo Night",
        background: RGBColor(hex: "#1A1B26"),
        surface: RGBColor(hex: "#24283B"),
        border: RGBColor(hex: "#414868"),
        foreground: RGBColor(hex: "#C0CAF5"),
        accent: RGBColor(hex: "#7AA2F7"),
        cursor: RGBColor(hex: "#7AA2F7"),
        selection: RGBColor(hex: "#33467C"),
        selectionForeground: RGBColor(hex: "#E6ECFF"),
        ansiColors: [
            RGBColor(hex: "#15161E"),
            RGBColor(hex: "#F7768E"),
            RGBColor(hex: "#9ECE6A"),
            RGBColor(hex: "#E0AF68"),
            RGBColor(hex: "#7AA2F7"),
            RGBColor(hex: "#BB9AF7"),
            RGBColor(hex: "#7DCFFF"),
            RGBColor(hex: "#A9B1D6"),
            RGBColor(hex: "#414868"),
            RGBColor(hex: "#F7768E"),
            RGBColor(hex: "#9ECE6A"),
            RGBColor(hex: "#E0AF68"),
            RGBColor(hex: "#7AA2F7"),
            RGBColor(hex: "#BB9AF7"),
            RGBColor(hex: "#7DCFFF"),
            RGBColor(hex: "#C0CAF5")
        ],
        swatchColors: [
            RGBColor(hex: "#1A1B26"),
            RGBColor(hex: "#7AA2F7"),
            RGBColor(hex: "#9ECE6A"),
            RGBColor(hex: "#BB9AF7"),
            RGBColor(hex: "#F7768E")
        ]
    )

    public static let amberPhosphor = TerminalThemePalette(
        id: "amber-phosphor",
        name: "Amber Phosphor",
        background: RGBColor(hex: "#110E09"),
        surface: RGBColor(hex: "#1C1710"),
        border: RGBColor(hex: "#33291B"),
        foreground: RGBColor(hex: "#F6D992"),
        accent: RGBColor(hex: "#F59E0B"),
        cursor: RGBColor(hex: "#F59E0B"),
        selection: RGBColor(hex: "#543D1B"),
        selectionForeground: RGBColor(hex: "#FFFBEB"),
        ansiColors: [
            RGBColor(hex: "#1C1710"),
            RGBColor(hex: "#EF4444"),
            RGBColor(hex: "#A3E635"),
            RGBColor(hex: "#F59E0B"),
            RGBColor(hex: "#38BDF8"),
            RGBColor(hex: "#E879F9"),
            RGBColor(hex: "#2DD4BF"),
            RGBColor(hex: "#F6D992"),
            RGBColor(hex: "#574832"),
            RGBColor(hex: "#FCA5A5"),
            RGBColor(hex: "#BEF264"),
            RGBColor(hex: "#FCD34D"),
            RGBColor(hex: "#7DD3FC"),
            RGBColor(hex: "#F0ABFC"),
            RGBColor(hex: "#5EEAD4"),
            RGBColor(hex: "#FFFBEB")
        ],
        swatchColors: [
            RGBColor(hex: "#110E09"),
            RGBColor(hex: "#F59E0B"),
            RGBColor(hex: "#F6D992"),
            RGBColor(hex: "#A3E635"),
            RGBColor(hex: "#EF4444")
        ]
    )

    public static let solarizedLight = TerminalThemePalette(
        id: "solarized-light",
        name: "Solarized Light",
        background: RGBColor(hex: "#FDF6E3"),
        surface: RGBColor(hex: "#EEE8D5"),
        border: RGBColor(hex: "#D3CBB8"),
        foreground: RGBColor(hex: "#073642"),
        accent: RGBColor(hex: "#2AA198"),
        cursor: RGBColor(hex: "#268BD2"),
        selection: RGBColor(hex: "#BFD5DC"),
        selectionForeground: RGBColor(hex: "#002B36"),
        ansiColors: [
            RGBColor(hex: "#073642"),
            RGBColor(hex: "#DC322F"),
            RGBColor(hex: "#859900"),
            RGBColor(hex: "#B58900"),
            RGBColor(hex: "#268BD2"),
            RGBColor(hex: "#D33682"),
            RGBColor(hex: "#2AA198"),
            RGBColor(hex: "#EEE8D5"),
            RGBColor(hex: "#002B36"),
            RGBColor(hex: "#CB4B16"),
            RGBColor(hex: "#586E75"),
            RGBColor(hex: "#657B83"),
            RGBColor(hex: "#839496"),
            RGBColor(hex: "#6C71C4"),
            RGBColor(hex: "#93A1A1"),
            RGBColor(hex: "#FDF6E3")
        ],
        swatchColors: [
            RGBColor(hex: "#FDF6E3"),
            RGBColor(hex: "#2AA198"),
            RGBColor(hex: "#268BD2"),
            RGBColor(hex: "#DC322F"),
            RGBColor(hex: "#B58900")
        ]
    )

    public static let allPresets: [TerminalThemePalette] = [
        .obsidianMint,
        .tokyoNight,
        .amberPhosphor,
        .solarizedLight
    ]

    public static func preset(id: String) -> TerminalThemePalette {
        allPresets.first(where: { $0.id == id }) ?? .obsidianMint
    }
}
