import XCTest
import PocketshellUI

final class QuickKeyEncoderTests: XCTestCase {
    func testStickyCtrlEncodesLettersAndAutoReleases() {
        var encoder = QuickKeyEncoder()
        encoder.toggleCtrl()
        XCTAssertTrue(encoder.isCtrlArmed)

        // Ctrl+c -> 0x03 and auto-releases
        XCTAssertEqual(encoder.encode(.character("c")), "\u{03}")
        XCTAssertFalse(encoder.isCtrlArmed)

        // Next character is unmodified
        XCTAssertEqual(encoder.encode(.character("c")), "c")

        // Uppercase Ctrl+A -> 0x01, Ctrl+Z -> 0x1A
        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.character("A")), "\u{01}")
        XCTAssertFalse(encoder.isCtrlArmed)

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.character("z")), "\u{1A}")
        XCTAssertFalse(encoder.isCtrlArmed)
    }

    func testStickyCtrlEncodesBracketAndBackslashControlBytes() {
        var encoder = QuickKeyEncoder()

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.character("[")), "\u{1B}")
        XCTAssertFalse(encoder.isCtrlArmed)

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.character("\\")), "\u{1C}")
        XCTAssertFalse(encoder.isCtrlArmed)

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.character("]")), "\u{1D}")
        XCTAssertFalse(encoder.isCtrlArmed)
    }

    func testStickyAltPrefixesEscapeAndAutoReleases() {
        var encoder = QuickKeyEncoder()
        encoder.toggleAlt()
        XCTAssertTrue(encoder.isAltArmed)

        XCTAssertEqual(encoder.encode(.character("b")), "\u{1B}b")
        XCTAssertFalse(encoder.isAltArmed)

        XCTAssertEqual(encoder.encode(.character("b")), "b")
    }

    func testCombinedStickyCtrlAndAltAutoReleaseTogether() {
        var encoder = QuickKeyEncoder()
        encoder.toggleCtrl()
        encoder.toggleAlt()

        XCTAssertEqual(encoder.encode(.character("c")), "\u{1B}\u{03}")
        XCTAssertFalse(encoder.isCtrlArmed)
        XCTAssertFalse(encoder.isAltArmed)
    }

    func testEncodeTextAppliesStickyModifierToFirstCharacterOnly() {
        var encoder = QuickKeyEncoder()
        encoder.toggleCtrl()

        XCTAssertEqual(encoder.encodeText("d"), "\u{04}")
        XCTAssertFalse(encoder.isCtrlArmed)

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encodeText("ls"), "\u{1B}ls")
        XCTAssertFalse(encoder.isAltArmed)
    }

    func testSpecialNavigationAndFunctionKeySequences() {
        var encoder = QuickKeyEncoder()

        XCTAssertEqual(encoder.encode(.escape), "\u{1B}")
        XCTAssertEqual(encoder.encode(.tab), "\t")
        XCTAssertEqual(encoder.encode(.shiftTab), "\u{1B}[Z")
        XCTAssertEqual(encoder.encode(.enter), "\r")
        XCTAssertEqual(encoder.encode(.ctrlC), "\u{03}")
        XCTAssertEqual(encoder.encode(.ctrlD), "\u{04}")
        XCTAssertEqual(encoder.encode(.ctrlZ), "\u{1A}")

        XCTAssertEqual(encoder.encode(.arrowUp), "\u{1B}[A")
        XCTAssertEqual(encoder.encode(.arrowDown), "\u{1B}[B")
        XCTAssertEqual(encoder.encode(.arrowRight), "\u{1B}[C")
        XCTAssertEqual(encoder.encode(.arrowLeft), "\u{1B}[D")

        XCTAssertEqual(encoder.encode(.home), "\u{1B}[H")
        XCTAssertEqual(encoder.encode(.end), "\u{1B}[F")
        XCTAssertEqual(encoder.encode(.pageUp), "\u{1B}[5~")
        XCTAssertEqual(encoder.encode(.pageDown), "\u{1B}[6~")

        XCTAssertEqual(encoder.encode(.f1), "\u{1B}OP")
        XCTAssertEqual(encoder.encode(.f2), "\u{1B}OQ")
        XCTAssertEqual(encoder.encode(.f3), "\u{1B}OR")
        XCTAssertEqual(encoder.encode(.f4), "\u{1B}OS")
        XCTAssertEqual(encoder.encode(.f5), "\u{1B}[15~")
        XCTAssertEqual(encoder.encode(.f6), "\u{1B}[17~")
        XCTAssertEqual(encoder.encode(.f7), "\u{1B}[18~")
        XCTAssertEqual(encoder.encode(.f8), "\u{1B}[19~")
    }

    func testStickyModifiersEncodeXtermCSISequencesOnNavigationAndFunctionKeys() {
        var encoder = QuickKeyEncoder()

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.arrowRight), "\u{1B}[1;5C")
        XCTAssertFalse(encoder.isCtrlArmed)

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.arrowLeft), "\u{1B}[1;3D")
        XCTAssertFalse(encoder.isAltArmed)

        encoder.toggleCtrl()
        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.arrowUp), "\u{1B}[1;7A")
        XCTAssertFalse(encoder.hasArmedModifier)

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.arrowDown), "\u{1B}[1;5B")

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.home), "\u{1B}[1;5H")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.end), "\u{1B}[1;3F")

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.pageUp), "\u{1B}[5;5~")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.pageDown), "\u{1B}[6;3~")

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.f1), "\u{1B}[1;5P")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.f2), "\u{1B}[1;3Q")

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.f3), "\u{1B}[1;5R")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.f4), "\u{1B}[1;3S")

        encoder.toggleCtrl()
        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.f5), "\u{1B}[15;7~")

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.f6), "\u{1B}[17;5~")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.f7), "\u{1B}[18;3~")

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.f8), "\u{1B}[19;5~")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.shiftTab), "\u{1B}[1;4Z")

        encoder.toggleCtrl()
        XCTAssertEqual(encoder.encode(.shiftTab), "\u{1B}[1;6Z")

        encoder.toggleCtrl()
        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.shiftTab), "\u{1B}[1;8Z")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.tab), "\u{1B}\t")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.enter), "\u{1B}\r")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.ctrlC), "\u{1B}\u{03}")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.ctrlD), "\u{1B}\u{04}")

        encoder.toggleAlt()
        XCTAssertEqual(encoder.encode(.ctrlZ), "\u{1B}\u{1A}")
    }
}
