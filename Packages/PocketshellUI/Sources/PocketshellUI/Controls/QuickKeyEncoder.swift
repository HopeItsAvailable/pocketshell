import Foundation

/// Terminal keys supported by `QuickKeyEncoder`, the Extra Keys drawer, and the CommandDial.
public enum QuickKey: Equatable, Hashable, Sendable, Codable {
    case escape
    case tab
    case shiftTab
    case enter
    case ctrlC
    case ctrlD
    case ctrlZ
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case home
    case end
    case pageUp
    case pageDown
    case f1
    case f2
    case f3
    case f4
    case f5
    case f6
    case f7
    case f8
    case character(String)

    /// Unmodified VT100/xterm escape sequence or character text.
    public var baseSequence: String {
        switch self {
        case .escape:
            return "\u{1B}"
        case .tab:
            return "\t"
        case .shiftTab:
            return "\u{1B}[Z"
        case .enter:
            return "\r"
        case .ctrlC:
            return "\u{03}"
        case .ctrlD:
            return "\u{04}"
        case .ctrlZ:
            return "\u{1A}"
        case .arrowUp:
            return ArrowDirection.up.ansiSequence
        case .arrowDown:
            return ArrowDirection.down.ansiSequence
        case .arrowLeft:
            return ArrowDirection.left.ansiSequence
        case .arrowRight:
            return ArrowDirection.right.ansiSequence
        case .home:
            return "\u{1B}[H"
        case .end:
            return "\u{1B}[F"
        case .pageUp:
            return "\u{1B}[5~"
        case .pageDown:
            return "\u{1B}[6~"
        case .f1:
            return "\u{1B}OP"
        case .f2:
            return "\u{1B}OQ"
        case .f3:
            return "\u{1B}OR"
        case .f4:
            return "\u{1B}OS"
        case .f5:
            return "\u{1B}[15~"
        case .f6:
            return "\u{1B}[17~"
        case .f7:
            return "\u{1B}[18~"
        case .f8:
            return "\u{1B}[19~"
        case .character(let value):
            return value
        }
    }
}

/// Pure-Swift encoder managing sticky `Ctrl` and `Alt` modifiers and terminal key sequences.
///
/// Sticky modifiers stay armed until the next key is encoded, then automatically release.
public struct QuickKeyEncoder: Equatable, Sendable {
    public var isCtrlArmed: Bool
    public var isAltArmed: Bool

    public init(isCtrlArmed: Bool = false, isAltArmed: Bool = false) {
        self.isCtrlArmed = isCtrlArmed
        self.isAltArmed = isAltArmed
    }

    public var hasArmedModifier: Bool {
        isCtrlArmed || isAltArmed
    }

    public mutating func toggleCtrl() {
        isCtrlArmed.toggle()
    }

    public mutating func toggleAlt() {
        isAltArmed.toggle()
    }

    public mutating func clearModifiers() {
        isCtrlArmed = false
        isAltArmed = false
    }

    /// Encodes a `QuickKey` applying any armed sticky modifiers, then auto-releases them.
    public mutating func encode(_ key: QuickKey) -> String {
        let ctrlWasArmed = isCtrlArmed
        let altWasArmed = isAltArmed
        defer {
            isCtrlArmed = false
            isAltArmed = false
        }

        let hasModifier = ctrlWasArmed || altWasArmed
        let csiModifier = 1 + (altWasArmed ? 2 : 0) + (ctrlWasArmed ? 4 : 0)

        switch key {
        case .character(let text):
            return applyModifiers(to: text, ctrl: ctrlWasArmed, alt: altWasArmed)

        case .escape:
            return key.baseSequence

        case .tab, .enter, .ctrlC, .ctrlD, .ctrlZ:
            let base = key.baseSequence
            return altWasArmed ? "\u{1B}\(base)" : base

        case .shiftTab:
            return hasModifier ? "\u{1B}[1;\(csiModifier + 1)Z" : key.baseSequence

        case .arrowUp:
            return hasModifier ? "\u{1B}[1;\(csiModifier)A" : key.baseSequence
        case .arrowDown:
            return hasModifier ? "\u{1B}[1;\(csiModifier)B" : key.baseSequence
        case .arrowRight:
            return hasModifier ? "\u{1B}[1;\(csiModifier)C" : key.baseSequence
        case .arrowLeft:
            return hasModifier ? "\u{1B}[1;\(csiModifier)D" : key.baseSequence

        case .home:
            return hasModifier ? "\u{1B}[1;\(csiModifier)H" : key.baseSequence
        case .end:
            return hasModifier ? "\u{1B}[1;\(csiModifier)F" : key.baseSequence

        case .pageUp:
            return hasModifier ? "\u{1B}[5;\(csiModifier)~" : key.baseSequence
        case .pageDown:
            return hasModifier ? "\u{1B}[6;\(csiModifier)~" : key.baseSequence

        case .f1:
            return hasModifier ? "\u{1B}[1;\(csiModifier)P" : key.baseSequence
        case .f2:
            return hasModifier ? "\u{1B}[1;\(csiModifier)Q" : key.baseSequence
        case .f3:
            return hasModifier ? "\u{1B}[1;\(csiModifier)R" : key.baseSequence
        case .f4:
            return hasModifier ? "\u{1B}[1;\(csiModifier)S" : key.baseSequence
        case .f5:
            return hasModifier ? "\u{1B}[15;\(csiModifier)~" : key.baseSequence
        case .f6:
            return hasModifier ? "\u{1B}[17;\(csiModifier)~" : key.baseSequence
        case .f7:
            return hasModifier ? "\u{1B}[18;\(csiModifier)~" : key.baseSequence
        case .f8:
            return hasModifier ? "\u{1B}[19;\(csiModifier)~" : key.baseSequence
        }
    }

    /// Convenience helper for encoding raw typed text (e.g. from the iOS software keyboard)
    /// when sticky `Ctrl` or `Alt` is armed, applying modifiers to the first character and
    /// auto-releasing them.
    public mutating func encodeText(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        guard hasArmedModifier else { return text }

        if text.count == 1 {
            return encode(.character(text))
        }

        let first = String(text.prefix(1))
        let rest = String(text.dropFirst())
        return encode(.character(first)) + rest
    }

    /// Maps an ASCII character to its standard terminal control byte (`0x00`–`0x1F`) if applicable.
    public static func controlByte(for character: Character) -> UInt8? {
        guard let ascii = character.asciiValue else { return nil }
        switch ascii {
        case 0x41...0x5A: // 'A'...'Z'
            return ascii - 0x40
        case 0x61...0x7A: // 'a'...'z'
            return ascii - 0x60
        case 0x40, 0x20: // '@' or ' ' -> NUL (0x00)
            return 0x00
        case 0x5B: // '[' -> ESC (0x1B)
            return 0x1B
        case 0x5C: // '\' -> FS (0x1C)
            return 0x1C
        case 0x5D: // ']' -> GS (0x1D)
            return 0x1D
        case 0x5E: // '^' -> RS (0x1E)
            return 0x1E
        case 0x5F: // '_' -> US (0x1F)
            return 0x1F
        default:
            return nil
        }
    }

    private func applyModifiers(to text: String, ctrl: Bool, alt: Bool) -> String {
        guard !text.isEmpty else { return "" }

        var payload = text
        if ctrl, text.count == 1, let firstChar = text.first, let byte = Self.controlByte(for: firstChar) {
            payload = String(UnicodeScalar(byte))
        }

        if alt {
            return "\u{1B}\(payload)"
        }
        return payload
    }
}
