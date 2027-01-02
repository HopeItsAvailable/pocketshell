import CoreGraphics
import Foundation
import XCTest
@testable import PocketshellCore

#if canImport(UIKit)
import SwiftTerm
import UIKit

private final class RecordingTerminalViewDelegate: NSObject, TerminalViewDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var payloads: [String] = []

    var sentPayloads: [String] {
        lock.lock()
        defer { lock.unlock() }
        return payloads
    }

    func clearPayloads() {
        lock.lock()
        defer { lock.unlock() }
        payloads.removeAll()
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let text = String(decoding: data, as: UTF8.self)
        lock.lock()
        payloads.append(text)
        lock.unlock()
    }
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
#endif

final class TerminalScrollEngineTests: XCTestCase {
    // MARK: - TerminalScrollMode

    func testScrollModeResolutionMatrix() {
        XCTAssertEqual(
            TerminalScrollMode.resolve(
                allowMouseReporting: true,
                isMouseReportingEnabled: false,
                isAlternateBuffer: false
            ),
            .normalScrollback
        )
        XCTAssertEqual(
            TerminalScrollMode.resolve(
                allowMouseReporting: true,
                isMouseReportingEnabled: true,
                isAlternateBuffer: true
            ),
            .mouseWheelReporting
        )
        XCTAssertEqual(
            TerminalScrollMode.resolve(
                allowMouseReporting: true,
                isMouseReportingEnabled: true,
                isAlternateBuffer: false
            ),
            .mouseWheelReporting
        )
        XCTAssertEqual(
            TerminalScrollMode.resolve(
                allowMouseReporting: true,
                isMouseReportingEnabled: false,
                isAlternateBuffer: true
            ),
            .alternateScreenArrows
        )
        XCTAssertEqual(
            TerminalScrollMode.resolve(
                allowMouseReporting: false,
                isMouseReportingEnabled: true,
                isAlternateBuffer: true
            ),
            .alternateScreenArrows
        )
        XCTAssertEqual(
            TerminalScrollMode.resolve(
                allowMouseReporting: false,
                isMouseReportingEnabled: true,
                isAlternateBuffer: false
            ),
            .normalScrollback
        )

        XCTAssertFalse(TerminalScrollMode.normalScrollback.isRemoteScroll)
        XCTAssertTrue(TerminalScrollMode.mouseWheelReporting.isRemoteScroll)
        XCTAssertTrue(TerminalScrollMode.alternateScreenArrows.isRemoteScroll)
    }

    // MARK: - TerminalWheelScrollAccumulator

    func testWheelAccumulatorNaturalSwipeDirectionAndFractionalRemainder() {
        var accumulator = TerminalWheelScrollAccumulator(maxStepsPerEvent: 4)

        // Small sub-step movements accumulate until crossing stepPoints.
        XCTAssertEqual(accumulator.consume(deltaY: 8, stepPoints: 20), [])
        XCTAssertEqual(accumulator.consume(deltaY: 8, stepPoints: 20), [])
        // Finger swiping DOWN (deltaY > 0) scrolls UP toward older content.
        XCTAssertEqual(accumulator.consume(deltaY: 8, stepPoints: 20), [.up])
        XCTAssertEqual(accumulator.remainderPoints, 4, accuracy: 0.0001)

        // Direction reversal drops opposing remainder immediately.
        XCTAssertEqual(accumulator.consume(deltaY: -22, stepPoints: 20), [.down])
        XCTAssertEqual(accumulator.remainderPoints, -2, accuracy: 0.0001)

        // Fast fling is capped to maxStepsPerEvent and clears excess remainder.
        XCTAssertEqual(
            accumulator.consume(deltaY: 250, stepPoints: 20),
            [.up, .up, .up, .up]
        )
        XCTAssertEqual(accumulator.remainderPoints, 0, accuracy: 0.0001)

        // Invalid / zero deltas emit nothing.
        XCTAssertEqual(accumulator.consume(deltaY: 0, stepPoints: 20), [])
        XCTAssertEqual(accumulator.consume(deltaY: .nan, stepPoints: 20), [])
        XCTAssertEqual(accumulator.consume(deltaY: 40, stepPoints: 0), [])

        accumulator.reset()
        XCTAssertEqual(accumulator.remainderPoints, 0)
    }

    // MARK: - TerminalScrollEncoder

