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
        XCTAssertEqual(match?.isMultiLine, false)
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
        XCTAssertEqual(matchLine1?.isMultiLine, true)

        let matchLine2 = WrappedURLDetector.detectURL(in: rows, tappedRow: 1, tappedColumn: 5)
        XCTAssertEqual(matchLine2?.url.absoluteString, expected)
        XCTAssertEqual(matchLine2?.source, .wrappedText)
        XCTAssertEqual(matchLine2?.isMultiLine, true)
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
                text: "ftp://files.example.com/a file:///etc/passwd javascript:alert(1) ssh://dev-box-01",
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

    // MARK: - TUI-Wrapped Non-Soft-Wrapped URL Reconstruction

    func testTUIWrappedTwoLineIndentedURLFrom46ColViewportTappedOnBothRows() {
        let expected = "https://dev-box.tail-demo-101.ts.net:8443/session/00d428432944c9f3"

        // Case A: Exact live 46-column terminal rows padded with trailing spaces (as SwiftTerm emits).
        let paddedRows = [
            TerminalRowSnapshot(
                text: "  stays live at                               ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  https://dev-box.tail-demo-101.ts.net:8443/se",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ssion/00d428432944c9f3 whenever you're      ",
                isWrappedFromPrevious: false
            )
        ]

        let tapRow1Padded = WrappedURLDetector.detectURL(in: paddedRows, tappedRow: 1, tappedColumn: 14)
        XCTAssertEqual(tapRow1Padded?.url.absoluteString, expected)
        XCTAssertEqual(tapRow1Padded?.source, .wrappedText)
        XCTAssertEqual(tapRow1Padded?.isMultiLine, true)

        let tapRow2Padded = WrappedURLDetector.detectURL(in: paddedRows, tappedRow: 2, tappedColumn: 8)
        XCTAssertEqual(tapRow2Padded?.url.absoluteString, expected)
        XCTAssertEqual(tapRow2Padded?.source, .wrappedText)
        XCTAssertEqual(tapRow2Padded?.isMultiLine, true)

        // Tapping prose after the URL or leading indent spaces must not match.
        XCTAssertNil(WrappedURLDetector.detectURL(in: paddedRows, tappedRow: 2, tappedColumn: 30))
        XCTAssertNil(WrappedURLDetector.detectURL(in: paddedRows, tappedRow: 2, tappedColumn: 0))
        XCTAssertNil(WrappedURLDetector.detectURL(in: paddedRows, tappedRow: 0, tappedColumn: 5))

        // Case B: Unpadded trimmed rows matching the exact same 46-col screenshot layout.
        let unpaddedRows = [
            TerminalRowSnapshot(text: "  stays live at", isWrappedFromPrevious: false),
            TerminalRowSnapshot(text: "  https://dev-box.tail-demo-101.ts.net:8443/se", isWrappedFromPrevious: false),
            TerminalRowSnapshot(text: "  ssion/00d428432944c9f3 whenever you're", isWrappedFromPrevious: false)
        ]

        let tapRow1 = WrappedURLDetector.detectURL(in: unpaddedRows, tappedRow: 1, tappedColumn: 10)
        XCTAssertEqual(tapRow1?.url.absoluteString, expected)
        XCTAssertEqual(tapRow1?.isMultiLine, true)

        let tapRow2 = WrappedURLDetector.detectURL(in: unpaddedRows, tappedRow: 2, tappedColumn: 6)
        XCTAssertEqual(tapRow2?.url.absoluteString, expected)
        XCTAssertEqual(tapRow2?.isMultiLine, true)
    }

    func testTUIWrappedThreeLineIndentedAndBoxBorderedURLTappedOnAllRows() {
        let expected = "https://dev-box.tail-demo-101.ts.net:8443/session/00d428432944c9f3/artifacts/run-987654?tab=logs"

        // 3-line indented TUI URL (all isWrappedFromPrevious = false).
        let indentedRows = [
            TerminalRowSnapshot(text: "  https://dev-box.tail-demo-101.ts.net:8443/se", isWrappedFromPrevious: false),
            TerminalRowSnapshot(text: "  ssion/00d428432944c9f3/artifacts/run-987654?", isWrappedFromPrevious: false),
            TerminalRowSnapshot(text: "  tab=logs ready                              ", isWrappedFromPrevious: false)
        ]

        for (row, col) in [(0, 12), (1, 15), (2, 4)] {
            let match = WrappedURLDetector.detectURL(in: indentedRows, tappedRow: row, tappedColumn: col)
            XCTAssertEqual(match?.url.absoluteString, expected, "Failed tapping indented row \(row)")
            XCTAssertEqual(match?.isMultiLine, true)
        }

        // 3-line box-bordered TUI URL (`│  ...  │`).
        let boxedRows = [
            TerminalRowSnapshot(text: "│  https://dev-box.tail-demo-101.ts.net:8443/se │", isWrappedFromPrevious: false),
            TerminalRowSnapshot(text: "│  ssion/00d428432944c9f3/artifacts/run-987654? │", isWrappedFromPrevious: false),
            TerminalRowSnapshot(text: "│  tab=logs                                     │", isWrappedFromPrevious: false)
        ]

        for (row, col) in [(0, 10), (1, 12), (2, 5)] {
            let match = WrappedURLDetector.detectURL(in: boxedRows, tappedRow: row, tappedColumn: col)
            XCTAssertEqual(match?.url.absoluteString, expected, "Failed tapping boxed row \(row)")
            XCTAssertEqual(match?.isMultiLine, true)
        }
    }

    func testTUIWrappedNegativeCasesDoNotOverStitchSeparateLines() {
        // 1. URL ends well short of the 46-col wrap width -> unrelated indented text on next row MUST NOT join.
        let shortURLRows = [
            TerminalRowSnapshot(
                text: "  stays live at                               ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  https://example.com/short                   ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  whenever you're ready                       ",
                isWrappedFromPrevious: false
            )
        ]
        let shortMatch = WrappedURLDetector.detectURL(in: shortURLRows, tappedRow: 1, tappedColumn: 10)
        XCTAssertEqual(shortMatch?.url.absoluteString, "https://example.com/short")
        XCTAssertEqual(shortMatch?.isMultiLine, false)
        XCTAssertNil(WrappedURLDetector.detectURL(in: shortURLRows, tappedRow: 2, tappedColumn: 5))

        // 2. URL runs to the edge but ends with sentence punctuation (`.`) -> MUST NOT join next line.
        let punctuatedEdgeRows = [
            TerminalRowSnapshot(
                text: "  See https://dev-box.tail-demo-101.ts.net/ok.",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  nextword continues the paragraph            ",
                isWrappedFromPrevious: false
            )
        ]
        let punctuatedMatch = WrappedURLDetector.detectURL(in: punctuatedEdgeRows, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(punctuatedMatch?.url.absoluteString, "https://dev-box.tail-demo-101.ts.net/ok")
        XCTAssertEqual(punctuatedMatch?.isMultiLine, false)
        XCTAssertNil(WrappedURLDetector.detectURL(in: punctuatedEdgeRows, tappedRow: 1, tappedColumn: 4))

        // 3. Two stacked separate URLs on consecutive indented rows -> MUST NOT join into one URL.
        let stackedURLRows = [
            TerminalRowSnapshot(
                text: "  https://dev-box.tail-demo-101.ts.net:8443/aa",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  https://dev-box.tail-demo-101.ts.net:8443/bb",
                isWrappedFromPrevious: false
            )
        ]
        let firstURL = WrappedURLDetector.detectURL(in: stackedURLRows, tappedRow: 0, tappedColumn: 10)
        let secondURL = WrappedURLDetector.detectURL(in: stackedURLRows, tappedRow: 1, tappedColumn: 10)
        XCTAssertEqual(firstURL?.url.absoluteString, "https://dev-box.tail-demo-101.ts.net:8443/aa")
        XCTAssertEqual(firstURL?.isMultiLine, false)
        XCTAssertEqual(secondURL?.url.absoluteString, "https://dev-box.tail-demo-101.ts.net:8443/bb")
        XCTAssertEqual(secondURL?.isMultiLine, false)

        // 4. Mismatched left indent -> MUST NOT join.
        let mismatchedIndentRows = [
            TerminalRowSnapshot(
                text: "  https://dev-box.tail-demo-101.ts.net:8443/se",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "    indented-child-item                       ",
                isWrappedFromPrevious: false
            )
        ]
        let mismatch = WrappedURLDetector.detectURL(in: mismatchedIndentRows, tappedRow: 0, tappedColumn: 10)
        XCTAssertEqual(mismatch?.url.absoluteString, "https://dev-box.tail-demo-101.ts.net:8443/se")
        XCTAssertEqual(mismatch?.isMultiLine, false)
        XCTAssertNil(WrappedURLDetector.detectURL(in: mismatchedIndentRows, tappedRow: 1, tappedColumn: 6))

        // 5. Bullet item on next row -> MUST NOT join.
        let bulletNextRows = [
            TerminalRowSnapshot(
                text: "  https://dev-box.tail-demo-101.ts.net:8443/se",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  - next bullet item                          ",
                isWrappedFromPrevious: false
            )
        ]
        let bulletMatch = WrappedURLDetector.detectURL(in: bulletNextRows, tappedRow: 0, tappedColumn: 10)
        XCTAssertEqual(bulletMatch?.url.absoluteString, "https://dev-box.tail-demo-101.ts.net:8443/se")
        XCTAssertEqual(bulletMatch?.isMultiLine, false)
        XCTAssertNil(WrappedURLDetector.detectURL(in: bulletNextRows, tappedRow: 1, tappedColumn: 5))
    }

    func testSplitPaneTUIWrappedURLStaysScopedToTappedPane() {
        let expectedRight = "https://dev-box.tail-demo-101.ts.net:8443/session/00d428432944c9f3"
        let rightPaneRows = [
            TerminalRowSnapshot(
                text: "  agent-1 │ https://dev-box.tail-demo-101.ts.net:8443/ses",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  agent-2 │ sion/00d428432944c9f3                        ",
                isWrappedFromPrevious: false
            )
        ]

        let tapRightRow0 = WrappedURLDetector.detectURL(in: rightPaneRows, tappedRow: 0, tappedColumn: 20)
        XCTAssertEqual(tapRightRow0?.url.absoluteString, expectedRight)
        XCTAssertEqual(tapRightRow0?.isMultiLine, true)

        let tapRightRow1 = WrappedURLDetector.detectURL(in: rightPaneRows, tappedRow: 1, tappedColumn: 14)
        XCTAssertEqual(tapRightRow1?.url.absoluteString, expectedRight)
        XCTAssertEqual(tapRightRow1?.isMultiLine, true)

        XCTAssertNil(WrappedURLDetector.detectURL(in: rightPaneRows, tappedRow: 0, tappedColumn: 4))
        XCTAssertNil(WrappedURLDetector.detectURL(in: rightPaneRows, tappedRow: 1, tappedColumn: 4))
        XCTAssertNil(WrappedURLDetector.detectURL(in: rightPaneRows, tappedRow: 0, tappedColumn: 10))

        let expectedLeft = "https://dev-box.tail-demo-101.ts.net/session/abc123"
        let leftPaneRows = [
            TerminalRowSnapshot(
                text: "https://dev-box.tail-demo-101.ts.net/se│ right pane      ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "ssion/abc123                           │ more right      ",
                isWrappedFromPrevious: false
            )
        ]

        let tapLeftRow0 = WrappedURLDetector.detectURL(in: leftPaneRows, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(tapLeftRow0?.url.absoluteString, expectedLeft)
        XCTAssertEqual(tapLeftRow0?.isMultiLine, true)

        let tapLeftRow1 = WrappedURLDetector.detectURL(in: leftPaneRows, tappedRow: 1, tappedColumn: 5)
        XCTAssertEqual(tapLeftRow1?.url.absoluteString, expectedLeft)
        XCTAssertEqual(tapLeftRow1?.isMultiLine, true)

        XCTAssertNil(WrappedURLDetector.detectURL(in: leftPaneRows, tappedRow: 0, tappedColumn: 44))

        let expectedMiddle = "https://dev-box.tail-demo-101.ts.net/session/middle99"
        let threePaneRows = [
            TerminalRowSnapshot(
                text: "left │ https://dev-box.tail-demo-101.ts.net/se │ right",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "pane │ ssion/middle99                          │ panel",
                isWrappedFromPrevious: false
            )
        ]

        let tapMidRow0 = WrappedURLDetector.detectURL(in: threePaneRows, tappedRow: 0, tappedColumn: 15)
        XCTAssertEqual(tapMidRow0?.url.absoluteString, expectedMiddle)
        XCTAssertEqual(tapMidRow0?.isMultiLine, true)

        let tapMidRow1 = WrappedURLDetector.detectURL(in: threePaneRows, tappedRow: 1, tappedColumn: 10)
        XCTAssertEqual(tapMidRow1?.url.absoluteString, expectedMiddle)
        XCTAssertEqual(tapMidRow1?.isMultiLine, true)

        let splitBelowRows = [
            TerminalRowSnapshot(
                text: "  https://dev-box.tail-demo-101.ts.net:8443/se",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  agent-2 │ sion/00d428432944c9f3             ",
                isWrappedFromPrevious: false
            )
        ]
        let noCrossStitch = WrappedURLDetector.detectURL(in: splitBelowRows, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(noCrossStitch?.url.absoluteString, "https://dev-box.tail-demo-101.ts.net:8443/se")
        XCTAssertEqual(noCrossStitch?.isMultiLine, false)
    }

    func testWideCharactersPreserveVisualColumnAlignmentInTUIWrapAndMultiLineOSC8() throws {
        let row0Text = "│ 🔗 https://dev-box.tail-demo-101.ts.net/se │"
        let row0Widths = row0Text.map { $0 == "🔗" ? 2 : 1 }
        let row1Text = "│ ssion/00d428432944c9f3                     │"
        let row1Widths = Array(repeating: 1, count: row1Text.count)

        let boxedWideRows = [
            TerminalRowSnapshot(
                text: row0Text,
                isWrappedFromPrevious: false,
                columnToCharacterIndex: TerminalRowSnapshot.columnMapping(forCellWidths: row0Widths)
            ),
            TerminalRowSnapshot(
                text: row1Text,
                isWrappedFromPrevious: false,
                columnToCharacterIndex: TerminalRowSnapshot.columnMapping(forCellWidths: row1Widths)
            )
        ]

        let expected = "https://dev-box.tail-demo-101.ts.net/session/00d428432944c9f3"
        let tapRow0 = WrappedURLDetector.detectURL(in: boxedWideRows, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(tapRow0?.url.absoluteString, expected)
        XCTAssertEqual(tapRow0?.isMultiLine, true)

        let tapRow1 = WrappedURLDetector.detectURL(in: boxedWideRows, tappedRow: 1, tappedColumn: 6)
        XCTAssertEqual(tapRow1?.url.absoluteString, expected)
        XCTAssertEqual(tapRow1?.isMultiLine, true)

        let splitRow0Text = "  🤖 bot │ https://dev-box.tail-demo-101.ts.net:8443/ses"
        let splitRow0Widths = splitRow0Text.map { $0 == "🤖" ? 2 : 1 }
        let splitRow1Text = "  agent2 │ sion/00d428432944c9f3                        "
        let splitRow1Widths = Array(repeating: 1, count: splitRow1Text.count)

        let wideSplitRows = [
            TerminalRowSnapshot(
                text: splitRow0Text,
                isWrappedFromPrevious: false,
                columnToCharacterIndex: TerminalRowSnapshot.columnMapping(forCellWidths: splitRow0Widths)
            ),
            TerminalRowSnapshot(
                text: splitRow1Text,
                isWrappedFromPrevious: false,
                columnToCharacterIndex: TerminalRowSnapshot.columnMapping(forCellWidths: splitRow1Widths)
            )
        ]
        let expectedSplit = "https://dev-box.tail-demo-101.ts.net:8443/session/00d428432944c9f3"
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: wideSplitRows, tappedRow: 0, tappedColumn: 20)?.url.absoluteString,
            expectedSplit
        )
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: wideSplitRows, tappedRow: 1, tappedColumn: 14)?.url.absoluteString,
            expectedSplit
        )

        let osc8Target = try XCTUnwrap(URL(string: "https://pocketshell.dev/wide-osc8"))
        let osc8Row0Text = "🔗🔗🔗🔗🔗🔗🔗🔗 link"
        let osc8Row0Widths = osc8Row0Text.map { $0 == "🔗" ? 2 : 1 }
        let osc8Row1Text = "🔗🔗🔗🔗🔗🔗🔗🔗 more"
        let osc8Row1Widths = osc8Row1Text.map { $0 == "🔗" ? 2 : 1 }
        let osc8Rows = [
            TerminalRowSnapshot(
                text: osc8Row0Text,
                isWrappedFromPrevious: false,
                columnToCharacterIndex: TerminalRowSnapshot.columnMapping(forCellWidths: osc8Row0Widths),
                osc8Links: [17: osc8Target, 18: osc8Target, 19: osc8Target, 20: osc8Target]
            ),
            TerminalRowSnapshot(
                text: osc8Row1Text,
                isWrappedFromPrevious: false,
                columnToCharacterIndex: TerminalRowSnapshot.columnMapping(forCellWidths: osc8Row1Widths),
                osc8Links: [17: osc8Target, 18: osc8Target, 19: osc8Target, 20: osc8Target]
            )
        ]

        let osc8Match = WrappedURLDetector.detectURL(in: osc8Rows, tappedRow: 0, tappedColumn: 18)
        XCTAssertEqual(osc8Match?.url, osc8Target)
        XCTAssertEqual(osc8Match?.source, .osc8)
        XCTAssertEqual(osc8Match?.isMultiLine, true)
    }

    func testASCIIPipeHardDelimiterAndSoftWrapAfterLiteralPipe() {
        let asciiBoxed = [
            TerminalRowSnapshot(
                text: "|https://example.com/path|",
                isWrappedFromPrevious: false
            )
        ]

        let boxedMatch = WrappedURLDetector.detectURL(in: asciiBoxed, tappedRow: 0, tappedColumn: 10)
        XCTAssertEqual(boxedMatch?.url.absoluteString, "https://example.com/path")
        XCTAssertEqual(boxedMatch?.isMultiLine, false)

        let softWrappedAfterPipe = [
            TerminalRowSnapshot(
                text: "cmd | https://example.com/very/long/path/",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "segment-two/item",
                isWrappedFromPrevious: true
            )
        ]

        let expected = "https://example.com/very/long/path/segment-two/item"
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: softWrappedAfterPipe, tappedRow: 0, tappedColumn: 14)?.url.absoluteString,
            expected
        )
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: softWrappedAfterPipe, tappedRow: 1, tappedColumn: 4)?.url.absoluteString,
            expected
        )
    }

    // MARK: - Issue #6: Indented Prose-Margin & List-Wrapped TUI URL Regression Tests

    func testAgyIndentedBulletProseMarginWrappedURLReconstructsAcrossAllRows() {
        let expected = "https://github.com/HopeItsAvailable/pocketshell/blob/main/Packages/PocketshellCore/Sources/PocketshellCore/Terminal/WrappedURLDetector.swift"

        // Reproduces real `agy` markdown bullet output on a 58-col viewport with 10-12 col right prose margin
        // and hanging bullet indent (`  - ` -> `    `).
        let agyRows = [
            TerminalRowSnapshot(
                text: "  - https://github.com/HopeItsAvailable/pocketsh          ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "    ell/blob/main/Packages/PocketshellCore/Sou            ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "    rces/PocketshellCore/Terminal/WrappedURLDe            ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "    tector.swift                                          ",
                isWrappedFromPrevious: false
            )
        ]

        for (row, col) in [(0, 12), (1, 10), (2, 14), (3, 8)] {
            let match = WrappedURLDetector.detectURL(in: agyRows, tappedRow: row, tappedColumn: col)
            XCTAssertEqual(match?.url.absoluteString, expected, "Failed tapping agy row \(row)")
            XCTAssertEqual(match?.source, .wrappedText)
            XCTAssertEqual(match?.isMultiLine, true)
        }
    }

    func testAgyNumberedListAndWideProseMarginWrapWithNegativeSafetyChecks() {
        let expected = "https://github.com/HopeItsAvailable/pocketshell/blob/main/README.md"

        // Numbered list item with hanging indent (2 -> 5) and 9-col right prose margin.
        let numberedRows = [
            TerminalRowSnapshot(
                text: "  1. https://github.com/HopeItsAvailable/pocketsh         ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "     ell/blob/main/README.md for setup details            ",
                isWrappedFromPrevious: false
            )
        ]

        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: numberedRows, tappedRow: 0, tappedColumn: 15)?.url.absoluteString,
            expected
        )
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: numberedRows, tappedRow: 1, tappedColumn: 8)?.url.absoluteString,
            expected
        )
        XCTAssertNil(WrappedURLDetector.detectURL(in: numberedRows, tappedRow: 1, tappedColumn: 32))

        // Negative 1: Split pane with wide prose margin inside right pane must stay isolated from left pane.
        let splitProseRows = [
            TerminalRowSnapshot(
                text: "  left-pane │ - https://github.com/HopeItsAvailable/pocketsh        ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  other-row │   ell/blob/main/README.md                             ",
                isWrappedFromPrevious: false
            )
        ]
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: splitProseRows, tappedRow: 0, tappedColumn: 24)?.url.absoluteString,
            expected
        )
        XCTAssertEqual(
            WrappedURLDetector.detectURL(in: splitProseRows, tappedRow: 1, tappedColumn: 18)?.url.absoluteString,
            expected
        )
        XCTAssertNil(WrappedURLDetector.detectURL(in: splitProseRows, tappedRow: 0, tappedColumn: 4))

        // Negative 2: Complete URL followed by unrelated English prose on next line with wide margin must NOT splice.
        let unrelatedProseRows = [
            TerminalRowSnapshot(
                text: "  https://example.com/docs/getting-started              ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  whenever you are ready to continue                    ",
                isWrappedFromPrevious: false
            )
        ]
        let standalone = WrappedURLDetector.detectURL(in: unrelatedProseRows, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(standalone?.url.absoluteString, "https://example.com/docs/getting-started")
        XCTAssertEqual(standalone?.isMultiLine, false)
        XCTAssertNil(WrappedURLDetector.detectURL(in: unrelatedProseRows, tappedRow: 1, tappedColumn: 6))

        // Negative 3: Next numbered list item after a wrapped URL must NOT splice.
        let nextListItemRows = [
            TerminalRowSnapshot(
                text: "  1. https://github.com/HopeItsAvailable/pocketshell    ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  2. second-item-description                            ",
                isWrappedFromPrevious: false
            )
        ]
        let listItem1 = WrappedURLDetector.detectURL(in: nextListItemRows, tappedRow: 0, tappedColumn: 14)
        XCTAssertEqual(listItem1?.url.absoluteString, "https://github.com/HopeItsAvailable/pocketshell")
        XCTAssertEqual(listItem1?.isMultiLine, false)
    }

    // MARK: - Issue #12: Herdr Partial Right-Edge Scrollbar & Markdown List Indent Delta

    func testHerdrPartialRightEdgeScrollbarAndMarkdownListIndentDeltaStitchesFullThreeLineURL() {
        let expected = "https://github.com/HopeItsAvailable/pocketshell/blob/main/Packages/PocketshellCore/Sources/PocketshellCore/Terminal/WrappedURLDetector.swift"

        // 1. Row 0 has `herdr`'s far-right `│` scrollbar thumb at col 47 while rows 1-3 have spaces
        //    at col 47, AND row 0 is indented 5 spaces under a markdown list item while rows 1-3
        //    continue at 2 spaces (48-col iPhone viewport).
        let herdrListRows = [
            TerminalRowSnapshot(
                text: "  1. Open the wrapped URL detector source:      ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "     https://github.com/HopeItsAvailable/pocket│",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  shell/blob/main/Packages/PocketshellCore/Sour ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ces/PocketshellCore/Terminal/WrappedURLDetect ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  or.swift                                      ",
                isWrappedFromPrevious: false
            )
        ]

        for (row, col) in [(1, 14), (2, 12), (3, 18), (4, 5)] {
            let match = WrappedURLDetector.detectURL(in: herdrListRows, tappedRow: row, tappedColumn: col)
            XCTAssertEqual(match?.url.absoluteString, expected, "Failed tapping herdr list row \(row)")
            XCTAssertEqual(match?.source, .wrappedText)
            XCTAssertEqual(match?.isMultiLine, true)
        }
        // Tapping the scrollbar glyph itself must not match.
        XCTAssertNil(WrappedURLDetector.detectURL(in: herdrListRows, tappedRow: 1, tappedColumn: 47))

        // 2. Vice versa: Row 0 has space at far-right col 47, Row 1 has heavy scrollbar thumb `┃`,
        //    Row 2 has light scrollbar `│`, Row 3 has space (matching real `herdr` thumb movement).
        let viceVersaRows = [
            TerminalRowSnapshot(
                text: "     https://github.com/HopeItsAvailable/pocket ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  shell/blob/main/Packages/PocketshellCore/Sour┃",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ces/PocketshellCore/Terminal/WrappedURLDetect│",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  or.swift                                      ",
                isWrappedFromPrevious: false
            )
        ]

        for (row, col) in [(0, 14), (1, 12), (2, 18), (3, 5)] {
            let match = WrappedURLDetector.detectURL(in: viceVersaRows, tappedRow: row, tappedColumn: col)
            XCTAssertEqual(match?.url.absoluteString, expected, "Failed tapping vice-versa row \(row)")
            XCTAssertEqual(match?.isMultiLine, true)
        }

        // 3. Exact 3-line wrapped URL on a wider 56-col viewport with partial `│` on row 0 only.
        let threeLineRows = [
            TerminalRowSnapshot(
                text: "     https://github.com/HopeItsAvailable/pocketshell/bl│",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ob/main/Packages/PocketshellCore/Sources/PocketshellC ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ore/Terminal/WrappedURLDetector.swift                 ",
                isWrappedFromPrevious: false
            )
        ]

        for (row, col) in [(0, 12), (1, 16), (2, 10)] {
            let match = WrappedURLDetector.detectURL(in: threeLineRows, tappedRow: row, tappedColumn: col)
            XCTAssertEqual(match?.url.absoluteString, expected, "Failed tapping 3-line row \(row)")
            XCTAssertEqual(match?.isMultiLine, true)
        }
    }

    func testInteriorSplitPaneDividerStillRefusesCrossPaneSplicing() {
        // Row 0 has an interior split-pane divider `│` with content to its right, while Row 1
        // breaks the split boundary (e.g., full-width footer or shifted pane divider).
        // Must strictly refuse to splice across split panes!
        let brokenSplitRows = [
            TerminalRowSnapshot(
                text: "  https://github.com/HopeItsAvailable/pocket│ right-pane",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  shell/blob/main/README.md                  no-divider ",
                isWrappedFromPrevious: false
            )
        ]

        let row0Match = WrappedURLDetector.detectURL(in: brokenSplitRows, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(row0Match?.url.absoluteString, "https://github.com/HopeItsAvailable/pocket")
        XCTAssertEqual(row0Match?.isMultiLine, false)
        XCTAssertNil(WrappedURLDetector.detectURL(in: brokenSplitRows, tappedRow: 1, tappedColumn: 6))

        // True interior split pane where right pane has only 1 non-whitespace char after `│`
        // must NOT be mistaken for a far-right scrollbar gutter.
        let narrowRightPaneRows = [
            TerminalRowSnapshot(
                text: "  https://github.com/HopeItsAvailable/pocket│ ",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  shell/blob/main/README.md                  x",
                isWrappedFromPrevious: false
            )
        ]

        let narrowMatch = WrappedURLDetector.detectURL(in: narrowRightPaneRows, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(narrowMatch?.url.absoluteString, "https://github.com/HopeItsAvailable/pocket")
        XCTAssertEqual(narrowMatch?.isMultiLine, false)
    }

    // MARK: - Herdr Block-Element Scrollbar (U+2595 `▕` / U+2590 `▐`) Regression Tests

    func testHerdrBlockElementRightEdgeScrollbarReconstructsAllFourWrappedLines() {
        let expected = "https://github.com/HopeItsAvailable/pocketshell/blob/main/Packages/PocketshellCore/Sources/PocketshellCore/Terminal/WrappedURLDetector.swift"

        // Exact 52-column live iPhone viewport inside `herdr` running `agy`:
        // `herdr` draws `▕` (U+2595) in col 51 on every row; `agy` wraps assistant text at col 48.
        let liveHerdrRows = [
            TerminalRowSnapshot(
                text: "  Key authorized and port 3001 .ipa server shut    ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  down, captain!                                   ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  https://github.com/HopeItsAvailable/pocketshel   ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  l/blob/main/Packages/PocketshellCore/Sources/P   ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ocketshellCore/Terminal/WrappedURLDetector.swi   ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ft                                               ▕",
                isWrappedFromPrevious: false
            )
        ]

        for (row, col) in [(2, 12), (3, 12), (4, 12), (5, 3)] {
            let match = WrappedURLDetector.detectURL(in: liveHerdrRows, tappedRow: row, tappedColumn: col)
            XCTAssertEqual(match?.url.absoluteString, expected, "Failed tapping live herdr row \(row)")
            XCTAssertEqual(match?.source, .wrappedText)
            XCTAssertEqual(match?.isMultiLine, true)
        }

        // Tapping the `▕` scrollbar cell itself or trailing whitespace must return nil.
        XCTAssertNil(WrappedURLDetector.detectURL(in: liveHerdrRows, tappedRow: 2, tappedColumn: 51))
        XCTAssertNil(WrappedURLDetector.detectURL(in: liveHerdrRows, tappedRow: 2, tappedColumn: 49))
        XCTAssertNil(WrappedURLDetector.detectURL(in: liveHerdrRows, tappedRow: 5, tappedColumn: 10))

        // Active/hovered `herdr` thumb renders `▐` (U+2590) mixed with `▕` (U+2595) track rows.
        let mixedThumbRows = [
            TerminalRowSnapshot(
                text: "  https://github.com/HopeItsAvailable/pocketshel   ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  l/blob/main/Packages/PocketshellCore/Sources/P   ▐",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ocketshellCore/Terminal/WrappedURLDetector.swi   ▐",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ft                                               ▕",
                isWrappedFromPrevious: false
            )
        ]

        for (row, col) in [(0, 10), (1, 15), (2, 18), (3, 2)] {
            let match = WrappedURLDetector.detectURL(in: mixedThumbRows, tappedRow: row, tappedColumn: col)
            XCTAssertEqual(match?.url.absoluteString, expected, "Failed tapping mixed-thumb row \(row)")
            XCTAssertEqual(match?.isMultiLine, true)
        }
        XCTAssertNil(WrappedURLDetector.detectURL(in: mixedThumbRows, tappedRow: 1, tappedColumn: 51))

        // Single-line URL flush against `▕` must not absorb the scrollbar glyph.
        let flushSingleLine = [
            TerminalRowSnapshot(
                text: "  https://example.com/flush-against-bar▕",
                isWrappedFromPrevious: false
            )
        ]
        let flushMatch = WrappedURLDetector.detectURL(in: flushSingleLine, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(flushMatch?.url.absoluteString, "https://example.com/flush-against-bar")
        XCTAssertEqual(flushMatch?.isMultiLine, false)
    }

    func testHerdrProseMarginWithWiderNeighborStitchesShortFinalFragmentAndIgnoresInlineBlocks() {
        let expected = "https://github.com/HopeItsAvailable/pocketshell/blob/main/Packages/PocketshellCore/Sources/PocketshellCore/Terminal/WrappedURLDetector.swift"

        // 54-column viewport where a wider neighbor row reaches col 51 while the 4-line URL wraps
        // consistently at col 48 (`trailingGap = 5 > tightEdgeTolerance = 3`) and ends in `"ft"`.
        let widerViewportRows = [
            TerminalRowSnapshot(
                text: "  AAAAC3NzaC1lZDI1NTE5AAAAIGb5Ype+P5bfqArKCI9uWGeYX  ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  https://github.com/HopeItsAvailable/pocketshel     ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  l/blob/main/Packages/PocketshellCore/Sources/P     ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ocketshellCore/Terminal/WrappedURLDetector.swi     ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  ft                                                 ▕",
                isWrappedFromPrevious: false
            )
        ]

        for (row, col) in [(1, 12), (2, 12), (3, 12), (4, 3)] {
            let match = WrappedURLDetector.detectURL(in: widerViewportRows, tappedRow: row, tappedColumn: col)
            XCTAssertEqual(match?.url.absoluteString, expected, "Failed tapping 54-col row \(row)")
            XCTAssertEqual(match?.isMultiLine, true)
        }

        // Negative: inline block-element progress bar must not split pane bounds or splice prose.
        let inlineProgressBarRows = [
            TerminalRowSnapshot(
                text: "  https://example.com/status ████ 100%               ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  completed cleanly                                  ▕",
                isWrappedFromPrevious: false
            )
        ]
        let barMatch = WrappedURLDetector.detectURL(in: inlineProgressBarRows, tappedRow: 0, tappedColumn: 12)
        XCTAssertEqual(barMatch?.url.absoluteString, "https://example.com/status")
        XCTAssertEqual(barMatch?.isMultiLine, false)
        XCTAssertNil(WrappedURLDetector.detectURL(in: inlineProgressBarRows, tappedRow: 1, tappedColumn: 4))
    }

    func testStackedEqualLengthStandaloneURLsDoNotSpliceFollowingProse() {
        let wideStackedRows = [
            TerminalRowSnapshot(
                text: "  https://github.com/org/repo/commit/1111111111                                        ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  https://github.com/org/repo/commit/2222222222                                        ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  Please review both commits                                                           ▕",
                isWrappedFromPrevious: false
            )
        ]

        let wideSecondMatch = WrappedURLDetector.detectURL(in: wideStackedRows, tappedRow: 1, tappedColumn: 12)
        XCTAssertEqual(wideSecondMatch?.url.absoluteString, "https://github.com/org/repo/commit/2222222222")
        XCTAssertEqual(wideSecondMatch?.isMultiLine, false)
        XCTAssertNil(WrappedURLDetector.detectURL(in: wideStackedRows, tappedRow: 2, tappedColumn: 4))

        let narrowerWithWiderNeighborRows = [
            TerminalRowSnapshot(
                text: "  AAAAC3NzaC1lZDI1NTE5AAAAIGb5Ype+P5bfqArKCI9uWGeYX  ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  https://github.com/org/repo/commit/1111111111      ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  https://github.com/org/repo/commit/2222222222      ▕",
                isWrappedFromPrevious: false
            ),
            TerminalRowSnapshot(
                text: "  Please review both commits                         ▕",
                isWrappedFromPrevious: false
            )
        ]

        let narrowSecondMatch = WrappedURLDetector.detectURL(
            in: narrowerWithWiderNeighborRows,
            tappedRow: 2,
            tappedColumn: 12
        )
        XCTAssertEqual(narrowSecondMatch?.url.absoluteString, "https://github.com/org/repo/commit/2222222222")
        XCTAssertEqual(narrowSecondMatch?.isMultiLine, false)
        XCTAssertNil(WrappedURLDetector.detectURL(in: narrowerWithWiderNeighborRows, tappedRow: 3, tappedColumn: 4))
    }
}
