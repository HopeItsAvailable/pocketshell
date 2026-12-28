import Foundation

/// Supported monospace terminal font families.
public enum TerminalFontFamily: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable, Codable {
    case jetBrainsMonoNerd = "jetbrains_mono_nerd"
    case sfMono = "sf_mono"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jetBrainsMonoNerd:
            return "JetBrainsMono Nerd Font"
        case .sfMono:
            return "SF Mono"
        }
    }

    /// PostScript font name from the bundled TTF `name` table (`nid=6`), or `nil` for system SF Mono.
    public var postScriptName: String? {
        switch self {
        case .jetBrainsMonoNerd:
            return "JetBrainsMonoNFM-Regular"
        case .sfMono:
            return nil
        }
    }
}

/// Persisted terminal font-size and font-family preferences backed by `UserDefaults`.
public enum TerminalFontPreferences {
    public static let userDefaultsKey = "pocketshell.terminal.fontSize"
    public static let fontFamilyUserDefaultsKey = "pocketshell.terminal.fontFamily"
    public static let defaultFontSize: Double = 13.0
    public static let defaultFontFamily: TerminalFontFamily = .jetBrainsMonoNerd
    public static let minFontSize: Double = 9.0
    public static let maxFontSize: Double = 32.0

    public static func clamp(_ size: Double) -> Double {
        min(maxFontSize, max(minFontSize, size))
    }

    public static func loadFontSize(from userDefaults: UserDefaults = .standard) -> Double {
        let stored = userDefaults.double(forKey: userDefaultsKey)
        guard stored > 0 else {
            return defaultFontSize
        }
        return clamp(stored)
    }

    public static func saveFontSize(_ size: Double, to userDefaults: UserDefaults = .standard) {
        userDefaults.set(clamp(size), forKey: userDefaultsKey)
    }

    public static func loadFontFamily(from userDefaults: UserDefaults = .standard) -> TerminalFontFamily {
        guard let raw = userDefaults.string(forKey: fontFamilyUserDefaultsKey),
              let family = TerminalFontFamily(rawValue: raw) else {
            return defaultFontFamily
        }
        return family
    }

    public static func saveFontFamily(_ family: TerminalFontFamily, to userDefaults: UserDefaults = .standard) {
        userDefaults.set(family.rawValue, forKey: fontFamilyUserDefaultsKey)
    }
}

/// Captured plain-text snapshot of the terminal viewport and recent scrollback for 1-finger copy.
public struct TerminalTextSnapshot: Equatable, Sendable {
    public let visibleText: String
    public let scrollbackText: String

    public init(visibleText: String, scrollbackText: String) {
        self.visibleText = visibleText
        self.scrollbackText = scrollbackText
    }
}

/// Pure-Swift terminal buffer line unwrapper for native Copy Screen Sheet extraction.
public enum TerminalTextExtractor {
    public struct LineRow: Equatable, Sendable {
        public let text: String
        public let isWrapped: Bool

        public init(text: String, isWrapped: Bool) {
            self.text = text
            self.isWrapped = isWrapped
        }
    }

    /// Reconstructs logical lines by joining soft-wrapped rows (`isWrapped == true`) onto the
    /// preceding line, trimming trailing padding spaces on each logical line, and dropping trailing
    /// empty rows.
    public static func unwrapLines(_ rows: [LineRow]) -> String {
        guard !rows.isEmpty else { return "" }

        var logicalLines: [String] = []
        for row in rows {
            if row.isWrapped, !logicalLines.isEmpty {
                logicalLines[logicalLines.count - 1].append(row.text)
            } else {
                logicalLines.append(row.text)
            }
        }

        var trimmedLines = logicalLines.map { line -> String in
            var copy = line
            while copy.last == " " || copy.last == "\0" {
                copy.removeLast()
            }
            return copy
        }

        while trimmedLines.last?.isEmpty == true {
            trimmedLines.removeLast()
        }

        return trimmedLines.joined(separator: "\n")
    }

    public static func visibleRows(
        from allRows: [LineRow],
        yDisp: Int,
        visibleRowCount: Int
    ) -> [LineRow] {
        guard !allRows.isEmpty, visibleRowCount > 0 else { return [] }
        let start = min(max(0, yDisp), max(0, allRows.count - visibleRowCount))
        let end = min(allRows.count, start + visibleRowCount)
        return Array(allRows[start..<end])
    }
}

#if canImport(UIKit) && canImport(SwiftUI)
import Observation
import SwiftTerm
import SwiftUI
import UIKit

public extension TerminalFontPreferences {
    /// Resolves a `UIFont` for the requested terminal font family and point size, falling back
    /// safely to `UIFont.monospacedSystemFont` if the bundled font is unavailable.
    static func resolveUIFont(
        family: TerminalFontFamily,
        size: Double
    ) -> UIFont {
        let clamped = CGFloat(clamp(size))
        if let psName = family.postScriptName,
           let custom = UIFont(name: psName, size: clamped) {
            return custom
        }
        return UIFont.monospacedSystemFont(ofSize: clamped, weight: .regular)
    }
}