    func testWheelAndAlternateArrowEncodingAndCoordinateClamping() {
        XCTAssertEqual(TerminalScrollEncoder.mouseWheelButton(for: .up), 4)
        XCTAssertEqual(TerminalScrollEncoder.mouseWheelButton(for: .down), 5)

        XCTAssertEqual(
            TerminalScrollEncoder.alternateScrollArrowSequence(direction: .up, applicationCursor: false),
            "\u{1B}[A"
        )
        XCTAssertEqual(
            TerminalScrollEncoder.alternateScrollArrowSequence(direction: .down, applicationCursor: false),
            "\u{1B}[B"
        )
        XCTAssertEqual(
            TerminalScrollEncoder.alternateScrollArrowSequence(direction: .up, applicationCursor: true),
            "\u{1B}OA"
        )
        XCTAssertEqual(
            TerminalScrollEncoder.alternateScrollArrowSequence(direction: .down, applicationCursor: true),
            "\u{1B}OB"
        )

        // Bounds with non-zero origin (scrolled UIScrollView) still maps to 0..<rows viewport coords.
        let bounds = CGRect(x: 0, y: 400, width: 320, height: 480)
        let cellSize = CGSize(width: 8, height: 20)
        let mid = TerminalScrollEncoder.clampedGridCoordinate(
            point: CGPoint(x: 84, y: 465),
            bounds: bounds,
            cellSize: cellSize,
            cols: 40,
            rows: 24
        )
        XCTAssertEqual(mid.col, 10)
        XCTAssertEqual(mid.row, 3)

        let clampedLow = TerminalScrollEncoder.clampedGridCoordinate(
            point: CGPoint(x: -10, y: 350),
            bounds: bounds,
            cellSize: cellSize,
            cols: 40,
            rows: 24
        )
        XCTAssertEqual(clampedLow.col, 0)
        XCTAssertEqual(clampedLow.row, 0)

        let clampedHigh = TerminalScrollEncoder.clampedGridCoordinate(
            point: CGPoint(x: 900, y: 1200),
            bounds: bounds,
            cellSize: cellSize,
            cols: 40,
            rows: 24
        )
        XCTAssertEqual(clampedHigh.col, 39)
        XCTAssertEqual(clampedHigh.row, 23)
    }

    func testVerticalWheelPanDominancePredicate() {
        XCTAssertTrue(
            TerminalScrollEncoder.shouldBeginVerticalWheelPan(
                translation: CGPoint(x: 2, y: 18),
                velocity: CGPoint(x: 15, y: 200)
            )
        )
        XCTAssertFalse(
            TerminalScrollEncoder.shouldBeginVerticalWheelPan(
                translation: CGPoint(x: 24, y: 4),
                velocity: CGPoint(x: 220, y: 30)
            )
        )
        XCTAssertTrue(
            TerminalScrollEncoder.shouldBeginVerticalWheelPan(
                translation: CGPoint(x: 0, y: -12),
                velocity: .zero
            )
        )
        XCTAssertFalse(
            TerminalScrollEncoder.shouldBeginVerticalWheelPan(
                translation: .zero,
                velocity: .zero
            )
        )
    }

    func testScrollStateApproximateEquality() {
        let idle = TerminalScrollState.idle
        let scrollable = TerminalScrollState(
            mode: .normalScrollback,
            position: 0.5,
            thumbProportion: 0.2,
            canScroll: true
        )
        XCTAssertFalse(idle.isApproximatelyEqual(to: scrollable))

        let jittered = TerminalScrollState(
            mode: .normalScrollback,
            position: 0.5001,
            thumbProportion: 0.2005,
            canScroll: true
        )
        XCTAssertTrue(scrollable.isApproximatelyEqual(to: jittered))

        let moved = TerminalScrollState(
            mode: .normalScrollback,
            position: 0.55,
            thumbProportion: 0.2,
            canScroll: true
        )
        XCTAssertFalse(scrollable.isApproximatelyEqual(to: moved))

        let remoteTUI = TerminalScrollState(
            mode: .mouseWheelReporting,
            position: 1.0,
            thumbProportion: 0.25,
            canScroll: false
        )
        XCTAssertFalse(idle.isApproximatelyEqual(to: remoteTUI))
    }

    // MARK: - Live PocketshellTerminalView + TerminalViewBridge Integration (iOS)

