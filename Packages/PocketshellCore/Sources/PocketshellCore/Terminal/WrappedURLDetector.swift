import Foundation

/// Immutable snapshot of a single terminal buffer row for pure-Swift URL detection.
public struct TerminalRowSnapshot: Sendable {
    public let text: String
    public let isWrappedFromPrevious: Bool
    private let osc8Provider: @Sendable (Int) -> URL?

    public init(
        text: String,
        isWrappedFromPrevious: Bool,
        osc8LinkAt: @escaping @Sendable (Int) -> URL? = { _ in nil }
    ) {
        self.text = text
        self.isWrappedFromPrevious = isWrappedFromPrevious
        self.osc8Provider = osc8LinkAt
    }

    public init(
        text: String,
        isWrappedFromPrevious: Bool,
        osc8Links: [Int: URL]
    ) {
        self.text = text
        self.isWrappedFromPrevious = isWrappedFromPrevious
        self.osc8Provider = { column in osc8Links[column] }
    }

    public func osc8Link(at column: Int) -> URL? {
        osc8Provider(column)
    }
}

/// Pure-Swift multi-line soft-wrapped URL & OSC 8 hyperlink detector.
///
/// Reconstructs logical lines across 2+ consecutive soft-wrapped terminal rows so tapping
/// any row of a wrapped URL returns the complete, intact `http://` or `https://` URL.
public enum WrappedURLDetector {
    private static let allowedSchemes: Set<String> = ["http", "https"]

    /// Detects an `http://` or `https://` URL at `(tappedRow, tappedColumn)`.
    ///
    /// Priority:
    /// 1. Explicit OSC 8 hyperlink on the tapped cell (returns `nil` if OSC 8 uses a disallowed scheme).
    /// 2. Soft-wrapped text reconstruction joining consecutive wrapped rows backward and forward.
    public static func detectURL(
        in rows: [TerminalRowSnapshot],
        tappedRow: Int,
        tappedColumn: Int
    ) -> DetectedURLMatch? {
        guard rows.indices.contains(tappedRow), tappedColumn >= 0 else {
            return nil
        }

        // 1. Check explicit OSC 8 hyperlink first.
        if let osc8URL = rows[tappedRow].osc8Link(at: tappedColumn) {
            guard isAllowedWebURL(osc8URL) else {
                return nil
            }
            return DetectedURLMatch(
                url: osc8URL,
                displayString: osc8URL.absoluteString,
                source: .osc8
            )
        }

        // 2. Expand backward and forward to the full soft-wrapped logical line.
        var startRow = tappedRow
        while startRow > 0 && rows[startRow].isWrappedFromPrevious {
            startRow -= 1
        }

        var endRow = tappedRow
        while endRow + 1 < rows.count && rows[endRow + 1].isWrappedFromPrevious {
            endRow += 1
        }

        var joinedText = ""
        var tappedOffsetInJoined = 0

        for rowIndex in startRow...endRow {
            let rowText = rows[rowIndex].text
            if rowIndex < tappedRow {
                tappedOffsetInJoined += rowText.count
            }
            joinedText.append(rowText)
        }

        let targetRowText = rows[tappedRow].text
        guard tappedColumn < targetRowText.count else {
            return nil
        }
        tappedOffsetInJoined += tappedColumn

        return detectURL(inLogicalLine: joinedText, tappedOffset: tappedOffsetInJoined)
    }

    /// Parses SwiftTerm's OSC 8 payload string (`"params;url"` or direct URL) into a validated web URL.
    public static func parseOSC8Payload(_ payload: String) -> URL? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let urlCandidate: String
        if let semicolon = trimmed.firstIndex(of: ";") {
            urlCandidate = String(trimmed[trimmed.index(after: semicolon)...])
        } else {
            urlCandidate = trimmed
        }

        guard let url = URL(string: urlCandidate), isAllowedWebURL(url) else {
            return nil
        }
        return url
    }

    /// Validates that a URL uses an allowed web scheme (`http` or `https`) with a non-empty host.
    public static func isAllowedWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              allowedSchemes.contains(scheme),
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    // MARK: - Internal Extraction

    private static func detectURL(
        inLogicalLine line: String,
        tappedOffset: Int
    ) -> DetectedURLMatch? {
        let characters = Array(line)
        guard tappedOffset >= 0, tappedOffset < characters.count else {
            return nil
        }

        var index = 0
        while index < characters.count {
            guard let schemeLength = matchWebSchemePrefix(in: characters, at: index) else {
                index += 1
                continue
            }

            let candidateStart = index
            var candidateEnd = index + schemeLength

            while candidateEnd < characters.count && !isHardDelimiter(characters[candidateEnd]) {
                candidateEnd += 1
            }

            let rawCandidate = String(characters[candidateStart..<candidateEnd])
            let trimmedCandidate = trimTrailingPunctuation(rawCandidate)
            let trimmedEnd = candidateStart + trimmedCandidate.count

            if tappedOffset >= candidateStart && tappedOffset < trimmedEnd {
                if let url = URL(string: trimmedCandidate), isAllowedWebURL(url) {
                    return DetectedURLMatch(
                        url: url,
                        displayString: trimmedCandidate,
                        source: .wrappedText
                    )
                }
            }

            index = max(candidateEnd, index + 1)
        }

        return nil
    }

    private static func matchWebSchemePrefix(in chars: [Character], at start: Int) -> Int? {
        // Ensure we don't match in the middle of an identifier like "nothttps://..."
        if start > 0 {
            let previous = chars[start - 1]
            if previous.isLetter || previous.isNumber || previous == "_" || previous == "-" {
                return nil
            }
        }

        if matchesCaseInsensitive("https://", in: chars, at: start) {
            return 8
        }
        if matchesCaseInsensitive("http://", in: chars, at: start) {
            return 7
        }
        return nil
    }

    private static func matchesCaseInsensitive(_ pattern: String, in chars: [Character], at start: Int) -> Bool {
        let patternChars = Array(pattern)
        guard start + patternChars.count <= chars.count else { return false }
        for offset in 0..<patternChars.count {
            if String(chars[start + offset]).lowercased() != String(patternChars[offset]) {
                return false
            }
        }
        return true
    }

    private static func isHardDelimiter(_ ch: Character) -> Bool {
        if ch.isWhitespace || ch.isNewline {
            return true
        }
        switch ch {
        case "\"", "'", "`", "<", ">":
            return true
        default:
            return false
        }
    }

    /// Strips trailing punctuation (`.`, `,`, `;`, `:`, `!`, `?`, quotes, angle brackets)
    /// and unbalanced closing brackets (`)`, `]`, `}`) while preserving balanced pairs.
    private static func trimTrailingPunctuation(_ candidate: String) -> String {
        var result = candidate

        while let last = result.last {
            switch last {
            case ".", ",", ";", ":", "!", "?", "'", "\"", "`", "<", ">":
                result.removeLast()

            case ")":
                let openCount = result.filter { $0 == "(" }.count
                let closeCount = result.filter { $0 == ")" }.count
                if closeCount > openCount {
                    result.removeLast()
                } else {
                    return result
                }

            case "]":
                let openCount = result.filter { $0 == "[" }.count
                let closeCount = result.filter { $0 == "]" }.count
                if closeCount > openCount {
                    result.removeLast()
                } else {
                    return result
                }

            case "}":
                let openCount = result.filter { $0 == "{" }.count
                let closeCount = result.filter { $0 == "}" }.count
                if closeCount > openCount {
                    result.removeLast()
                } else {
                    return result
                }

            default:
                return result
            }
        }

        return result
    }
}