/// Imperative bridge allowing SwiftUI parents to feed PTY bytes, control focus, synchronize
/// keyboard visibility, capture screen text, and synchronize scrolling & scrollbar state on
/// `SwiftTerm.TerminalView`.
@MainActor
@Observable
public final class TerminalViewBridge {
    @ObservationIgnored
    internal var terminalView: PocketshellTerminalView?
    @ObservationIgnored
    private var pendingChunks: [Data] = []
    @ObservationIgnored
    private var currentFontFamily: TerminalFontFamily = TerminalFontPreferences.defaultFontFamily

    /// Live scroll metrics for rendering and scrubbing a finger-friendly scrollbar overlay.
    public private(set) var scrollState: TerminalScrollState = .idle

    /// Synchronized keyboard visibility state kept accurate across responder transitions and
    /// explicit `focusKeyboard()` / `dismissKeyboard()` calls.
    public private(set) var isKeyboardVisible: Bool = false

    /// Notified whenever `isKeyboardVisible` transitions.
    @ObservationIgnored
    public var onKeyboardVisibilityChange: (@MainActor (Bool) -> Void)?

    public init() {}

    public var isKeyboardFocused: Bool {
        if let terminalView {
            return terminalView.isFirstResponder
        }
        return isKeyboardVisible
    }

    public func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        if let terminalView {
            terminalView.feed(byteArray: ArraySlice(data))
            terminalView.scheduleScrollStatePublish()
        } else {
            pendingChunks.append(data)
        }
    }

    public func feed(_ text: String) {
        guard !text.isEmpty else { return }
        feed(Data(text.utf8))
    }

    public func focusKeyboard() {
        if let terminalView {
            _ = terminalView.becomeFirstResponder()
        }
        updateKeyboardVisibility(true)
    }

    public func dismissKeyboard() {
        if let terminalView {
            _ = terminalView.resignFirstResponder()
        }
        updateKeyboardVisibility(false)
    }

    /// Synchronizes keyboard visibility from external UIKit keyboard notifications (e.g. system dismiss).
    public func syncKeyboardVisibility(_ visible: Bool) {
        updateKeyboardVisibility(visible)
    }

    public func setSelectionMode(_ enabled: Bool) {
        terminalView?.setSelectionModeEnabled(enabled)
    }

    public func applyFontSize(_ size: Double) {
        applyFont(family: currentFontFamily, size: size)
    }

    internal func syncFontFamily(_ family: TerminalFontFamily) {
        currentFontFamily = family
    }

    public func applyFont(family: TerminalFontFamily, size: Double) {
        currentFontFamily = family
        let clamped = TerminalFontPreferences.clamp(size)
        guard let terminalView else { return }
        let targetFont = TerminalFontPreferences.resolveUIFont(family: family, size: clamped)
        if terminalView.font.fontName != targetFont.fontName
            || abs(Double(terminalView.font.pointSize) - clamped) >= 0.01 {
            terminalView.font = targetFont
            terminalView.scheduleScrollStatePublish()
        }
    }

    /// Captures unwrapped plain text of the visible viewport and recent scrollback for 1-finger copy.
    public func captureTextSnapshot(maxScrollbackLines: Int = 300) -> TerminalTextSnapshot {
        guard let terminal = terminalView?.getTerminal() else {
            return TerminalTextSnapshot(visibleText: "", scrollbackText: "")
        }

        let totalCols = max(0, terminal.cols)
        let visibleRowCount = max(0, terminal.rows)
        let baseIndex = terminal.buffer.totalLinesTrimmed
        let maxScan = SwiftTermHostView.scrollbackLines + visibleRowCount + 200

        var allRows: [TerminalTextExtractor.LineRow] = []
        var rowIndex = baseIndex
        var scanned = 0
        while scanned < maxScan, let bufferLine = terminal.getScrollInvariantLine(row: rowIndex) {
            let colLimit = min(totalCols, bufferLine.count)
            var lineText = ""
            lineText.reserveCapacity(colLimit)
            for col in 0..<colLimit {
                let cell = bufferLine[col]
                if cell.width == 0 { continue }
                let ch = terminal.getCharacter(for: cell)
                lineText.append(ch == "\0" ? " " : ch)
            }
            allRows.append(TerminalTextExtractor.LineRow(text: lineText, isWrapped: bufferLine.isWrapped))
            rowIndex += 1
            scanned += 1
        }

        let clampedScrollbackCount = max(visibleRowCount, maxScrollbackLines)
        let scrollbackSlice = allRows.count > clampedScrollbackCount
            ? Array(allRows.suffix(clampedScrollbackCount))
            : allRows
        let visibleSlice = TerminalTextExtractor.visibleRows(
            from: allRows,
            yDisp: terminal.buffer.yDisp,
            visibleRowCount: visibleRowCount
        )

        return TerminalTextSnapshot(
            visibleText: TerminalTextExtractor.unwrapLines(visibleSlice),
            scrollbackText: TerminalTextExtractor.unwrapLines(scrollbackSlice)
        )
    }

    private func updateKeyboardVisibility(_ visible: Bool) {
        guard isKeyboardVisible != visible else { return }
        isKeyboardVisible = visible
        onKeyboardVisibilityChange?(visible)
    }

    /// Scrubs normal scrollback to a normalized position in `0.0` (oldest top) ... `1.0` (live bottom).
    public func scroll(toPosition position: Double) {
        guard let terminalView, position.isFinite else { return }
        let clamped = min(1.0, max(0.0, position))
        let snapped: Double
        if clamped <= 0.005 {
            snapped = 0.0
        } else if clamped >= 0.995 {
            snapped = 1.0
        } else {
            snapped = clamped
        }
        terminalView.scroll(toPosition: snapped)
        publishScrollState(terminalView.snapshotScrollState(positionOverride: snapped))
    }

    /// Sends discrete mouse-wheel or alternate-screen arrow scroll steps to the active terminal.
    public func sendRemoteScroll(direction: TerminalScrollDirection, steps: Int = 1) {
        terminalView?.sendRemoteScroll(direction: direction, steps: steps, at: nil)
    }

    /// Re-reads scrollback and mouse/alternate-screen state from the attached terminal view.
    public func refreshScrollState(positionOverride: Double? = nil) {
        guard let terminalView else {
            publishScrollState(.idle)
            return
        }
        publishScrollState(terminalView.snapshotScrollState(positionOverride: positionOverride))
    }

    public func clearPendingOutput() {
        pendingChunks.removeAll()
    }

    public func reset() {
        terminalView?.onScrollStateChange = nil
        terminalView?.onFirstResponderChange = nil
        terminalView?.resignFirstResponder()
        pendingChunks.removeAll()
        terminalView = nil
        scrollState = .idle
        updateKeyboardVisibility(false)
    }

    public func currentSize() -> TerminalSize {
        guard let terminal = terminalView?.getTerminal() else {
            return .defaultSize
        }
        return TerminalSize(cols: terminal.cols, rows: terminal.rows)
    }

    internal func publishScrollState(_ next: TerminalScrollState) {
        guard !scrollState.isApproximatelyEqual(to: next) else { return }
        scrollState = next
    }

    internal func attach(_ view: PocketshellTerminalView) {
        self.terminalView = view
        view.onScrollStateChange = { [weak self] state in
            self?.publishScrollState(state)
        }
        view.onFirstResponderChange = { [weak self] isFirstResponder in
            self?.updateKeyboardVisibility(isFirstResponder)
        }
        if !pendingChunks.isEmpty {
            let queued = pendingChunks
            pendingChunks.removeAll()
            for chunk in queued {
                view.feed(byteArray: ArraySlice(chunk))
            }
        }
        view.scheduleScrollStatePublish()
    }
}