    #if canImport(UIKit)
    @MainActor
    func testPocketshellTerminalViewBlocksDragSelectionAndRoutesMouseWheelAndAlternateArrows() async throws {
        let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let options = TerminalOptions(termName: "xterm-256color", scrollback: 500)
        let view = PocketshellTerminalView(
            frame: CGRect(x: 0, y: 0, width: 360, height: 320),
            font: font,
            options: options
        )
        view.allowMouseReporting = true
        let delegate = RecordingTerminalViewDelegate()
        view.terminalDelegate = delegate

        let bridge = TerminalViewBridge()
        bridge.attach(view)
        view.layoutIfNeeded()

        // SwiftTerm's built-in duplicate gray inputAccessoryView must be removed so only
        // Pocketshell's ExtraKeysDrawerView sits above the iOS software keyboard.
        XCTAssertNil(view.inputAccessoryView)

        // Built-in 0.7s long-press context menu recognizer must be disabled, while our dedicated
        // 0.35s direct inline selection long-press recognizer is installed and enabled.
        let longPressRecognizers = (view.gestureRecognizers ?? []).compactMap { $0 as? UILongPressGestureRecognizer }
        let inlineLongPress = try XCTUnwrap(view.inlineSelectionLongPressGesture)
        XCTAssertTrue(inlineLongPress.isEnabled)
        XCTAssertEqual(inlineLongPress.minimumPressDuration, PocketshellTerminalView.inlineSelectionHoldDuration, accuracy: 0.001)
        let builtInLongPresses = longPressRecognizers.filter { $0 !== inlineLongPress }
        XCTAssertTrue(builtInLongPresses.allSatisfy { !$0.isEnabled })

        // Attempting to add an external UIPanGestureRecognizer (like SwiftTerm's panMouseGesture
        // or panSelectionGesture) must be blocked while preserving wheelScrollPanGesture.
        let roguePan = UIPanGestureRecognizer()
        view.addGestureRecognizer(roguePan)
        XCTAssertFalse((view.gestureRecognizers ?? []).contains(where: { $0 === roguePan }))
        XCTAssertNotNil(view.wheelScrollPanGesture)

        // 1. Normal scrollback mode: feed 120 lines and verify scrollbar scrubbing.
        let lines = (1...120).map { "line-\($0)\r\n" }.joined()
        bridge.feed(lines)
        bridge.refreshScrollState()
        XCTAssertEqual(bridge.scrollState.mode, .normalScrollback)
        XCTAssertTrue(bridge.scrollState.canScroll)
        XCTAssertTrue(view.isScrollEnabled)
        XCTAssertEqual(view.wheelScrollPanGesture?.isEnabled, false)

        bridge.scroll(toPosition: 0.0)
        XCTAssertEqual(bridge.scrollState.position, 0.0, accuracy: 0.01)
        XCTAssertEqual(view.scrollPosition, 0.0, accuracy: 0.01)

        bridge.scroll(toPosition: 0.998) // Near-bottom snaps cleanly to 1.0
        XCTAssertEqual(bridge.scrollState.position, 1.0, accuracy: 0.001)
        XCTAssertEqual(view.scrollPosition, 1.0, accuracy: 0.01)

        // 2. Mouse reporting + SGR encoding (e.g., tmux / herdr / agy):
        // CSI ? 1049 h (alt screen) + CSI ? 1000 h (VT200 mouse) + CSI ? 1006 h (SGR mouse)
        bridge.feed("\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1006h")
        bridge.refreshScrollState()
        XCTAssertEqual(bridge.scrollState.mode, .mouseWheelReporting)
        XCTAssertFalse(view.isScrollEnabled)
        XCTAssertEqual(view.wheelScrollPanGesture?.isEnabled, true)

        // Verify no panMouseGesture was installed by SwiftTerm.
        let plainPans = (view.gestureRecognizers ?? []).filter { type(of: $0) == UIPanGestureRecognizer.self }
        XCTAssertEqual(plainPans.count, 1)
        XCTAssertTrue(plainPans.first === view.wheelScrollPanGesture)

        delegate.clearPayloads()
        bridge.sendRemoteScroll(direction: .up, steps: 2)
        bridge.sendRemoteScroll(direction: .down, steps: 1)

        let wheelPayloads = delegate.sentPayloads
        XCTAssertEqual(wheelPayloads.count, 3)
        XCTAssertTrue(wheelPayloads[0].hasPrefix("\u{1B}[<64;"))
        XCTAssertTrue(wheelPayloads[0].hasSuffix("M"))
        XCTAssertTrue(wheelPayloads[1].hasPrefix("\u{1B}[<64;"))
        XCTAssertTrue(wheelPayloads[2].hasPrefix("\u{1B}[<65;"))
        XCTAssertTrue(wheelPayloads[2].hasSuffix("M"))

        // 3. Alternate screen without mouse reporting (e.g., less / man):
        // Disable mouse reporting (CSI ? 1000 l), stay in alternate screen.
        bridge.feed("\u{1B}[?1000l")
        bridge.refreshScrollState()
        XCTAssertEqual(bridge.scrollState.mode, .alternateScreenArrows)

        delegate.clearPayloads()
        bridge.sendRemoteScroll(direction: .up, steps: 1)
        bridge.sendRemoteScroll(direction: .down, steps: 1)
        XCTAssertEqual(delegate.sentPayloads, ["\u{1B}[A", "\u{1B}[B"])

        // Enable application cursor keys (DECCKM: CSI ? 1 h) -> emits SS3 arrows.
        bridge.feed("\u{1B}[?1h")
        delegate.clearPayloads()
        bridge.sendRemoteScroll(direction: .up, steps: 1)
        bridge.sendRemoteScroll(direction: .down, steps: 1)
        XCTAssertEqual(delegate.sentPayloads, ["\u{1B}OA", "\u{1B}OB"])

        // 4. Exit alternate screen -> cleanly restores normal scrollback mode.
        bridge.feed("\u{1B}[?1l\u{1B}[?1049l")
        bridge.refreshScrollState()
        XCTAssertEqual(bridge.scrollState.mode, .normalScrollback)
        XCTAssertTrue(view.isScrollEnabled)
        XCTAssertEqual(view.wheelScrollPanGesture?.isEnabled, false)
    }

