import Foundation

/// Immutable snapshot of a single terminal buffer row for pure-Swift URL detection.
public struct TerminalRowSnapshot: Sendable {
    public enum OSC8LinkResolution: Equatable, Hashable, Sendable {
        case none
        case allowed(URL)
        case disallowed
    }

    public let text: String
    public let isWrappedFromPrevious: Bool
    private let columnToCharacterIndex: [Int]?
    private let osc8Resolver: @Sendable (Int) -> OSC8LinkResolution

    public init(
        text: String,
        isWrappedFromPrevious: Bool,
        columnToCharacterIndex: [Int]? = nil,
        osc8LinkAt: @escaping @Sendable (Int) -> URL? = { _ in nil }
    ) {
        self.text = text
        self.isWrappedFromPrevious = isWrappedFromPrevious
        self.columnToCharacterIndex = columnToCharacterIndex
        self.osc8Resolver = { column in
            guard let url = osc8LinkAt(column) else {
                return .none
            }
            return WrappedURLDetector.isAllowedWebURL(url) ? .allowed(url) : .disallowed
        }
    }

    public init(
        text: String,
        isWrappedFromPrevious: Bool,
        columnToCharacterIndex: [Int]? = nil,
        osc8Links: [Int: URL]
    ) {
        self.text = text
        self.isWrappedFromPrevious = isWrappedFromPrevious
        self.columnToCharacterIndex = columnToCharacterIndex
        self.osc8Resolver = { column in
            guard let url = osc8Links[column] else {
                return .none
            }
            return WrappedURLDetector.isAllowedWebURL(url) ? .allowed(url) : .disallowed
        }
    }

    public init(
        text: String,
        isWrappedFromPrevious: Bool,
        columnToCharacterIndex: [Int]? = nil,
        osc8Payloads: [Int: String]
    ) {
        self.text = text
        self.isWrappedFromPrevious = isWrappedFromPrevious
        self.columnToCharacterIndex = columnToCharacterIndex
        self.osc8Resolver = { column in
            guard let payload = osc8Payloads[column] else {
                return .none
            }
            return WrappedURLDetector.resolveOSC8Payload(payload)
        }
    }

    /// Builds a visual-grid-column to `Character`-offset lookup table from per-character display widths.
    public static func columnMapping(forCellWidths widths: [Int]) -> [Int] {
        var mapping: [Int] = []
        mapping.reserveCapacity(widths.reduce(0) { $0 + max(1, $1) })
        for (charIndex, width) in widths.enumerated() {
            let span = max(1, width)
            for _ in 0..<span {
                mapping.append(charIndex)
            }
        }
        return mapping
    }

    public func osc8Link(at column: Int) -> URL? {
        if case .allowed(let url) = osc8Resolver(column) {
            return url
        }
        return nil
    }

    public func osc8Resolution(at column: Int) -> OSC8LinkResolution {
        osc8Resolver(column)
    }

    public func characterOffset(forGridColumn column: Int) -> Int? {
        guard column >= 0 else { return nil }
        if let columnToCharacterIndex {
            guard column < columnToCharacterIndex.count else { return nil }
            return columnToCharacterIndex[column]
        }
        guard column < text.count else { return nil }
        return column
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

        switch rows[tappedRow].osc8Resolution(at: tappedColumn) {
        case .allowed(let osc8URL):
            return DetectedURLMatch(
                url: osc8URL,
                displayString: osc8URL.absoluteString,
                source: .osc8
            )
        case .disallowed:
            return nil
        case .none:
            break
        }

        guard let targetCharOffset = rows[tappedRow].characterOffset(forGridColumn: tappedColumn),
              targetCharOffset >= 0,
              targetCharOffset < rows[tappedRow].text.count else {
            return nil
        }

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

        tappedOffsetInJoined += targetCharOffset

        return detectURL(inLogicalLine: joinedText, tappedOffset: tappedOffsetInJoined)
    }

    /// Resolves SwiftTerm's OSC 8 payload string (`"params;url"` or direct URL) distinguishing
    /// empty/no-link payloads from allowed web URLs and disallowed/malformed targets.
    public static func resolveOSC8Payload(_ payload: String) -> TerminalRowSnapshot.OSC8LinkResolution {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }

        let urlCandidate: String
        if let semicolon = trimmed.firstIndex(of: ";") {
            let prefix = trimmed[..<semicolon]
            if isOSC8ParamsPrefix(prefix) {
                urlCandidate = String(trimmed[trimmed.index(after: semicolon)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                urlCandidate = trimmed
            }
        } else {
            urlCandidate = trimmed
        }

        guard !urlCandidate.isEmpty else { return .none }

        guard let url = URL(string: urlCandidate), isAllowedWebURL(url) else {
            return .disallowed
        }
        return .allowed(url)
    }

    /// Parses SwiftTerm's OSC 8 payload string (`"params;url"` or direct URL) into a validated web URL.
    public static func parseOSC8Payload(_ payload: String) -> URL? {
        if case .allowed(let url) = resolveOSC8Payload(payload) {
            return url
        }
        return nil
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

    private static func isOSC8ParamsPrefix(_ prefix: Substring) -> Bool {
        if prefix.isEmpty {
            return true
        }
        if prefix.contains("://") {
            return false
        }
        let segments = prefix.split(separator: ":", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }
        for segment in segments {
            guard !segment.isEmpty,
                  let equalsIndex = segment.firstIndex(of: "=") else {
                return false
            }
            let key = segment[..<equalsIndex]
            guard !key.isEmpty else { return false }
            let validKey = key.unicodeScalars.allSatisfy { scalar in
                let v = scalar.value
                return (v >= 0x30 && v <= 0x39)
                    || (v >= 0x41 && v <= 0x5A)
                    || (v >= 0x61 && v <= 0x7A)
                    || v == 0x2D
                    || v == 0x2E
                    || v == 0x5F
            }
            guard validKey else { return false }
        }
        return true
    }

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