/// `SwiftTerm.TerminalView` subclass tailored for iPhone touch scrolling:
/// - Single-finger vertical swipes smoothly scroll local scrollback in normal mode without
///   accidental text selection or copy/paste popups.
/// - In mouse-reporting TUIs (`tmux`, `herdr`, `agy`), suppresses SwiftTerm's left-button
///   drag-selection pan gesture and translates single-finger vertical swipes into discrete
///   mouse-wheel events (`button 4`/`5`, encoded in the active protocol such as SGR `<64`/`<65`).
/// - In alternate-screen apps without mouse reporting (`less`, `man`), falls back to Up/Down
///   cursor keys respecting `applicationCursor`.
/// - Publishes live scroll metrics to `TerminalViewBridge` for the right-edge draggable scrollbar.
@MainActor
internal final class PocketshellTerminalView: TerminalView {
    var onScrollStateChange: (@MainActor (TerminalScrollState) -> Void)?
    var onFirstResponderChange: (@MainActor (Bool) -> Void)?

    private var isConfiguredForPocketshell = false
    private var isScrollPublishScheduled = false
    private var wheelAccumulator = TerminalWheelScrollAccumulator()
    internal private(set) var wheelScrollPanGesture: UIPanGestureRecognizer?
    private var wheelScrollDelegate: WheelScrollGestureDelegate?
    private var builtInLongPressRecognizers: [UILongPressGestureRecognizer] = []