    @MainActor
    func testDirectInlineSelectionWorksInMouseReportingTUIAndRestoresScrollingOnDismiss() async throws {
        let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let options = TerminalOptions(termName: "xterm-256color", scrollback: 500)
        let view = PocketshellTerminalView(
            frame: CGRect(x: 0, y: 0, width: 360, height: 320),
            font: font,
            options: options
        )
        view.allowMouseReporting = true
        let delegate = RecordingTerminalViewDelegate()
        view.terminalDelegate = delegate

        let bridge = TerminalViewBridge()
        var allowedLocations: [CGPoint] = []
        bridge.shouldAllowInlineSelectionAt = { location, bounds in
            allowedLocations.append(location)
            return location.x < bounds.midX
        }
        bridge.attach(view)
        view.layoutIfNeeded()

        XCTAssertNotNil(view.shouldAllowInlineSelectionAt)
        XCTAssertEqual(view.shouldAllowInlineSelectionAt?(CGPoint(x: 80, y: 40), view.bounds), true)
        XCTAssertEqual(view.shouldAllowInlineSelectionAt?(CGPoint(x: 280, y: 40), view.bounds), false)
        XCTAssertEqual(allowedLocations.count, 2)

        // Enter mouse-reporting TUI mode (herdr / agy / tmux) with selectable text on row 0.
        bridge.feed("\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1006h")
        bridge.feed("pocketshell-inline-token ready\r\n")
        bridge.refreshScrollState()
        XCTAssertEqual(bridge.scrollState.mode, .mouseWheelReporting)
        XCTAssertEqual(view.wheelScrollPanGesture?.isEnabled, true)

        // Trigger direct inline long-press selection at row 0, left side (on `pocketshell-inline-token`).
        view.beginInlineSelection(at: CGPoint(x: 24, y: 8))
        XCTAssertTrue(view.hasActiveSelection)
        XCTAssertTrue(view.isInlineSelectionActive)
        // Mouse reporting is temporarily bypassed while selecting so remote TUI never hijacks taps.
        XCTAssertFalse(view.allowMouseReporting)
        // SwiftTerm's panSelectionGesture is allowed while selection is active, and scrolling pauses
        // so dragging selection handles never fights with UIScrollView or wheel panning.
        XCTAssertNotNil(view.activeSelectionPanGesture)
        XCTAssertFalse(view.isScrollEnabled)
        XCTAssertEqual(view.wheelScrollPanGesture?.isEnabled, false)

        // Copying clears selection and immediately restores mouse reporting and remote wheel scroll.
        view.copy(nil)
        XCTAssertFalse(view.hasActiveSelection)
        XCTAssertFalse(view.isInlineSelectionActive)
        XCTAssertTrue(view.allowMouseReporting)
        XCTAssertNil(view.activeSelectionPanGesture)
        XCTAssertEqual(view.wheelScrollPanGesture?.isEnabled, true)
        XCTAssertTrue(view.shouldSuppressURLTapAfterSelectionDismissal)

        // Re-selecting and dismissing via clearSelection() also restores remote scrolling cleanly.
        view.beginInlineSelection(at: CGPoint(x: 24, y: 8))
        XCTAssertTrue(view.hasActiveSelection)
        view.clearSelection()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(view.hasActiveSelection)
        XCTAssertFalse(view.isInlineSelectionActive)
        XCTAssertTrue(view.allowMouseReporting)
        XCTAssertEqual(view.wheelScrollPanGesture?.isEnabled, true)
    }

