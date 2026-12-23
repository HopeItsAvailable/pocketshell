import XCTest
import PocketshellUI

final class CommandDialStateMachineTests: XCTestCase {
    func testOpenCloseToggleLifecycle() {
        var dial = CommandDialStateMachine()
        XCTAssertFalse(dial.isOpen)
        XCTAssertEqual(dial.depth, 0)
        XCTAssertFalse(dial.canGoBack)

        dial.open()
        XCTAssertTrue(dial.isOpen)
        XCTAssertEqual(dial.depth, 1)
        XCTAssertEqual(dial.breadcrumbText, "⌘")

        dial.toggle()
        XCTAssertFalse(dial.isOpen)
        XCTAssertEqual(dial.depth, 0)

        dial.toggle()
        XCTAssertTrue(dial.isOpen)
        dial.goBack()
        XCTAssertFalse(dial.isOpen)
    }

    func testBreadcrumbFormattingAcrossDepth1Depth2AndDepth3() {
        var dial = CommandDialStateMachine()
        dial.open()

        // Depth 1 highlight
        dial.highlight(nodeID: "common_keys")
        XCTAssertEqual(dial.depth, 1)
        XCTAssertEqual(dial.breadcrumbText, "⌘ ▸ Common keys")

        // Depth 2: Input -> Image
        XCTAssertNil(dial.select(nodeID: "input"))
        XCTAssertEqual(dial.depth, 2)
        XCTAssertTrue(dial.canGoBack)
        dial.highlight(nodeID: "input.image")
        XCTAssertEqual(dial.breadcrumbText, "⌘ ▸ Input ▸ Image")

        // Pop back to root
        dial.goBack()
        XCTAssertEqual(dial.depth, 1)
        XCTAssertNil(dial.highlightedNodeID)
        XCTAssertEqual(dial.breadcrumbText, "⌘")

        // Depth 3: Tmux -> Windows -> Next
        XCTAssertNil(dial.select(nodeID: "tmux"))
        XCTAssertEqual(dial.depth, 2)
        XCTAssertNil(dial.select(nodeID: "tmux.windows"))
        XCTAssertEqual(dial.depth, 3)
        dial.highlight(nodeID: "tmux.windows.next")
        XCTAssertEqual(dial.breadcrumbText, "⌘ ▸ Tmux ▸ Windows ▸ Next")
    }

    func testLeafActionEmissionForAllTopLevelBranches() {
        var dial = CommandDialStateMachine()

        // Voice
        dial.open()
        XCTAssertEqual(dial.select(nodeID: "voice"), .openVoice)
        XCTAssertFalse(dial.isOpen)

        // Keyboard
        dial.open()
        XCTAssertEqual(dial.select(nodeID: "keyboard"), .toggleKeyboard)
        XCTAssertFalse(dial.isOpen)

        // Input -> Image / Paste / Snippets
        dial.open()
        XCTAssertNil(dial.select(nodeID: "input"))
        XCTAssertEqual(dial.select(nodeID: "input.image"), .uploadImage)
        XCTAssertFalse(dial.isOpen)

        dial.open()
        dial.select(nodeID: "input")
        XCTAssertEqual(dial.select(nodeID: "input.paste"), .pasteClipboard)

        dial.open()
        dial.select(nodeID: "input")
        XCTAssertEqual(dial.select(nodeID: "input.snippets"), .openSnippets)

        // Common keys -> Shift+Tab & Ctrl+C
        dial.open()
        dial.select(nodeID: "common_keys")
        let shiftTab = dial.select(nodeID: "common.shift_tab")
        XCTAssertEqual(shiftTab, .sendKey(.shiftTab))
        XCTAssertEqual(shiftTab?.terminalSequence, "\u{1B}[Z")

        dial.open()
        dial.select(nodeID: "common_keys")
        let ctrlC = dial.select(nodeID: "common.ctrl_c")
        XCTAssertEqual(ctrlC, .sendKey(.ctrlC))
        XCTAssertEqual(ctrlC?.terminalSequence, "\u{03}")

        // Tmux -> Windows -> Next & Panes -> Split V & Detach
        dial.open()
        dial.select(nodeID: "tmux")
        dial.select(nodeID: "tmux.windows")
        let nextWin = dial.select(nodeID: "tmux.windows.next")
        XCTAssertEqual(nextWin, .tmux(.nextWindow))
        XCTAssertEqual(nextWin?.terminalSequence, "\u{02}n")

        dial.open()
        dial.select(nodeID: "tmux")
        dial.select(nodeID: "tmux.panes")
        let splitV = dial.select(nodeID: "tmux.panes.split_v")
        XCTAssertEqual(splitV, .tmux(.splitVertical))
        XCTAssertEqual(splitV?.terminalSequence, "\u{02}%")

        dial.open()
        dial.select(nodeID: "tmux")
        let detach = dial.select(nodeID: "tmux.detach")
        XCTAssertEqual(detach, .tmux(.detach))
        XCTAssertEqual(detach?.terminalSequence, "\u{02}d")
    }

    func testCommitHighlightedPushesSubmenuThenEmitsLeaf() {
        var dial = CommandDialStateMachine()
        dial.open()

        dial.highlight(nodeID: "input")
        XCTAssertNil(dial.commitHighlighted())
        XCTAssertTrue(dial.isOpen)
        XCTAssertEqual(dial.depth, 2)

        dial.highlight(nodeID: "input.snippets")
        XCTAssertEqual(dial.commitHighlighted(), .openSnippets)
        XCTAssertFalse(dial.isOpen)
    }
}