    override init(frame: CGRect, font: UIFont? = nil, options: TerminalOptions) {
        super.init(frame: frame, font: font, options: options)
        configurePocketshellInteraction()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configurePocketshellInteraction()
    }

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            onFirstResponderChange?(true)
        }
        return didBecome
    }

    override func resignFirstResponder() -> Bool {
        let didResign = super.resignFirstResponder()
        if didResign {
            onFirstResponderChange?(false)
        }
        return didResign
    }

    func setSelectionModeEnabled(_ enabled: Bool) {
        for recognizer in builtInLongPressRecognizers {
            recognizer.isEnabled = enabled
        }
        if !enabled {
            dismissAccidentalSelectionIfNeeded()
        }
    }

    var currentScrollMode: TerminalScrollMode {
        let terminal = getTerminal()
        return TerminalScrollMode.resolve(
            allowMouseReporting: allowMouseReporting,
            isMouseReportingEnabled: terminal.mouseMode != .off,
            isAlternateBuffer: terminal.isCurrentBufferAlternate
        )
    }

    private func configurePocketshellInteraction() {
        showsVerticalScrollIndicator = false
        // Remove SwiftTerm's built-in gray keyboard accessory bar so Pocketshell's
        // ExtraKeysDrawerView is the sole accessory bar above the iOS keyboard.
        inputAccessoryView = nil

        // Disable SwiftTerm's 0.7s long-press context menu (conflicts with HoldArrowTrackpadOverlay
        // and triggers accidental Select/Copy/Paste during slow thumb scrolls) and any SwiftTerm
        // pan recognizers that hijack single-finger vertical scrolling.
        for recognizer in gestureRecognizers ?? [] {
            if let longPress = recognizer as? UILongPressGestureRecognizer {
                longPress.isEnabled = false
                builtInLongPressRecognizers.append(longPress)
            } else if type(of: recognizer) == UIPanGestureRecognizer.self {
                recognizer.isEnabled = false
            }
        }

        let wheelPan = UIPanGestureRecognizer(
            target: self,
            action: #selector(handleWheelPan(_:))
        )
        wheelPan.minimumNumberOfTouches = 1
        wheelPan.maximumNumberOfTouches = 1
        wheelPan.cancelsTouchesInView = true
        let delegate = WheelScrollGestureDelegate(terminalView: self)
        wheelPan.delegate = delegate
        wheelScrollDelegate = delegate
        wheelScrollPanGesture = wheelPan
        super.addGestureRecognizer(wheelPan)

        panGestureRecognizer.addTarget(
            self,
            action: #selector(handleScrollViewPanStateChange(_:))
        )

        isConfiguredForPocketshell = true
        updateScrollInteractionMode()
    }

    override func addGestureRecognizer(_ gestureRecognizer: UIGestureRecognizer) {
        if isConfiguredForPocketshell {
            // Block SwiftTerm's dynamically added `panMouseGesture` (mouse-drag selection) and
            // `panSelectionGesture` (hijacks single-finger vertical scroll) while preserving
            // UIKit scroll-view recognizers, pinch-to-zoom, taps, and our `wheelScrollPanGesture`.
            if type(of: gestureRecognizer) == UIPanGestureRecognizer.self,
               gestureRecognizer !== wheelScrollPanGesture {
                return
            }
        }
        super.addGestureRecognizer(gestureRecognizer)
    }

    override var contentOffset: CGPoint {
        didSet {
            if isConfiguredForPocketshell {
                scheduleScrollStatePublish()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isConfiguredForPocketshell {
            scheduleScrollStatePublish()
        }
    }

    override func mouseModeChanged(source: Terminal) {
        // Intentionally omit `super.mouseModeChanged(source:)` so SwiftTerm 1.21.0 never installs
        // its left-button drag-selection `panMouseGesture`. Single-finger vertical swipes are
        // routed through `wheelScrollPanGesture` as mouse-wheel events instead.
        // Guard against re-entrant `Terminal.init` -> `Terminal.setup()` callbacks while
        // `TerminalView.terminal` is still nil during `super.init(...)`.
        guard isConfiguredForPocketshell else { return }
        updateScrollInteractionMode()
        scheduleScrollStatePublish()
    }

    override func bufferActivated(source: Terminal) {
        super.bufferActivated(source: source)
        guard isConfiguredForPocketshell else { return }
        updateScrollInteractionMode()
        scheduleScrollStatePublish()
    }

    override func scrolled(source terminal: Terminal, yDisp: Int) {
        super.scrolled(source: terminal, yDisp: yDisp)
        scheduleScrollStatePublish()
    }

    override func linefeed(source: Terminal) {
        super.linefeed(source: source)
        scheduleScrollStatePublish()
    }

    func updateScrollInteractionMode() {
        guard isConfiguredForPocketshell else { return }
        let mode = currentScrollMode
        let isLocalScroll = !mode.isRemoteScroll
        if isScrollEnabled != isLocalScroll {
            isScrollEnabled = isLocalScroll
        }
        wheelScrollPanGesture?.isEnabled = mode.isRemoteScroll
        if isLocalScroll {
            wheelAccumulator.reset()
        }
    }

    func snapshotScrollState(positionOverride: Double? = nil) -> TerminalScrollState {
        let mode = currentScrollMode
        let position = resolvedScrollPosition(positionOverride: positionOverride)
        let thumbProportion = mode.isRemoteScroll ? 0.25 : scrollThumbsize
        return TerminalScrollState(
            mode: mode,
            position: canScroll ? position : 1.0,
            thumbProportion: thumbProportion,
            canScroll: canScroll
        )
    }

    private func resolvedScrollPosition(positionOverride: Double?) -> Double {
        if let positionOverride, positionOverride.isFinite {
            return positionOverride
        }
        guard canScroll else { return 1.0 }
        if isTracking || isDecelerating {
            let maxOffsetY = max(0, contentSize.height - bounds.height + adjustedContentInset.bottom)
            if maxOffsetY > 0 {
                return Double(min(max(contentOffset.y, 0), maxOffsetY) / maxOffsetY)
            }
        }
        return scrollPosition
    }

    func scheduleScrollStatePublish() {
        guard isConfiguredForPocketshell, !isScrollPublishScheduled else { return }
        isScrollPublishScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isScrollPublishScheduled = false
            self.updateScrollInteractionMode()
            self.onScrollStateChange?(self.snapshotScrollState())
        }
    }

    func sendRemoteScroll(
        direction: TerminalScrollDirection,
        steps: Int = 1,
        at point: CGPoint? = nil
    ) {
        let count = max(0, steps)
        guard count > 0 else { return }

        let mode = currentScrollMode
        let terminal = getTerminal()
        guard terminal.cols > 0, terminal.rows > 0 else { return }

        switch mode {
        case .mouseWheelReporting:
            let cellSize = estimatedCellSize(for: terminal)
            let targetPoint = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
            let grid = TerminalScrollEncoder.clampedGridCoordinate(
                point: targetPoint,
                bounds: bounds,
                cellSize: cellSize,
                cols: terminal.cols,
                rows: terminal.rows
            )
            let scale = window?.screen.scale ?? traitCollection.displayScale
            let safeScale = scale > 0 ? scale : 2.0
            let pixelX = max(0, Int(((targetPoint.x - bounds.minX) * safeScale).rounded()))
            let pixelY = max(0, Int(((targetPoint.y - bounds.minY) * safeScale).rounded()))
            let button = TerminalScrollEncoder.mouseWheelButton(for: direction)
            let flags = terminal.encodeButton(
                button: button,
                release: false,
                shift: false,
                meta: false,
                control: false
            )
            for _ in 0..<count {
                terminal.sendEvent(
                    buttonFlags: flags,
                    x: grid.col,
                    y: grid.row,
                    pixelX: pixelX,
                    pixelY: pixelY
                )
            }
        case .alternateScreenArrows:
            let sequence = TerminalScrollEncoder.alternateScrollArrowSequence(
                direction: direction,
                applicationCursor: terminal.applicationCursor
            )
            for _ in 0..<count {
                send(txt: sequence)
            }
        case .normalScrollback:
            let lines = max(1, count * 3)
            switch direction {
            case .up:
                scrollUp(lines: lines)
            case .down:
                scrollDown(lines: lines)
            }
            scheduleScrollStatePublish()
        }
    }

    private func estimatedCellSize(for terminal: Terminal) -> CGSize {
        let optimal = getOptimalFrameSize()
        let cols = max(1, terminal.cols)
        let rows = max(1, terminal.rows)
        let width = optimal.width > 0
            ? optimal.width / CGFloat(cols)
            : bounds.width / CGFloat(cols)
        let height = optimal.height > 0
            ? optimal.height / CGFloat(rows)
            : bounds.height / CGFloat(rows)
        return CGSize(width: max(1, width), height: max(1, height))
    }

    private func dismissAccidentalSelectionIfNeeded() {
        if hasActiveSelection {
            clearSelection()
        }
    }

    @objc private func handleScrollViewPanStateChange(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began || gesture.state == .changed {
            dismissAccidentalSelectionIfNeeded()
        }
        if gesture.state == .changed || gesture.state == .ended || gesture.state == .cancelled {
            scheduleScrollStatePublish()
        }
    }

    @objc private func handleWheelPan(_ gesture: UIPanGestureRecognizer) {
        guard currentScrollMode.isRemoteScroll else {
            wheelAccumulator.reset()
            return
        }

        switch gesture.state {
        case .began:
            dismissAccidentalSelectionIfNeeded()
            wheelAccumulator.reset()
        case .changed:
            let translationY = gesture.translation(in: self).y
            gesture.setTranslation(.zero, in: self)
            let cellHeight = Double(estimatedCellSize(for: getTerminal()).height)
            let stepPoints = max(14.0, cellHeight)
            let steps = wheelAccumulator.consume(deltaY: Double(translationY), stepPoints: stepPoints)
            guard !steps.isEmpty else { return }
            let location = gesture.location(in: self)
            for direction in steps {
                sendRemoteScroll(direction: direction, steps: 1, at: location)
            }
        case .ended, .cancelled, .failed:
            wheelAccumulator.reset()
        default:
            break
        }
    }
}

