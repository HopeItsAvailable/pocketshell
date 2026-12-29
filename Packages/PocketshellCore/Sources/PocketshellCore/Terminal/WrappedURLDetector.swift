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

    public var visualColumnCount: Int {
        columnToCharacterIndex?.count ?? text.count
    }

    internal var visualColumnMapping: [Int]? {
        columnToCharacterIndex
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
    /// Box-drawing vertical pane dividers (including ASCII `|`) used for split-pane bounds.
    private static let verticalBorderChars: Set<Character> = [
        "│", "┃", "║", "┆", "┇", "┊", "┋", "|"
    ]
    /// Vertical scrollbar/gutter glyphs drawn at the far-right viewport edge by TUIs such as
    /// `herdr` (`▕` U+2595 track/resting thumb, `▐` U+2590 active thumb) and box-drawing
    /// scrollbars (excluding ASCII `|`).
    private static let verticalScrollbarChars: Set<Character> = [
        "│", "┃", "║", "┆", "┇", "┊", "┋",
        "▕", "▐", "▏", "▎", "▍", "▌", "▋", "▊", "▉", "█"
    ]
    private static let bulletLeadingChars: Set<Character> = [
        "•", "◦", "▪", "▫", "▸", "▹", "→", "‣"
    ]
    private static let sentenceStopChars: Set<Character> = [
        ".", ",", ";", "!", ")", "]", "}"
    ]

    private struct PaneBounds: Equatable {
        let leftBorder: Character?
        let leftBorderCol: Int?
        let rightBorder: Character?
        let rightBorderCol: Int?
        /// True when `rightBorderCol` sits at the far-right terminal edge with no non-whitespace
        /// content to its right across rows (e.g., `herdr` scrollbar glyphs `▕`/`▐`/`│`/`┃` on
        /// some rows and spaces on adjacent rows).
        let isOptionalRightEdgeBorder: Bool
    }

    private struct RowVisualMetrics {
        let chars: [Character]
        let visualColumnCount: Int
        let charStartCols: [Int]
        let charEndCols: [Int]
        private let columnMapping: [Int]?

        init(snapshot: TerminalRowSnapshot) {
            let chars = Array(snapshot.text)
            self.chars = chars
            self.columnMapping = snapshot.visualColumnMapping

            if let mapping = snapshot.visualColumnMapping {
                self.visualColumnCount = mapping.count

                var startCols = Array(repeating: -1, count: chars.count)
                var endCols = Array(repeating: -1, count: chars.count)

                for (col, charIdx) in mapping.enumerated() {
                    guard charIdx >= 0, charIdx < chars.count else { continue }
                    if startCols[charIdx] == -1 {
                        startCols[charIdx] = col
                    }
                    endCols[charIdx] = col + 1
                }

                for idx in 0..<chars.count where startCols[idx] == -1 {
                    let fallbackStart = idx > 0 ? endCols[idx - 1] : 0
                    startCols[idx] = fallbackStart
                    endCols[idx] = fallbackStart + 1
                }

                self.charStartCols = startCols
                self.charEndCols = endCols
            } else {
                let count = chars.count
                self.visualColumnCount = count
                self.charStartCols = Array(0..<count)
                self.charEndCols = Array(1..<(count + 1))
            }
        }

        func characterIndex(atVisualColumn column: Int) -> Int? {
            guard column >= 0 else { return nil }
            if let columnMapping {
                guard column < columnMapping.count else { return nil }
                let idx = columnMapping[column]
                return (idx >= 0 && idx < chars.count) ? idx : nil
            }
            guard column < chars.count else { return nil }
            return column
        }
    }

    private struct RowLayout {
        let chars: [Character]
        let paneStartCharIndex: Int
        let paneEndCharIndex: Int
        let paneStartVisualCol: Int
        let paneEndVisualCol: Int
        let leftBorder: Character?
        let leftBorderCol: Int?
        let leftIndentVisualCols: Int
        let listBodyStartVisualCol: Int?
        let contentStartCharIndex: Int
        let contentEndCharIndex: Int
        let contentEndVisualCol: Int
        let rightBorder: Character?
        let rightBorderCol: Int?

        var hasContent: Bool {
            contentStartCharIndex < contentEndCharIndex
        }

        var contentVisualWidth: Int {
            max(0, contentEndVisualCol - (paneStartVisualCol + leftIndentVisualCols))
        }

        var paneVisualWidth: Int {
            max(0, paneEndVisualCol - paneStartVisualCol)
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

        let rowMetrics = rows.map(RowVisualMetrics.init)
        guard let targetCharOffset = rowMetrics[tappedRow].characterIndex(atVisualColumn: tappedColumn) else {
            return nil
        }

        let windowWidth = rowMetrics.map(\.visualColumnCount).max() ?? 0

        guard let paneBounds = detectPaneBounds(
            in: rowMetrics,
            tappedRow: tappedRow,
            aroundCharOffset: targetCharOffset,
            windowWidth: windowWidth
        ) else {
            return nil
        }

        let layouts = rowMetrics.map { parseLayout(for: $0, pane: paneBounds) }

        func otherPaneMaxContentEnd(excluding rowIndex: Int) -> Int {
            var maxEnd = 0
            for (idx, layout) in layouts.enumerated() where idx != rowIndex {
                if let layout, layout.hasContent, layout.contentEndVisualCol > maxEnd {
                    maxEnd = layout.contentEndVisualCol
                }
            }
            return maxEnd
        }

        func hasMatchedPrecedingURLWrapColumn(for previous: RowLayout, at rowIndex: Int) -> Bool {
            guard rowIndex > 0,
                  previous.contentVisualWidth >= minimumTUIWrapWidth,
                  isURLContinuationRow(previous),
                  let preceding = layouts[rowIndex - 1],
                  preceding.hasContent,
                  preceding.leftBorder == previous.leftBorder,
                  preceding.leftBorderCol == previous.leftBorderCol,
                  preceding.contentVisualWidth >= minimumTUIWrapWidth,
                  abs(preceding.contentEndVisualCol - previous.contentEndVisualCol) <= 1,
                  endsWithOpenURLOrContinuation(preceding) else {
                return false
            }
            let precedingLastChar = preceding.chars[preceding.contentEndCharIndex - 1]
            return !isHardDelimiter(precedingLastChar) && !sentenceStopChars.contains(precedingLastChar)
        }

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
            if let prevLayout = layouts[prev],
               let currentLayout = layouts[startRow],
               canLinkTUIContinuation(
                previous: prevLayout,
                next: currentLayout,
                windowWidth: windowWidth,
                otherRowsMaxContentEndVisualCol: otherPaneMaxContentEnd(excluding: prev),
                hasMatchedURLProseWrapColumn: hasMatchedPrecedingURLWrapColumn(for: prevLayout, at: prev)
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
            } else if let currentLayout = layouts[endRow],
                      let nextLayout = layouts[next],
                      canLinkTUIContinuation(
                        previous: currentLayout,
                        next: nextLayout,
                        windowWidth: windowWidth,
                        otherRowsMaxContentEndVisualCol: otherPaneMaxContentEnd(excluding: endRow),
                        hasMatchedURLProseWrapColumn: hasMatchedPrecedingURLWrapColumn(for: currentLayout, at: endRow)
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
            let metrics = rowMetrics[rowIndex]
            let isTUIContinuation = tuiJoinedBefore.contains(rowIndex)
            let isFollowedByTUIContinuation = tuiJoinedBefore.contains(rowIndex + 1)

            let sliceStart: Int
            let sliceEnd: Int
            if isTUIContinuation, let layout = layouts[rowIndex] {
                sliceStart = layout.contentStartCharIndex
                sliceEnd = (isFollowedByTUIContinuation || layout.rightBorder != nil)
                    ? layout.contentEndCharIndex
                    : layout.paneEndCharIndex
            } else if isFollowedByTUIContinuation, let layout = layouts[rowIndex] {
                sliceStart = rows[rowIndex].isWrappedFromPrevious ? 0 : layout.paneStartCharIndex
                sliceEnd = layout.contentEndCharIndex
            } else {
                sliceStart = 0
                sliceEnd = metrics.chars.count
            }

            guard sliceStart < sliceEnd else { continue }

            for offset in sliceStart..<sliceEnd {
                if rowIndex == tappedRow && offset == targetCharOffset {
                    tappedOffsetInStitched = stitched.count
                }
                stitched.append(StitchedChar(char: metrics.chars[offset], row: rowIndex, offsetInRow: offset))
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
            let colCount = rows[neighbor].visualColumnCount
            for col in 0..<colCount {
                if rows[neighbor].osc8Link(at: col) == url {
                    return true
                }
            }
        }
        return false
    }

    private static func isFarRightEdgeScrollbarColumn(
        _ col: Int,
        in allRows: [RowVisualMetrics],
        windowWidth: Int
    ) -> Bool {
        guard windowWidth >= 4, col >= windowWidth - 2 else {
            return false
        }
        for metrics in allRows {
            for idx in 0..<metrics.chars.count where metrics.charStartCols[idx] > col {
                if !metrics.chars[idx].isWhitespace {
                    return false
                }
            }
        }
        return true
    }

    private static func detectPaneBounds(
        in rowMetrics: [RowVisualMetrics],
        tappedRow: Int,
        aroundCharOffset targetCharOffset: Int,
        windowWidth: Int
    ) -> PaneBounds? {
        let metrics = rowMetrics[tappedRow]
        guard metrics.chars.indices.contains(targetCharOffset) else {
            return nil
        }
        let tappedChar = metrics.chars[targetCharOffset]
        if verticalBorderChars.contains(tappedChar) {
            return nil
        }
        if verticalScrollbarChars.contains(tappedChar),
           isFarRightEdgeScrollbarColumn(
            metrics.charStartCols[targetCharOffset],
            in: rowMetrics,
            windowWidth: windowWidth
           ) {
            return nil
        }

        var leftBorder: Character?
        var leftBorderCol: Int?
        var leftIdx = targetCharOffset - 1
        while leftIdx >= 0 {
            if verticalBorderChars.contains(metrics.chars[leftIdx]) {
                leftBorder = metrics.chars[leftIdx]
                leftBorderCol = metrics.charStartCols[leftIdx]
                break
            }
            leftIdx -= 1
        }

        var rightBorder: Character?
        var rightBorderCol: Int?
        var isOptionalRightEdgeBorder = false
        var rightIdx = targetCharOffset + 1
        while rightIdx < metrics.chars.count {
            let candidateChar = metrics.chars[rightIdx]
            let candidateCol = metrics.charStartCols[rightIdx]
            if verticalBorderChars.contains(candidateChar) {
                rightBorder = candidateChar
                rightBorderCol = candidateCol
                if verticalScrollbarChars.contains(candidateChar),
                   isFarRightEdgeScrollbarColumn(candidateCol, in: rowMetrics, windowWidth: windowWidth) {
                    isOptionalRightEdgeBorder = true
                }
                break
            }
            if verticalScrollbarChars.contains(candidateChar),
               isFarRightEdgeScrollbarColumn(candidateCol, in: rowMetrics, windowWidth: windowWidth) {
                rightBorder = candidateChar
                rightBorderCol = candidateCol
                isOptionalRightEdgeBorder = true
                break
            }
            rightIdx += 1
        }

        // If the tapped row has a blank scrollbar slot at the far-right edge while a nearby
        // row shows a `herdr` scrollbar glyph (`▕`/`▐`/`│`/`┃`), recognize the shared optional right gutter.
        if rightBorder == nil, windowWidth >= 4 {
            let minRow = max(0, tappedRow - 6)
            let maxRow = min(rowMetrics.count - 1, tappedRow + 6)
            let minCandidateCol = max(windowWidth - 2, (leftBorderCol ?? -1) + 1)

            outer: for neighborRow in minRow...maxRow where neighborRow != tappedRow {
                let neighbor = rowMetrics[neighborRow]
                for idx in stride(from: neighbor.chars.count - 1, through: 0, by: -1) {
                    let col = neighbor.charStartCols[idx]
                    guard col >= minCandidateCol else { break }
                    let ch = neighbor.chars[idx]
                    guard verticalScrollbarChars.contains(ch),
                          isFarRightEdgeScrollbarColumn(col, in: rowMetrics, windowWidth: windowWidth) else {
                        continue
                    }
                    if let tappedIdx = metrics.characterIndex(atVisualColumn: col),
                       !metrics.chars[tappedIdx].isWhitespace {
                        continue
                    }
                    rightBorder = ch
                    rightBorderCol = col
                    isOptionalRightEdgeBorder = true
                    break outer
                }
            }
        }

        return PaneBounds(
            leftBorder: leftBorder,
            leftBorderCol: leftBorderCol,
            rightBorder: rightBorder,
            rightBorderCol: rightBorderCol,
            isOptionalRightEdgeBorder: isOptionalRightEdgeBorder
        )
    }

    private static func parseLayout(
        for metrics: RowVisualMetrics,
        pane: PaneBounds
    ) -> RowLayout? {
        let chars = metrics.chars

        let paneStartCharIndex: Int
        let paneStartVisualCol: Int
        if let expectedLeftBorder = pane.leftBorder,
           let expectedLeftCol = pane.leftBorderCol {
            guard let leftIdx = metrics.characterIndex(atVisualColumn: expectedLeftCol),
                  chars[leftIdx] == expectedLeftBorder,
                  metrics.charStartCols[leftIdx] == expectedLeftCol else {
                return nil
            }
            paneStartCharIndex = leftIdx + 1
            paneStartVisualCol = metrics.charEndCols[leftIdx]
        } else {
            paneStartCharIndex = 0
            paneStartVisualCol = 0
        }

        let paneEndCharIndex: Int
        let paneEndVisualCol: Int
        var resolvedRightBorder: Character? = pane.rightBorder
        var resolvedRightBorderCol: Int? = pane.rightBorderCol

        if let expectedRightBorder = pane.rightBorder,
           let expectedRightCol = pane.rightBorderCol {
            if pane.isOptionalRightEdgeBorder {
                if let rightIdx = metrics.characterIndex(atVisualColumn: expectedRightCol),
                   rightIdx >= paneStartCharIndex {
                    let ch = chars[rightIdx]
                    if verticalScrollbarChars.contains(ch),
                       metrics.charStartCols[rightIdx] == expectedRightCol {
                        paneEndCharIndex = rightIdx
                        paneEndVisualCol = expectedRightCol
                        resolvedRightBorder = ch
                        resolvedRightBorderCol = expectedRightCol
                    } else if ch == " " {
                        paneEndCharIndex = rightIdx
                        paneEndVisualCol = expectedRightCol
                        resolvedRightBorder = nil
                        resolvedRightBorderCol = expectedRightCol
                    } else {
                        paneEndCharIndex = chars.count
                        paneEndVisualCol = metrics.visualColumnCount
                        resolvedRightBorder = nil
                        resolvedRightBorderCol = nil
                    }
                } else {
                    paneEndCharIndex = chars.count
                    paneEndVisualCol = metrics.visualColumnCount
                    resolvedRightBorder = nil
                    resolvedRightBorderCol = expectedRightCol
                }
            } else {
                guard let rightIdx = metrics.characterIndex(atVisualColumn: expectedRightCol),
                      chars[rightIdx] == expectedRightBorder,
                      metrics.charStartCols[rightIdx] == expectedRightCol,
                      rightIdx >= paneStartCharIndex else {
                    return nil
                }
                paneEndCharIndex = rightIdx
                paneEndVisualCol = expectedRightCol
            }
        } else {
            paneEndCharIndex = chars.count
            paneEndVisualCol = metrics.visualColumnCount
        }

        for idx in paneStartCharIndex..<paneEndCharIndex {
            if verticalBorderChars.contains(chars[idx]) {
                return nil
            }
        }

        var contentStart = paneStartCharIndex
        while contentStart < paneEndCharIndex && chars[contentStart] == " " {
            contentStart += 1
        }

        var contentEnd = paneEndCharIndex
        while contentEnd > contentStart && chars[contentEnd - 1] == " " {
            contentEnd -= 1
        }

        let leftIndentVisualCols: Int
        let contentEndVisualCol: Int
        let listBodyStartVisualCol: Int?
        if contentStart < contentEnd {
            leftIndentVisualCols = metrics.charStartCols[contentStart] - paneStartVisualCol
            contentEndVisualCol = metrics.charEndCols[contentEnd - 1]
            listBodyStartVisualCol = detectListBodyStartVisualCol(
                metrics: metrics,
                contentStart: contentStart,
                contentEnd: contentEnd,
                paneStartVisualCol: paneStartVisualCol
            )
        } else {
            leftIndentVisualCols = 0
            contentEndVisualCol = paneStartVisualCol
            listBodyStartVisualCol = nil
        }

        return RowLayout(
            chars: chars,
            paneStartCharIndex: paneStartCharIndex,
            paneEndCharIndex: paneEndCharIndex,
            paneStartVisualCol: paneStartVisualCol,
            paneEndVisualCol: paneEndVisualCol,
            leftBorder: pane.leftBorder,
            leftBorderCol: pane.leftBorderCol,
            leftIndentVisualCols: leftIndentVisualCols,
            listBodyStartVisualCol: listBodyStartVisualCol,
            contentStartCharIndex: contentStart,
            contentEndCharIndex: contentEnd,
            contentEndVisualCol: contentEndVisualCol,
            rightBorder: resolvedRightBorder,
            rightBorderCol: resolvedRightBorderCol
        )
    }

    private static func detectListBodyStartVisualCol(
        metrics: RowVisualMetrics,
        contentStart: Int,
        contentEnd: Int,
        paneStartVisualCol: Int
    ) -> Int? {
        let chars = metrics.chars
        guard contentStart < contentEnd else { return nil }
        let first = chars[contentStart]

        // Unordered bullet markers: `- `, `* `, `+ `, `• `, `▸ `, etc.
        if first == "-" || first == "*" || first == "+" || bulletLeadingChars.contains(first) {
            var idx = contentStart + 1
            guard idx < contentEnd, chars[idx] == " " else { return nil }
            while idx < contentEnd && chars[idx] == " " {
                idx += 1
            }
            guard idx < contentEnd else { return nil }
            return metrics.charStartCols[idx] - paneStartVisualCol
        }

        // Ordered list markers: `1. `, `2) `, `12. `
        if first.isASCII && first.isNumber {
            var idx = contentStart
            var digitCount = 0
            while idx < contentEnd && digitCount < 3 && chars[idx].isASCII && chars[idx].isNumber {
                idx += 1
                digitCount += 1
            }
            guard digitCount > 0, idx < contentEnd, (chars[idx] == "." || chars[idx] == ")") else {
                return nil
            }
            idx += 1
            guard idx < contentEnd, chars[idx] == " " else { return nil }
            while idx < contentEnd && chars[idx] == " " {
                idx += 1
            }
            guard idx < contentEnd else { return nil }
            return metrics.charStartCols[idx] - paneStartVisualCol
        }

        return nil
    }

    private static func canLinkTUIContinuation(
        previous: RowLayout,
        next: RowLayout,
        windowWidth: Int,
        otherRowsMaxContentEndVisualCol: Int,
        hasMatchedURLProseWrapColumn: Bool
    ) -> Bool {
        guard previous.hasContent, next.hasContent else {
            return false
        }

        // 1. Consistent left frame: same optional left border at the same visual column and either
        //    identical left indent, a hanging indent matching a bullet/numbered list body column,
        //    or a bounded markdown-list TUI indent delta when `previous` ends with an open URL.
        guard previous.leftBorder == next.leftBorder,
              previous.leftBorderCol == next.leftBorderCol else {
            return false
        }
        let nextLeadingToken = leadingToken(in: next)
        let sameIndent = previous.leftIndentVisualCols == next.leftIndentVisualCols
        let matchesListHangingIndent = previous.listBodyStartVisualCol == next.leftIndentVisualCols
        let matchesBoundedTUIIndentDelta: Bool
        if sameIndent || matchesListHangingIndent {
            matchesBoundedTUIIndentDelta = false
        } else {
            let indentDelta = abs(previous.leftIndentVisualCols - next.leftIndentVisualCols)
            let isDedentToOuterMargin = next.leftIndentVisualCols < previous.leftIndentVisualCols
            let isHangingURLContinuation = next.leftIndentVisualCols > previous.leftIndentVisualCols
                && hasStrongURLContinuationSyntax(nextLeadingToken)
            matchesBoundedTUIIndentDelta = indentDelta <= 6
                && next.leftIndentVisualCols <= 8
                && endsWithOpenURLOrContinuation(previous)
                && (isDedentToOuterMargin || isHangingURLContinuation)
        }
        guard sameIndent || matchesListHangingIndent || matchesBoundedTUIIndentDelta else {
            return false
        }

        // 2. Previous row must end with an open URL-compatible character (never sentence punctuation
        //    or hard delimiters like quotes/brackets). A trailing `?` only continues into a query
        //    parameter token (`key=value`), not a new sentence after a question mark.
        let prevLastChar = previous.chars[previous.contentEndCharIndex - 1]
        guard !isHardDelimiter(prevLastChar),
              !sentenceStopChars.contains(prevLastChar) else {
            return false
        }

        if prevLastChar == "?" {
            guard nextLeadingToken.contains("=") else {
                return false
            }
        }

        // 3. Next row must begin immediately at contentStart with valid URL continuation characters,
        //    NOT a new URL scheme (`http://`/`https://`), bullet/list marker, divider, or delimiter.
        let nextFirstChar = next.chars[next.contentStartCharIndex]
        guard !isHardDelimiter(nextFirstChar),
              !bulletLeadingChars.contains(nextFirstChar),
              isValidURLContinuationStart(nextFirstChar) else {
            return false
        }

        // Reject markdown/list bullets (`- item`, `* item`, `+ item`), numbered lists (`2. item`),
        // shell prompts (`$ cmd`, `% cmd`), and horizontal rule dividers (`---`, `===`).
        if isLikelyNewListOrStructuralLine(next) {
            return false
        }

        // Do not join two separate stacked URLs.
        if matchWebSchemePrefix(in: next.chars, at: next.contentStartCharIndex) != nil {
            return false
        }

        // 4. Right wrap-edge geometry:
        //    - Tight edge: within 2-4 cols of box border or viewport edge (always allowed).
        //    - Prose-margin mid-URL wrap: when a TUI (`agy`, `herdr`, markdown prose) wraps inside
        //      a narrower prose column leaving a wider right margin, allow stitching if `previous`
        //      ends in an active open URL token (or single-token URL continuation) with substantial
        //      content width and either `next`'s leading token has URL continuation structure or
        //      `previous` reaches the pane's prose right margin.
        let rightEdge: Int
        let hasMatchedRightBorderCol = previous.rightBorderCol != nil
            && previous.rightBorderCol == next.rightBorderCol
            && (previous.rightBorder == next.rightBorder
                || previous.rightBorder == nil
                || next.rightBorder == nil
                || (previous.rightBorder.map(verticalScrollbarChars.contains) == true
                    && next.rightBorder.map(verticalScrollbarChars.contains) == true))

        if hasMatchedRightBorderCol, let borderCol = previous.rightBorderCol {
            rightEdge = borderCol
        } else {
            rightEdge = max(previous.paneEndVisualCol, windowWidth)
            guard rightEdge >= minimumTUIWrapWidth else {
                return false
            }
        }

        let trailingGap = rightEdge - previous.contentEndVisualCol
        guard trailingGap >= 0 else {
            return false
        }

        let tightEdgeTolerance = min(4, max(2, previous.leftIndentVisualCols + 1))
        if trailingGap <= tightEdgeTolerance {
            return true
        }

        // Wider right-side prose margin: strictly require an open URL token on `previous` and
        // sufficient content width so short standalone URLs never splice onto unrelated prose.
        guard endsWithOpenURLOrContinuation(previous),
              previous.contentVisualWidth >= minimumTUIWrapWidth else {
            return false
        }

        let proseMarginLimit = max(16, previous.paneVisualWidth / 3)
        let hasURLStructure = hasURLContinuationSignal(nextLeadingToken)
        let isNextFullContinuationToken = nextLeadingToken.count == (next.contentEndCharIndex - next.contentStartCharIndex)
            && next.contentVisualWidth >= minimumTUIWrapWidth
        let reachedConfirmedProseMargin = (otherRowsMaxContentEndVisualCol >= minimumTUIWrapWidth
            && previous.contentEndVisualCol >= otherRowsMaxContentEndVisualCol - 2
            && previous.contentEndVisualCol <= otherRowsMaxContentEndVisualCol + 4)
            || hasMatchedURLProseWrapColumn

        if trailingGap <= proseMarginLimit {
            return hasURLStructure || isNextFullContinuationToken || reachedConfirmedProseMargin
        }

        // Wide/landscape viewport with a fixed-width TUI prose column (e.g. 60-col prose in 100-col pane).
        guard previous.contentVisualWidth >= 36 else {
            return false
        }
        let matchesColumnWrapWidth = abs(next.contentEndVisualCol - previous.contentEndVisualCol) <= 4
        return hasURLStructure || (isNextFullContinuationToken && matchesColumnWrapWidth) || hasMatchedURLProseWrapColumn
    }

    private static func leadingToken(in layout: RowLayout) -> ArraySlice<Character> {
        var tokenEnd = layout.contentStartCharIndex
        while tokenEnd < layout.contentEndCharIndex && !isHardDelimiter(layout.chars[tokenEnd]) {
            tokenEnd += 1
        }
        return layout.chars[layout.contentStartCharIndex..<tokenEnd]
    }

    private static func endsWithOpenURLOrContinuation(_ layout: RowLayout) -> Bool {
        var tokenStart = layout.contentEndCharIndex
        while tokenStart > layout.contentStartCharIndex && !isHardDelimiter(layout.chars[tokenStart - 1]) {
            tokenStart -= 1
        }

        var schemeCheckStart = tokenStart
        while schemeCheckStart < layout.contentEndCharIndex {
            let ch = layout.chars[schemeCheckStart]
            if ch == "(" || ch == "[" || ch == "{" {
                schemeCheckStart += 1
            } else {
                break
            }
        }

        if matchWebSchemePrefix(in: layout.chars, at: schemeCheckStart) != nil {
            return true
        }

        // Middle continuation row of a 3+ line wrapped URL: entire trimmed content is a single
        // unbroken URL-compatible token with no internal whitespace or hard delimiters.
        if tokenStart == layout.contentStartCharIndex {
            return layout.chars[layout.contentStartCharIndex..<layout.contentEndCharIndex]
                .allSatisfy(isValidURLContinuationStart)
        }

        return false
    }

    private static func isURLContinuationRow(_ layout: RowLayout) -> Bool {
        guard layout.hasContent, !isLikelyNewListOrStructuralLine(layout) else {
            return false
        }

        var schemeCheckStart = layout.contentStartCharIndex
        while schemeCheckStart < layout.contentEndCharIndex {
            let ch = layout.chars[schemeCheckStart]
            if ch == "(" || ch == "[" || ch == "{" {
                schemeCheckStart += 1
            } else {
                break
            }
        }
        guard matchWebSchemePrefix(in: layout.chars, at: schemeCheckStart) == nil else {
            return false
        }

        return layout.chars[layout.contentStartCharIndex..<layout.contentEndCharIndex]
            .allSatisfy(isValidURLContinuationStart)
    }

    /// Strict URL structural punctuation (`/` `?` `=` `&` `#` `%`) used to distinguish a hanging
    /// URL path/query continuation from an unrelated more-indented plain-text child line.
    private static func hasStrongURLContinuationSyntax(_ token: ArraySlice<Character>) -> Bool {
        token.contains { ch in
            switch ch {
            case "/", "?", "=", "&", "#", "%":
                return true
            default:
                return false
            }
        }
    }

    private static func hasURLContinuationSignal(_ token: ArraySlice<Character>) -> Bool {
        guard !token.isEmpty else { return false }
        let chars = Array(token)
        for (idx, ch) in chars.enumerated() {
            switch ch {
            case "/", "?", "=", "&", "#", "%", "_", ":":
                return true
            case ".":
                // File extension or domain segment (e.g. `tector.swift`, `ts.net`) rather than trailing period.
                if idx + 1 < chars.count, chars[idx + 1].isLetter || chars[idx + 1].isNumber {
                    return true
                }
            case "-":
                if idx > 0, idx + 1 < chars.count,
                   (chars[idx - 1].isLetter || chars[idx - 1].isNumber),
                   (chars[idx + 1].isLetter || chars[idx + 1].isNumber) {
                    return true
                }
            default:
                break
            }
        }
        return false
    }

    private static func isLikelyNewListOrStructuralLine(_ layout: RowLayout) -> Bool {
        let chars = layout.chars
        let start = layout.contentStartCharIndex
        let end = layout.contentEndCharIndex
        guard start < end else { return true }
        let first = chars[start]

        // Markdown bullets or shell prompts followed by whitespace (`- `, `* `, `+ `, `$ `, `% `).
        if (first == "-" || first == "*" || first == "+" || first == "$" || first == "%"),
           start + 1 < end,
           chars[start + 1].isWhitespace {
            return true
        }

        // Numbered list item (`1. `, `2) `).
        if first.isASCII && first.isNumber {
            var idx = start
            var digits = 0
            while idx < end && digits < 3 && chars[idx].isASCII && chars[idx].isNumber {
                idx += 1
                digits += 1
            }
            if digits > 0, idx + 1 < end,
               (chars[idx] == "." || chars[idx] == ")"),
               chars[idx + 1].isWhitespace {
                return true
            }
        }

        // Horizontal rules / separators (`---`, `===`, `***`, `___`).
        if end - start >= 3,
           (first == "-" || first == "=" || first == "*" || first == "_"),
           chars[start..<min(end, start + 3)].allSatisfy({ $0 == first }) {
            return true
        }

        return false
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
        if ch.isWhitespace || ch.isNewline || verticalBorderChars.contains(ch) || verticalScrollbarChars.contains(ch) {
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
