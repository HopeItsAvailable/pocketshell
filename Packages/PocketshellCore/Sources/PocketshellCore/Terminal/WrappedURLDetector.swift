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

/// Pure-Swift multi-line soft-wrapped, TUI-wrapped, and OSC 8 hyperlink detector.
///
/// Reconstructs logical lines across:
/// 1. Explicit OSC 8 hyperlinks (single-line or multi-line).
/// 2. Terminal soft-wrapped lines (`isWrappedFromPrevious == true`).
/// 3. TUI-wrapped lines (`isWrappedFromPrevious == false`) where applications like `agy`,
///    `herdr`, or `tmux` wrap long URLs via cursor positioning with consistent left indentation
///    or box-drawing borders (`│`).
public enum WrappedURLDetector {
    private static let allowedSchemes: Set<String> = ["http", "https"]
    private static let minimumTUIWrapWidth = 32
    private static let verticalBorderChars: Set<Character> = [
        "│", "┃", "║", "┆", "┇", "┊", "┋", "|"
    ]
    private static let bulletLeadingChars: Set<Character> = [
        "•", "◦", "▪", "▫", "▸", "▹", "→", "‣"
    ]
    private static let sentenceStopChars: Set<Character> = [
        ".", ",", ";", "!", ")", "]", "}"
    ]

    private struct RowLayout {
        let chars: [Character]
        let leftBorder: Character?
        let leftBorderIndex: Int?
        let leftIndent: Int
        let contentStart: Int
        let contentEnd: Int
        let rightBorder: Character?
        let rightBorderIndex: Int?

        var hasContent: Bool {
            contentStart < contentEnd
        }
    }

    private struct StitchedChar {
        let char: Character
        let row: Int
        let offsetInRow: Int
    }