@MainActor
private final class WheelScrollGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var terminalView: PocketshellTerminalView?

    init(terminalView: PocketshellTerminalView) {
        self.terminalView = terminalView
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let terminalView,
              let pan = gestureRecognizer as? UIPanGestureRecognizer,
              terminalView.currentScrollMode.isRemoteScroll,
              pan.numberOfTouches == 1 else {
            return false
        }
        let translation = pan.translation(in: terminalView)
        let velocity = pan.velocity(in: terminalView)
        return TerminalScrollEncoder.shouldBeginVerticalWheelPan(
            translation: translation,
            velocity: velocity
        )
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }
}

/// SwiftUI `UIViewRepresentable` wrapping `SwiftTerm.TerminalView` with truecolor, UTF-8,
/// mouse reporting, 5,000-line scrollback, pinch-to-zoom font size persistence, obsidian/mint
/// theme support, and multi-line wrapped URL tap detection routed to a confirmation handler.
///
/// Never calls `UIApplication.shared.open` directly.
public struct SwiftTermHostView: UIViewRepresentable {
    public static let scrollbackLines = 5_000

    public let bridge: TerminalViewBridge
    public let theme: TerminalThemePalette
    public let userDefaults: UserDefaults
    public let onSendData: @MainActor (Data) -> Void
    public let onResize: @MainActor (TerminalSize) -> Void
    public let onURLTap: @MainActor (DetectedURLMatch) -> Void
    public let onTitleChange: (@MainActor (String) -> Void)?
    public let onFontSizeChange: (@MainActor (Double) -> Void)?

