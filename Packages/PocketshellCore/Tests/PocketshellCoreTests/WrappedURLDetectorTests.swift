import Foundation
import PocketshellCore
import XCTest

final class WrappedURLDetectorTests: XCTestCase {
    func testSingleLineHTTPSURL() {
        let rows = [
            TerminalRowSnapshot(
                text: "Visit https://github.com/migueldeicaza/SwiftTerm for details",
                isWrappedFromPrevious: false
            )
        ]

        let match = WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(match?.url.absoluteString, "https://github.com/migueldeicaza/SwiftTerm")
        XCTAssertEqual(match?.source, .wrappedText)
    }

    func testTwoLineWrappedURLTappedOnBothLines() {
        let rows = [
            TerminalRowSnapshot(
                text: "Open https://example.com/very/long/path/",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "segment-two/item?foo=bar&baz=1 now",
                isWrappedFromPrevious: true
            )
        ]

        let expected = "https://example.com/very/long/path/segment-two/item?foo=bar&baz=1"

        let matchLine1 = WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 10)
        XCTAssertEqual(matchLine1?.url.absoluteString, expected)
        XCTAssertEqual(matchLine1?.source, .wrappedText)

        let matchLine2 = WrappedURLDetector.detectURL(in: rows, tappedRow: 1, tappedColumn: 5)
        XCTAssertEqual(matchLine2?.url.absoluteString, expected)
        XCTAssertEqual(matchLine2?.source, .wrappedText)
    }

    func testThreeLineWrappedURLTappedOnLine1Line2AndLine3() {
        let rows = [
            TerminalRowSnapshot(text: "Link: https://tailscale.com/api/v2/auth/", isWrappedFromPrevious: false),
            TerminalRowSnapshot(text: "callback/session-0123456789abcdef012345/", isWrappedFromPrevious: true),
            TerminalRowSnapshot(text: "complete?token=xyz987&mode=mobile done.", isWrappedFromPrevious: true)
        ]

        let expected = "https://tailscale.com/api/v2/auth/callback/session-0123456789abcdef012345/complete?token=xyz987&mode=mobile"

        let tapLine1 = WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 15)
        let tapLine2 = WrappedURLDetector.detectURL(in: rows, tappedRow: 1, tappedColumn: 20)
        let tapLine3 = WrappedURLDetector.detectURL(in: rows, tappedRow: 2, tappedColumn: 10)

        XCTAssertEqual(tapLine1?.url.absoluteString, expected)
        XCTAssertEqual(tapLine2?.url.absoluteString, expected)
        XCTAssertEqual(tapLine3?.url.absoluteString, expected)
    }

    func testTrailingPunctuationStrippingAndBalancedParens() {
        let punctuated = [
            TerminalRowSnapshot(
                text: "Check (https://example.com/docs/guide), [https://example.org/a]. <http://test.local/path>;",
                isWrappedFromPrevious: false
            )
        ]

        let match1 = WrappedURLDetector.detectURL(in: punctuated, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(match1?.url.absoluteString, "https://example.com/docs/guide")

        let match2 = WrappedURLDetector.detectURL(in: punctuated, tappedRow: 0, tappedColumn: 46)
        XCTAssertEqual(match2?.url.absoluteString, "https://example.org/a")

        let match3 = WrappedURLDetector.detectURL(in: punctuated, tappedRow: 0, tappedColumn: 70)
        XCTAssertEqual(match3?.url.absoluteString, "http://test.local/path")

        let balanced = [
            TerminalRowSnapshot(
                text: "See (https://en.wikipedia.org/wiki/Swift_(programming_language)).",
                isWrappedFromPrevious: false
            )
        ]
        let balancedMatch = WrappedURLDetector.detectURL(in: balanced, tappedRow: 0, tappedColumn: 20)
        XCTAssertEqual(
            balancedMatch?.url.absoluteString,
            "https://en.wikipedia.org/wiki/Swift_(programming_language)"
        )
    }

    func testNonURLTapReturnsNil() {
        let rows = [
            TerminalRowSnapshot(
                text: "hello world https://example.com/ok trailing text",
                isWrappedFromPrevious: false
            )
        ]

        XCTAssertNil(WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 2))
        XCTAssertNil(WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 40))
        XCTAssertNil(WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 200))
        XCTAssertNil(WrappedURLDetector.detectURL(in: rows, tappedRow: 5, tappedColumn: 0))
    }

    func testOSC8HyperlinkTakesPriorityOverUnderlyingText() throws {
        let osc8Target = try XCTUnwrap(URL(string: "https://pocketshell.dev/osc8-target"))
        let rows = [
            TerminalRowSnapshot(
                text: "Click https://visible-fallback.example/here",
                isWrappedFromPrevious: false,
                osc8LinkAt: { col in
                    (col >= 0 && col < 20) ? osc8Target : nil
                }
            )
        ]

        let match = WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 8)
        XCTAssertEqual(match?.url, osc8Target)
        XCTAssertEqual(match?.source, .osc8)

        let parsedPayload = WrappedURLDetector.parseOSC8Payload("id=abc:foo=bar;https://pocketshell.dev/docs")
        XCTAssertEqual(parsedPayload?.absoluteString, "https://pocketshell.dev/docs")
    }

    func testNonHTTPSchemesAreRejected() throws {
        let textRows = [
            TerminalRowSnapshot(
                text: "ftp://files.example.com/a file:///etc/passwd javascript:alert(1) ssh://windows-20",
                isWrappedFromPrevious: false
            )
        ]

        XCTAssertNil(WrappedURLDetector.detectURL(in: textRows, tappedRow: 0, tappedColumn: 5))
        XCTAssertNil(WrappedURLDetector.detectURL(in: textRows, tappedRow: 0, tappedColumn: 30))
        XCTAssertNil(WrappedURLDetector.detectURL(in: textRows, tappedRow: 0, tappedColumn: 50))
        XCTAssertNil(WrappedURLDetector.detectURL(in: textRows, tappedRow: 0, tappedColumn: 70))

        let badOSC8 = try XCTUnwrap(URL(string: "javascript:alert(1)"))
        let osc8Rows = [
            TerminalRowSnapshot(
                text: "https://example.com/looks-safe",
                isWrappedFromPrevious: false,
                osc8Links: [5: badOSC8]
            )
        ]
        XCTAssertNil(WrappedURLDetector.detectURL(in: osc8Rows, tappedRow: 0, tappedColumn: 5))
        XCTAssertNil(WrappedURLDetector.parseOSC8Payload("id=1;file:///etc/passwd"))
    }

    func testNonWrappedAdjacentLinesDoNotJoin() {
        let rows = [
            TerminalRowSnapshot(text: "https://example.com/first", isWrappedFromPrevious: false),
            TerminalRowSnapshot(text: "/not-part-of-first", isWrappedFromPrevious: false)
        ]

        let line1 = WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 10)
        XCTAssertEqual(line1?.url.absoluteString, "https://example.com/first")
        XCTAssertNil(WrappedURLDetector.detectURL(in: rows, tappedRow: 1, tappedColumn: 3))
    }

    func testOSC8PayloadSemicolonParsingHandlesDirectURLsAndParamsSafely() {
        XCTAssertEqual(
            WrappedURLDetector.parseOSC8Payload("https://example.com/app;jsessionid=123")?.absoluteString,
            "https://example.com/app;jsessionid=123"
        )
        XCTAssertEqual(
            WrappedURLDetector.parseOSC8Payload("https://trusted.example/page;https://evil.example/phish")?.absoluteString,
            "https://trusted.example/page;https://evil.example/phish"
        )
        XCTAssertEqual(
            WrappedURLDetector.parseOSC8Payload("id=abc:foo=bar;https://example.com/app;jsessionid=123")?.absoluteString,
            "https://example.com/app;jsessionid=123"
        )
        XCTAssertEqual(
            WrappedURLDetector.parseOSC8Payload(";https://example.com/a;b=1")?.absoluteString,
            "https://example.com/a;b=1"
        )
        XCTAssertNil(WrappedURLDetector.parseOSC8Payload("javascript:alert(1);https://evil.example"))
        XCTAssertNil(WrappedURLDetector.parseOSC8Payload("javascript:a=1;https://evil.example"))
        XCTAssertNil(WrappedURLDetector.parseOSC8Payload("mailto:user@example.com;https://evil.example"))
    }

    func testDisallowedRawOSC8PayloadBlocksWrappedTextFallback() {
        let jsRow = TerminalRowSnapshot(
            text: "https://example.com/looks-safe",
            isWrappedFromPrevious: false,
            osc8Payloads: [5: "id=1;javascript:alert(1)"]
        )
        XCTAssertNil(WrappedURLDetector.detectURL(in: [jsRow], tappedRow: 0, tappedColumn: 5))

        let fileRow = TerminalRowSnapshot(
            text: "https://example.com/looks-safe",
            isWrappedFromPrevious: false,
            osc8Payloads: [5: "file:///etc/passwd"]
        )
        XCTAssertNil(WrappedURLDetector.detectURL(in: [fileRow], tappedRow: 0, tappedColumn: 5))

        // An empty OSC 8 closing payload has no link target and does not block plain text URLs
        let closingRow = TerminalRowSnapshot(
            text: "https://example.com/visible",
            isWrappedFromPrevious: false,
            osc8Payloads: [5: "id=1;"]
        )
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: [closingRow], tappedRow: 0, tappedColumn: 5)?.url.absoluteString,
            "https://example.com/visible"
        )
    }

    func testDoubleWidthCharactersMapVisualColumnsToCharacterOffsets() {
        // 3 wide emojis (2 cols each = 6 cols), 1 space (col 6), then 23-char URL (cols 7...29)
        let line = "🔗✅⚡ https://example.com/abc"
        let widths = [2, 2, 2] + Array(repeating: 1, count: line.count - 3)
        let mapping = TerminalRowSnapshot.columnMapping(forCellWidths: widths)

        let rows = [
            TerminalRowSnapshot(
                text: line,
                isWrappedFromPrevious: false,
                columnToCharacterIndex: mapping
            )
        ]

        // Col 6 is the space before the URL -> must NOT hit the URL
        XCTAssertNil(WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 6))
        // Col 7 is 'h' at start of URL
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 7)?.url.absoluteString,
            "https://example.com/abc"
        )
        // Col 29 is 'c' at end of URL (past `line.count == 27`)
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 29)?.url.absoluteString,
            "https://example.com/abc"
        )
        // Col 30 is past end of row
        XCTAssertNil(WrappedURLDetector.detectURL(in: rows, tappedRow: 0, tappedColumn: 30))

        // Wrapped 2-line URL preceded by 2 double-width CJK characters
        let wrappedRow0 = "中文 https://example.com/long/"
        let wrappedWidths0 = [2, 2] + Array(repeating: 1, count: wrappedRow0.count - 2)
        let wrappedRows = [
            TerminalRowSnapshot(
                text: wrappedRow0,
                isWrappedFromPrevious: false,
                columnToCharacterIndex: TerminalRowSnapshot.columnMapping(forCellWidths: wrappedWidths0)
            ),
            TerminalRowSnapshot(
                text: "segment-two",
                isWrappedFromPrevious: true
            )
        ]

        let expectedWrapped = "https://example.com/long/segment-two"
        XCTAssertNil(WrappedURLDetector.detectURL(in: wrappedRows, tappedRow: 0, tappedColumn: 4))
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: wrappedRows, tappedRow: 0, tappedColumn: 5)?.url.absoluteString,
            expectedWrapped
        )
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: wrappedRows, tappedRow: 1, tappedColumn: 4)?.url.absoluteString,
            expectedWrapped
        )
    }
}