    @MainActor
    func testInlineSelectionEditMenuExposesCopyAndCopiesSelectedTextToPasteboard() throws {
        let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let options = TerminalOptions(termName: "xterm-256color", scrollback: 500)
        let view = PocketshellTerminalView(
            frame: CGRect(x: 0, y: 0, width: 360, height: 320),
            font: font,
            options: options
        )
        view.allowMouseReporting = true
        let bridge = TerminalViewBridge()
        bridge.attach(view)
        view.layoutIfNeeded()

        // Verify modern UIEditMenuInteraction is installed on PocketshellTerminalView.
        let editMenuInteraction = try XCTUnwrap(view.editMenuInteraction)
        XCTAssertTrue(view.interactions.contains(where: { $0 === editMenuInteraction }))

        // Before selection, Copy must not appear in either canPerformAction or the edit menu.
        XCTAssertFalse(view.hasActiveSelection)
        XCTAssertFalse(
            view.canPerformAction(
                #selector(UIResponderStandardEditActions.copy(_:)),
                withSender: nil
            )
        )
        let idleMenu = try XCTUnwrap(view.makeInlineSelectionEditMenu())
        let idleTitles = idleMenu.children.compactMap { ($0 as? UIAction)?.title }
        XCTAssertFalse(idleTitles.contains("Copy"))
        XCTAssertEqual(idleTitles, ["Select All", "Paste"])

        // Feed selectable content and begin inline selection over `pocketshell-inline-token`.
        bridge.feed("\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1006h")
        bridge.feed("pocketshell-inline-token ready\r\n")
        bridge.refreshScrollState()

        view.beginInlineSelection(at: CGPoint(x: 24, y: 8))
        XCTAssertTrue(view.hasActiveSelection)
        XCTAssertTrue(
            view.canPerformAction(
                #selector(UIResponderStandardEditActions.copy(_:)),
                withSender: nil
            )
        )

        // With active selection, Copy must be the very first action in UIEditMenuInteraction
        // (never the stale pre-selection "Paste | Select | Select All" menu).
        let activeMenu = try XCTUnwrap(view.makeInlineSelectionEditMenu())
        let activeActions = activeMenu.children.compactMap { $0 as? UIAction }
        XCTAssertEqual(activeActions.map(\.title), ["Copy", "Select All", "Paste"])

        // Menu target rect must stay clamped within the terminal view bounds.
        let clampedRect = view.inlineSelectionMenuTargetRect(for: CGPoint(x: -50, y: 900))
        XCTAssertGreaterThanOrEqual(clampedRect.minX, view.bounds.minX)
        XCTAssertLessThanOrEqual(clampedRect.maxX, view.bounds.maxX)
        XCTAssertGreaterThanOrEqual(clampedRect.minY, view.bounds.minY)
        XCTAssertGreaterThan(clampedRect.height, 0)

        // Probe whether simulator pasteboard is writable in this test host, then trigger the
        // actual Copy UIAction and verify clipboard extraction + clean selection teardown.
        let probeSentinel = "__pocketshell_copy_probe__"
        UIPasteboard.general.string = probeSentinel
        let pasteboardWritable = (UIPasteboard.general.string == probeSentinel)

        let copyAction = try XCTUnwrap(activeActions.first)
        XCTAssertEqual(copyAction.title, "Copy")
        copyAction.performWithSender(nil, target: nil)

        XCTAssertFalse(view.hasActiveSelection)
        XCTAssertFalse(view.isInlineSelectionActive)
        XCTAssertTrue(view.allowMouseReporting)
        XCTAssertEqual(view.wheelScrollPanGesture?.isEnabled, true)
        if pasteboardWritable {
            XCTAssertEqual(UIPasteboard.general.string, "pocketshell-inline-token")
        }

        // Select All must also activate selection and expose Copy immediately.
        view.selectAll(nil)
        XCTAssertTrue(view.hasActiveSelection)
        XCTAssertTrue(view.isInlineSelectionActive)
        let selectAllMenu = try XCTUnwrap(view.makeInlineSelectionEditMenu())
        XCTAssertEqual(
            selectAllMenu.children.compactMap { ($0 as? UIAction)?.title }.first,
            "Copy"
        )

        view.copy(nil)
        XCTAssertFalse(view.hasActiveSelection)
        XCTAssertTrue(view.allowMouseReporting)
        if pasteboardWritable {
            let copiedAll = UIPasteboard.general.string ?? ""
            XCTAssertTrue(copiedAll.contains("pocketshell-inline-token"))
        }
    }