    public init(
        bridge: TerminalViewBridge,
        theme: TerminalThemePalette = .obsidianMint,
        userDefaults: UserDefaults = .standard,
        onSendData: @escaping @MainActor (Data) -> Void,
        onResize: @escaping @MainActor (TerminalSize) -> Void,
        onURLTap: @escaping @MainActor (DetectedURLMatch) -> Void,
        onTitleChange: (@MainActor (String) -> Void)? = nil,
        onFontSizeChange: (@MainActor (Double) -> Void)? = nil
    ) {
        self.bridge = bridge
        self.theme = theme
        self.userDefaults = userDefaults
        self.onSendData = onSendData
        self.onResize = onResize
        self.onURLTap = onURLTap
        self.onTitleChange = onTitleChange
        self.onFontSizeChange = onFontSizeChange
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            bridge: bridge,
            userDefaults: userDefaults,
            onSendData: onSendData,
            onResize: onResize,
            onURLTap: onURLTap,
            onTitleChange: onTitleChange,
            onFontSizeChange: onFontSizeChange
        )
    }

    public func makeUIView(context: Context) -> TerminalView {
        let fontSize = TerminalFontPreferences.loadFontSize(from: userDefaults)
        let fontFamily = TerminalFontPreferences.loadFontFamily(from: userDefaults)
        let resolvedFont = TerminalFontPreferences.resolveUIFont(family: fontFamily, size: fontSize)
        let terminalView: PocketshellTerminalView
        if let existingView = bridge.terminalView {
            if existingView.superview != nil {
                existingView.removeFromSuperview()
            }
            if existingView.font.fontName != resolvedFont.fontName
                || abs(Double(existingView.font.pointSize) - fontSize) >= 0.01 {
                existingView.font = resolvedFont
            }
            terminalView = existingView
        } else {
            let options = TerminalOptions(
                termName: "xterm-256color",
                scrollback: Self.scrollbackLines
            )

            let newView = PocketshellTerminalView(frame: .zero, font: resolvedFont, options: options)
            newView.allowMouseReporting = true
            newView.linkReporting = .none
            newView.keyboardAppearance = .dark
            newView.autocorrectionType = .no
            newView.autocapitalizationType = .none
            newView.spellCheckingType = .no
            newView.smartQuotesType = .no
            newView.smartDashesType = .no
            newView.smartInsertDeleteType = .no
            newView.inputAccessoryView = nil
            newView.updateScrollInteractionMode()
            terminalView = newView
        }

        terminalView.inputAccessoryView = nil
        terminalView.terminalDelegate = context.coordinator

        applyTheme(theme, to: terminalView)
        context.coordinator.appliedThemeID = theme.id
        context.coordinator.baseFontSize = CGFloat(fontSize)
        context.coordinator.terminalView = terminalView
        context.coordinator.bridge = bridge

        let pinchGesture = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )
        pinchGesture.delegate = context.coordinator
        terminalView.addGestureRecognizer(pinchGesture)
        context.coordinator.pinchGestureRecognizer = pinchGesture

        let urlTapGesture = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleURLTap(_:))
        )
        urlTapGesture.numberOfTapsRequired = 1
        urlTapGesture.cancelsTouchesInView = false
        urlTapGesture.delegate = context.coordinator
        terminalView.addGestureRecognizer(urlTapGesture)
        context.coordinator.urlTapGestureRecognizer = urlTapGesture

        bridge.syncFontFamily(fontFamily)
        bridge.attach(terminalView)
        terminalView.setNeedsDisplay()
        return terminalView
    }

    public static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
        if let pinchGesture = coordinator.pinchGestureRecognizer {
            uiView.removeGestureRecognizer(pinchGesture)
            coordinator.pinchGestureRecognizer = nil
        }
        if let urlTapGesture = coordinator.urlTapGestureRecognizer {
            uiView.removeGestureRecognizer(urlTapGesture)
            coordinator.urlTapGestureRecognizer = nil
        }
        if (uiView.terminalDelegate as AnyObject?) === coordinator {
            uiView.resignFirstResponder()
            uiView.terminalDelegate = nil
        }
        coordinator.terminalView = nil
    }

    public func updateUIView(_ uiView: TerminalView, context: Context) {
        context.coordinator.onSendData = onSendData
        context.coordinator.onResize = onResize
        context.coordinator.onURLTap = onURLTap
        context.coordinator.onTitleChange = onTitleChange
        context.coordinator.onFontSizeChange = onFontSizeChange
        context.coordinator.terminalView = uiView
        context.coordinator.bridge = bridge

        if context.coordinator.appliedThemeID != theme.id {
            applyTheme(theme, to: uiView)
            context.coordinator.appliedThemeID = theme.id
        }
        if let pocketshellView = uiView as? PocketshellTerminalView {
            bridge.attach(pocketshellView)
        }
    }

    private func applyTheme(_ palette: TerminalThemePalette, to terminalView: TerminalView) {
        let bg = palette.background.uiColor
        let fg = palette.foreground.uiColor
        let cursor = palette.cursor.uiColor
        let selection = palette.selection.uiColor

        terminalView.backgroundColor = bg
        terminalView.nativeBackgroundColor = bg
        terminalView.nativeForegroundColor = fg
        terminalView.caretColor = cursor
        terminalView.selectedTextBackgroundColor = selection
        terminalView.installColors(palette.swiftTermAnsiColors)
    }

    @MainActor
    public final class Coordinator: NSObject, TerminalViewDelegate, UIGestureRecognizerDelegate {
        let userDefaults: UserDefaults
        weak var bridge: TerminalViewBridge?
        var onSendData: @MainActor (Data) -> Void
        var onResize: @MainActor (TerminalSize) -> Void
        var onURLTap: @MainActor (DetectedURLMatch) -> Void
        var onTitleChange: (@MainActor (String) -> Void)?
        var onFontSizeChange: (@MainActor (Double) -> Void)?

        weak var terminalView: TerminalView?
        weak var pinchGestureRecognizer: UIPinchGestureRecognizer?
        weak var urlTapGestureRecognizer: UITapGestureRecognizer?
        var appliedThemeID: String?
        var baseFontSize: CGFloat = CGFloat(TerminalFontPreferences.defaultFontSize)
        private var pinchStartFontSize: CGFloat = CGFloat(TerminalFontPreferences.defaultFontSize)

        init(
            bridge: TerminalViewBridge,
            userDefaults: UserDefaults,
            onSendData: @escaping @MainActor (Data) -> Void,
            onResize: @escaping @MainActor (TerminalSize) -> Void,
            onURLTap: @escaping @MainActor (DetectedURLMatch) -> Void,
            onTitleChange: (@MainActor (String) -> Void)?,
            onFontSizeChange: (@MainActor (Double) -> Void)?
        ) {
            self.bridge = bridge
            self.userDefaults = userDefaults
            self.onSendData = onSendData
            self.onResize = onResize
            self.onURLTap = onURLTap
            self.onTitleChange = onTitleChange
            self.onFontSizeChange = onFontSizeChange
        }

        // MARK: - Gestures

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard let terminalView else { return }

            switch gesture.state {
            case .began:
                pinchStartFontSize = terminalView.font.pointSize
            case .changed:
                let scaled = Double(pinchStartFontSize * gesture.scale)
                let clamped = TerminalFontPreferences.clamp(scaled)
                let rounded = (clamped * 2.0).rounded() / 2.0
                if abs(Double(terminalView.font.pointSize) - rounded) >= 0.5 {
                    let family = TerminalFontPreferences.loadFontFamily(from: userDefaults)
                    terminalView.font = TerminalFontPreferences.resolveUIFont(
                        family: family,
                        size: rounded
                    )
                    baseFontSize = CGFloat(rounded)
                }
            case .ended, .cancelled:
                let finalSize = TerminalFontPreferences.clamp(Double(terminalView.font.pointSize))
                TerminalFontPreferences.saveFontSize(finalSize, to: userDefaults)
                baseFontSize = CGFloat(finalSize)
                onFontSizeChange?(finalSize)
            default:
                break
            }
        }

        @objc func handleURLTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended,
                  let terminalView,
                  terminalView.bounds.width > 0,
                  terminalView.bounds.height > 0 else {
                return
            }

            let terminal = terminalView.getTerminal()
            let totalRows = terminal.rows
            let totalCols = terminal.cols
            guard totalRows > 0, totalCols > 0 else { return }

            let optimalFrame = terminalView.getOptimalFrameSize()
            let cellWidth = optimalFrame.width > 0
                ? optimalFrame.width / CGFloat(totalCols)
                : terminalView.bounds.width / CGFloat(totalCols)
            let cellHeight = optimalFrame.height > 0
                ? optimalFrame.height / CGFloat(totalRows)
                : terminalView.bounds.height / CGFloat(totalRows)
            guard cellWidth > 0, cellHeight > 0 else { return }

            let location = gesture.location(in: terminalView)
            let tappedCol = Int(floor(location.x / cellWidth))
            let bufferRow = Int(floor(location.y / cellHeight))
            guard tappedCol >= 0, tappedCol < totalCols, bufferRow >= 0 else {
                return
            }

            let scrollInvariantTappedRow = terminal.buffer.totalLinesTrimmed + bufferRow
            guard terminal.getScrollInvariantLine(row: scrollInvariantTappedRow) != nil else {
                return
            }

            let contextRadius = 6
            var startRow = scrollInvariantTappedRow
            while let currentLine = terminal.getScrollInvariantLine(row: startRow),
                  currentLine.isWrapped,
                  terminal.getScrollInvariantLine(row: startRow - 1) != nil {
                startRow -= 1
            }
            for _ in 0..<contextRadius {
                guard startRow > 0,
                      terminal.getScrollInvariantLine(row: startRow - 1) != nil else {
                    break
                }
                startRow -= 1
            }

            var endRow = scrollInvariantTappedRow
            while let nextLine = terminal.getScrollInvariantLine(row: endRow + 1),
                  nextLine.isWrapped {
                endRow += 1
            }
            for _ in 0..<contextRadius {
                guard terminal.getScrollInvariantLine(row: endRow + 1) != nil else {
                    break
                }
                endRow += 1
            }

            var snapshots: [TerminalRowSnapshot] = []
            snapshots.reserveCapacity(endRow - startRow + 1)

            for rowIndex in startRow...endRow {
                guard let bufferLine = terminal.getScrollInvariantLine(row: rowIndex) else {
                    snapshots.append(TerminalRowSnapshot(text: "", isWrappedFromPrevious: false))
                    continue
                }
                snapshots.append(
                    makeRowSnapshot(
                        from: bufferLine,
                        terminal: terminal,
                        totalCols: totalCols
                    )
                )
            }

            if let match = WrappedURLDetector.detectURL(
                in: snapshots,
                tappedRow: scrollInvariantTappedRow - startRow,
                tappedColumn: tappedCol
            ) {
                onURLTap(match)
            }
        }

        private func makeRowSnapshot(
            from bufferLine: BufferLine,
            terminal: Terminal,
            totalCols: Int
        ) -> TerminalRowSnapshot {
            let colLimit = min(totalCols, bufferLine.count)
            var rowText = ""
            var charCount = 0
            var columnToCharIndex: [Int] = []
            columnToCharIndex.reserveCapacity(colLimit)
            var osc8Payloads: [Int: String] = [:]

            for col in 0..<colLimit {
                let cell = bufferLine[col]
                if let payload = cell.getPayload() as? String {
                    osc8Payloads[col] = payload
                }

                if cell.width == 0 {
                    columnToCharIndex.append(charCount > 0 ? charCount - 1 : -1)
                    continue
                }

                let charIndex = charCount
                let ch = terminal.getCharacter(for: cell)
                rowText.append(ch == "\0" ? " " : ch)
                charCount += 1
                columnToCharIndex.append(charIndex)
            }

            return TerminalRowSnapshot(
                text: rowText,
                isWrappedFromPrevious: bufferLine.isWrapped,
                columnToCharacterIndex: columnToCharIndex,
                osc8Payloads: osc8Payloads
            )
        }

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        // MARK: - TerminalViewDelegate (nonisolated -> MainActor)

        public nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            let size = TerminalSize(cols: newCols, rows: newRows)
            Task { @MainActor [weak self] in
                self?.onResize(size)
            }
        }

        public nonisolated func setTerminalTitle(source: TerminalView, title: String) {
            Task { @MainActor [weak self] in
                self?.onTitleChange?(title)
            }
        }

        public nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        public nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            let payload = Data(data)
            Task { @MainActor [weak self] in
                self?.onSendData(payload)
            }
        }

        public nonisolated func scrolled(source: TerminalView, position: Double) {
            Task { @MainActor [weak self] in
                self?.bridge?.refreshScrollState(positionOverride: position)
            }
        }

        public nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}

        public nonisolated func bell(source: TerminalView) {}

        public nonisolated func clipboardCopy(source: TerminalView, content: Data) {
            guard let text = String(data: content, encoding: .utf8) else { return }
            Task { @MainActor in
                UIPasteboard.general.string = text
            }
        }

        public nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

        public nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
#endif
