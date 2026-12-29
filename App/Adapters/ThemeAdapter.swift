import PocketshellCore
import PocketshellUI

/// Maps `PocketshellUI.TerminalThemePreset` identifiers to complete 16-color
/// `PocketshellCore.TerminalThemePalette` definitions for `SwiftTermHostView`.
enum ThemeAdapter {
    static let dracula = TerminalThemePalette(
        id: TerminalThemePreset.dracula.id,
        name: TerminalThemePreset.dracula.name,
        background: RGBColor(hex: "#282A36"),
        surface: RGBColor(hex: "#21222C"),
        border: RGBColor(hex: "#44475A"),
        foreground: RGBColor(hex: "#F8F8F2"),
        accent: RGBColor(hex: "#50FA7B"),
        cursor: RGBColor(hex: "#50FA7B"),
        selection: RGBColor(hex: "#4D5170"),
        selectionForeground: RGBColor(hex: "#FFFFFF"),
        ansiColors: [
            RGBColor(hex: "#21222C"),
            RGBColor(hex: "#FF5555"),
            RGBColor(hex: "#50FA7B"),
            RGBColor(hex: "#F1FA8C"),
            RGBColor(hex: "#BD93F9"),
            RGBColor(hex: "#FF79C6"),
            RGBColor(hex: "#8BE9FD"),
            RGBColor(hex: "#F8F8F2"),
            RGBColor(hex: "#6272A4"),
            RGBColor(hex: "#FF6E6E"),
            RGBColor(hex: "#69FF94"),
            RGBColor(hex: "#FFFFA5"),
            RGBColor(hex: "#D6ACFF"),
            RGBColor(hex: "#FF92DF"),
            RGBColor(hex: "#A4FFFF"),
            RGBColor(hex: "#FFFFFF")
        ],
        swatchColors: [
            RGBColor(hex: "#FF5555"),
            RGBColor(hex: "#50FA7B"),
            RGBColor(hex: "#BD93F9"),
            RGBColor(hex: "#FF79C6"),
            RGBColor(hex: "#8BE9FD")
        ]
    )

    static let solarizedDark = TerminalThemePalette(
        id: TerminalThemePreset.solarizedDark.id,
        name: TerminalThemePreset.solarizedDark.name,
        background: RGBColor(hex: "#002B36"),
        surface: RGBColor(hex: "#073642"),
        border: RGBColor(hex: "#586E75"),
        foreground: RGBColor(hex: "#93A1A1"),
        accent: RGBColor(hex: "#2AA198"),
        cursor: RGBColor(hex: "#2AA198"),
        selection: RGBColor(hex: "#1B5262"),
        selectionForeground: RGBColor(hex: "#FDF6E3"),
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
            RGBColor(hex: "#DC322F"),
            RGBColor(hex: "#859900"),
            RGBColor(hex: "#268BD2"),
            RGBColor(hex: "#D33682"),
            RGBColor(hex: "#2AA198")
        ]
    )

    static let gruvboxDark = TerminalThemePalette(
        id: TerminalThemePreset.gruvboxDark.id,
        name: TerminalThemePreset.gruvboxDark.name,
        background: RGBColor(hex: "#282828"),
        surface: RGBColor(hex: "#32302F"),
        border: RGBColor(hex: "#504945"),
        foreground: RGBColor(hex: "#EBDBB2"),
        accent: RGBColor(hex: "#FABD2F"),
        cursor: RGBColor(hex: "#FABD2F"),
        selection: RGBColor(hex: "#5B524C"),
        selectionForeground: RGBColor(hex: "#FBF1C7"),
        ansiColors: [
            RGBColor(hex: "#282828"),
            RGBColor(hex: "#CC241D"),
            RGBColor(hex: "#98971A"),
            RGBColor(hex: "#D79921"),
            RGBColor(hex: "#458588"),
            RGBColor(hex: "#B16286"),
            RGBColor(hex: "#689D6A"),
            RGBColor(hex: "#A89984"),
            RGBColor(hex: "#928374"),
            RGBColor(hex: "#FB4934"),
            RGBColor(hex: "#B8BB26"),
            RGBColor(hex: "#FABD2F"),
            RGBColor(hex: "#83A598"),
            RGBColor(hex: "#D3869B"),
            RGBColor(hex: "#8EC07C"),
            RGBColor(hex: "#EBDBB2")
        ],
        swatchColors: [
            RGBColor(hex: "#FB4934"),
            RGBColor(hex: "#B8BB26"),
            RGBColor(hex: "#FABD2F"),
            RGBColor(hex: "#D3869B"),
            RGBColor(hex: "#8EC07C")
        ]
    )

    static func terminalPalette(for themeID: String) -> TerminalThemePalette {
        switch themeID {
        case TerminalThemePreset.obsidianMint.id:
            return .obsidianMint
        case TerminalThemePreset.tokyoNight.id:
            return .tokyoNight
        case TerminalThemePreset.dracula.id:
            return dracula
        case TerminalThemePreset.solarizedDark.id:
            return solarizedDark
        case TerminalThemePreset.gruvboxDark.id:
            return gruvboxDark
        default:
            return TerminalThemePalette.preset(id: themeID)
        }
    }
}

/// Maps `PocketshellUI.TerminalFontOption` to `PocketshellCore.TerminalFontFamily`.
enum TerminalFontAdapter {
    static func coreFamily(for option: TerminalFontOption) -> TerminalFontFamily {
        switch option {
        case .jetBrainsMonoNerd:
            return .jetBrainsMonoNerd
        case .sfMono:
            return .sfMono
        }
    }

    static func uiOption(for family: TerminalFontFamily) -> TerminalFontOption {
        switch family {
        case .jetBrainsMonoNerd:
            return .jetBrainsMonoNerd
        case .sfMono:
            return .sfMono
        }
    }
}