    @MainActor
    func testApplyThemeSetsHighContrastSelectedTextForegroundAcrossAllCorePresets() throws {
        let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let options = TerminalOptions(termName: "xterm-256color", scrollback: 500)
        let view = PocketshellTerminalView(
            frame: CGRect(x: 0, y: 0, width: 360, height: 320),
            font: font,
            options: options
        )

        for palette in TerminalThemePalette.allPresets {
            SwiftTermHostView.applyTheme(palette, to: view)

            var bgR: CGFloat = 0, bgG: CGFloat = 0, bgB: CGFloat = 0, bgA: CGFloat = 0
            var fgR: CGFloat = 0, fgG: CGFloat = 0, fgB: CGFloat = 0, fgA: CGFloat = 0
            XCTAssertTrue(view.selectedTextBackgroundColor.getRed(&bgR, green: &bgG, blue: &bgB, alpha: &bgA))
            XCTAssertTrue(view.selectedTextForegroundColor.getRed(&fgR, green: &fgG, blue: &fgB, alpha: &fgA))

            XCTAssertEqual(bgR, CGFloat(palette.selection.r) / 255.0, accuracy: 0.005, "\(palette.name) sel bg R")
            XCTAssertEqual(bgG, CGFloat(palette.selection.g) / 255.0, accuracy: 0.005, "\(palette.name) sel bg G")
            XCTAssertEqual(bgB, CGFloat(palette.selection.b) / 255.0, accuracy: 0.005, "\(palette.name) sel bg B")

            XCTAssertEqual(fgR, CGFloat(palette.selectionForeground.r) / 255.0, accuracy: 0.005, "\(palette.name) sel fg R")
            XCTAssertEqual(fgG, CGFloat(palette.selectionForeground.g) / 255.0, accuracy: 0.005, "\(palette.name) sel fg G")
            XCTAssertEqual(fgB, CGFloat(palette.selectionForeground.b) / 255.0, accuracy: 0.005, "\(palette.name) sel fg B")

            // Independent WCAG 2.1 contrast oracle: selected text must meet AA (>= 4.5:1)
            // against its selection fill (rejects SwiftTerm's default black-on-dark-slate ~1.66:1).
            let textContrast = Self.wcagContrastRatio(
                r1: Double(fgR), g1: Double(fgG), b1: Double(fgB),
                r2: Double(bgR), g2: Double(bgG), b2: Double(bgB)
            )
            XCTAssertGreaterThanOrEqual(
                textContrast,
                4.5,
                "\(palette.name) selected text contrast \(textContrast) below WCAG AA 4.5:1"
            )
        }

        // Verify Codable backwards compatibility when legacy persisted JSON omits `selectionForeground`.
        let encoded = try JSONEncoder().encode(TerminalThemePalette.obsidianMint)
        var rawObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        rawObject.removeValue(forKey: "selectionForeground")
        let legacyData = try JSONSerialization.data(withJSONObject: rawObject)
        let decodedLegacy = try JSONDecoder().decode(TerminalThemePalette.self, from: legacyData)
        XCTAssertEqual(decodedLegacy.selectionForeground, TerminalThemePalette.obsidianMint.foreground)
    }

    private static func wcagContrastRatio(
        r1: Double, g1: Double, b1: Double,
        r2: Double, g2: Double, b2: Double
    ) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let l1 = 0.2126 * linearize(r1) + 0.7152 * linearize(g1) + 0.0722 * linearize(b1)
        let l2 = 0.2126 * linearize(r2) + 0.7152 * linearize(g2) + 0.0722 * linearize(b2)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
    #endif
}