    /// Detects an `http://` or `https://` URL at `(tappedRow, tappedColumn)`.
    ///
    /// Priority:
    /// 1. Explicit OSC 8 hyperlink on the tapped cell (returns `nil` if OSC 8 uses a disallowed scheme).
    /// 2. Soft-wrapped and TUI-wrapped text reconstruction joining consecutive wrapped rows backward and forward.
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
            let multiLineOSC8 = doesOSC8SpanMultipleRows(
                url: osc8URL,
                in: rows,
                tappedRow: tappedRow
            )
            return DetectedURLMatch(
                url: osc8URL,
                displayString: osc8URL.absoluteString,
                source: .osc8,
                isMultiLine: multiLineOSC8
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

        let layouts = rows.map { parseLayout(for: $0.text) }
        let windowWidth = rows.map { $0.text.count }.max() ?? 0

        // 1. Expand across standard terminal soft-wrapped lines (`isWrappedFromPrevious == true`).
        var startRow = tappedRow
        while startRow > 0 && rows[startRow].isWrappedFromPrevious {
            startRow -= 1
        }

        var endRow = tappedRow
        while endRow + 1 < rows.count && rows[endRow + 1].isWrappedFromPrevious {
            endRow += 1
        }

        // 2. Expand backward across TUI-wrapped continuations (`isWrappedFromPrevious == false`)
        //    so tapping row 2 or row 3 of a TUI-indented wrapped URL finds its `https://` origin.
        var tuiJoinedBefore = Set<Int>()
        while startRow > 0, !rows[startRow].isWrappedFromPrevious {
            let prev = startRow - 1
            if canLinkTUIContinuation(
                previous: layouts[prev],
                next: layouts[startRow],
                windowWidth: windowWidth
            ) {
                tuiJoinedBefore.insert(startRow)
                startRow = prev
                while startRow > 0 && rows[startRow].isWrappedFromPrevious {
                    startRow -= 1
                }
            } else {
                break
            }
        }

        // 3. Expand forward across TUI-wrapped continuations so tapping row 1 of a TUI-wrapped URL
        //    collects all remaining continuation rows.
        while endRow + 1 < rows.count {
            let next = endRow + 1
            if rows[next].isWrappedFromPrevious {
                endRow = next
            } else if canLinkTUIContinuation(
                previous: layouts[endRow],
                next: layouts[next],
                windowWidth: windowWidth
            ) {
                tuiJoinedBefore.insert(next)
                endRow = next
            } else {
                break
            }
        }

        // 4. Assemble the stitched character stream with exact source row/offset provenance.
        var stitched: [StitchedChar] = []
        var tappedOffsetInStitched: Int?

        for rowIndex in startRow...endRow {
            let layout = layouts[rowIndex]
            let isTUIContinuation = tuiJoinedBefore.contains(rowIndex)
            let isFollowedByTUIContinuation = tuiJoinedBefore.contains(rowIndex + 1)

            let sliceStart = isTUIContinuation ? layout.contentStart : 0
            let sliceEnd = (isFollowedByTUIContinuation || (isTUIContinuation && layout.rightBorder != nil))
                ? layout.contentEnd
                : layout.chars.count

            guard sliceStart < sliceEnd else { continue }

            for offset in sliceStart..<sliceEnd {
                if rowIndex == tappedRow && offset == targetCharOffset {
                    tappedOffsetInStitched = stitched.count
                }
                stitched.append(StitchedChar(char: layout.chars[offset], row: rowIndex, offsetInRow: offset))
            }
        }

        guard let tappedOffset = tappedOffsetInStitched else {
            return nil
        }

        return detectURL(inStitched: stitched, tappedOffset: tappedOffset)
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

    // MARK: - TUI Wrap Layout & Stitching Heuristics

    private static func doesOSC8SpanMultipleRows(
        url: URL,
        in rows: [TerminalRowSnapshot],
        tappedRow: Int
    ) -> Bool {
        let neighborIndices = [tappedRow - 1, tappedRow + 1].filter { rows.indices.contains($0) }
        for neighbor in neighborIndices {
            let colCount = rows[neighbor].text.count
            for col in 0..<colCount {
                if rows[neighbor].osc8Link(at: col) == url {
                    return true
                }
            }
        }
        return false
    }

    private static func parseLayout(for text: String) -> RowLayout {
        let chars = Array(text)
        let count = chars.count
        var index = 0

        // Leading spaces before an optional left TUI border.
        while index < count && chars[index] == " " {
            index += 1
        }

        var leftBorder: Character?
        var leftBorderIndex: Int?
        var leftIndent = index

        if index < count && verticalBorderChars.contains(chars[index]) {
            leftBorder = chars[index]
            leftBorderIndex = index
            index += 1
            let spacesStart = index
            while index < count && chars[index] == " " {
                index += 1
            }
            leftIndent = index - spacesStart
        }

        let contentStart = index

        // Detect an optional trailing vertical TUI border on the right side of the row.
        var end = count
        while end > contentStart && chars[end - 1] == " " {
            end -= 1
        }

        var rightBorder: Character?
        var rightBorderIndex: Int?
        if end > contentStart && verticalBorderChars.contains(chars[end - 1]) {
            rightBorder = chars[end - 1]
            rightBorderIndex = end - 1
            end -= 1
            while end > contentStart && chars[end - 1] == " " {
                end -= 1
            }
        }

        return RowLayout(
            chars: chars,
            leftBorder: leftBorder,
            leftBorderIndex: leftBorderIndex,
            leftIndent: leftIndent,
            contentStart: contentStart,
            contentEnd: end,
            rightBorder: rightBorder,
            rightBorderIndex: rightBorderIndex
        )
    }

    private static func canLinkTUIContinuation(
        previous: RowLayout,
        next: RowLayout,
        windowWidth: Int
    ) -> Bool {
        guard previous.hasContent, next.hasContent else {
            return false
        }

        // 1. Consistent left frame: same optional left border at the same column and same left indent.
        guard previous.leftBorder == next.leftBorder,
              previous.leftBorderIndex == next.leftBorderIndex,
              previous.leftIndent == next.leftIndent else {
            return false
        }

        // 2. Previous row must run to the right wrap edge (either right box border or viewport edge).
        let rightEdge: Int
        let hasMatchedRightBorder = previous.rightBorder != nil
            && previous.rightBorder == next.rightBorder
            && previous.rightBorderIndex == next.rightBorderIndex

        if hasMatchedRightBorder, let borderCol = previous.rightBorderIndex {
            rightEdge = borderCol
        } else {
            rightEdge = max(previous.chars.count, windowWidth)
            guard rightEdge >= minimumTUIWrapWidth else {
                return false
            }
        }

        let edgeTolerance = min(4, max(2, previous.leftIndent + 1))
        let trailingGap = rightEdge - previous.contentEnd
        guard trailingGap >= 0 && trailingGap <= edgeTolerance else {
            return false
        }

        // 3. Previous row must end with an open URL-compatible character (never sentence punctuation
        //    or hard delimiters like quotes/brackets). A trailing `?` only continues into a query
        //    parameter token (`key=value`), not a new sentence after a question mark.
        let prevLastChar = previous.chars[previous.contentEnd - 1]
        guard !isHardDelimiter(prevLastChar),
              !sentenceStopChars.contains(prevLastChar),
              !verticalBorderChars.contains(prevLastChar) else {
            return false
        }
        if prevLastChar == "?" {
            var tokenEnd = next.contentStart
            while tokenEnd < next.contentEnd && !isHardDelimiter(next.chars[tokenEnd]) {
                tokenEnd += 1
            }
            let leadingToken = next.chars[next.contentStart..<tokenEnd]
            guard leadingToken.contains("=") else {
                return false
            }
        }

        // 4. Next row must begin immediately at contentStart with valid URL continuation characters,
        //    NOT a new URL scheme (`http://`/`https://`), bullet marker, or delimiter.
        let nextFirstChar = next.chars[next.contentStart]
        guard !isHardDelimiter(nextFirstChar),
              !verticalBorderChars.contains(nextFirstChar),
              !bulletLeadingChars.contains(nextFirstChar),
              isValidURLContinuationStart(nextFirstChar) else {
            return false
        }

        // Reject markdown/list bullets like `- item`, `* item`, `+ item`.
        if (nextFirstChar == "-" || nextFirstChar == "*" || nextFirstChar == "+"),
           next.contentStart + 1 < next.contentEnd,
           next.chars[next.contentStart + 1].isWhitespace {
            return false
        }

        // Do not join two separate stacked URLs.
        if matchWebSchemePrefix(in: next.chars, at: next.contentStart) != nil {
            return false
        }

        return true
    }

    private static func isValidURLContinuationStart(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else {
            return false
        }
        switch ch {
        case "\"", "'", "`", "<", ">", "{", "}", "|", "\\", "^", "[", "]":
            return false
        default:
            return true
        }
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
        inStitched stitched: [StitchedChar],
        tappedOffset: Int
    ) -> DetectedURLMatch? {
        let characters = stitched.map(\.char)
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
                    var contributedRows = Set<Int>()
                    for pos in candidateStart..<trimmedEnd {
                        contributedRows.insert(stitched[pos].row)
                    }
                    return DetectedURLMatch(
                        url: url,
                        displayString: trimmedCandidate,
                        source: .wrappedText,
                        isMultiLine: contributedRows.count > 1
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
        case "\"", "'", "`", "<", ">", "│", "┃", "║", "┆", "┇", "┊", "┋":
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
