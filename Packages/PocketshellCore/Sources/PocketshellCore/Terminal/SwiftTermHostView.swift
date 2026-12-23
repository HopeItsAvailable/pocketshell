import Foundation

/// Persisted terminal font-size preferences backed by `UserDefaults`.
public enum TerminalFontPreferences {
    public static let userDefaultsKey = "pocketshell.terminal.fontSize"
    public static let defaultFontSize: Double = 13.0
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
}

#if canImport(UIKit) && canImport(SwiftUI)
import SwiftTerm
import SwiftUI
import UIKit

/// Imperative bridge allowing SwiftUI parents to feed PTY bytes and control focus on `SwiftTerm.TerminalView`.
@MainActor
public final class TerminalViewBridge {
    fileprivate weak var terminalView: TerminalView?
    private var pendingChunks: [Data] = []

    public init() {}

    public func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        if let terminalView {
            terminalView.feed(byteArray: ArraySlice(data))
        } else {
            pendingChunks.append(data)
        }
    }

    public func feed(_ text: String) {
        guard !text.isEmpty else { return }
        feed(Data(text.utf8))
    }

    public func focusKeyboard() {
        _ = terminalView?.becomeFirstResponder()
    }

    public func dismissKeyboard() {
        _ = terminalView?.resignFirstResponder()
    }

    public func currentSize() -> TerminalSize {
        guard let terminal = terminalView?.getTerminal() else {
            return .defaultSize
        }
        return TerminalSize(cols: terminal.cols, rows: terminal.rows)
    }

    fileprivate func attach(_ view: TerminalView) {
        self.terminalView = view
        guard !pendingChunks.isEmpty else { return }
        let queued = pendingChunks
        pendingChunks.removeAll()
        for chunk in queued {
            view.feed(byteArray: ArraySlice(chunk))
        }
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

    public init(
        bridge: TerminalViewBridge,
        theme: TerminalThemePalette = .obsidianMint,
        userDefaults: UserDefaults = .standard,
        onSendData: @escaping @MainActor (Data) -> Void,
        onResize: @escaping @MainActor (TerminalSize) -> Void,
        onURLTap: @escaping @MainActor (DetectedURLMatch) -> Void,
        onTitleChange: (@MainActor (String) -> Void)? = nil
    ) {
        self.bridge = bridge
        self.theme = theme
        self.userDefaults = userDefaults
        self.onSendData = onSendData
        self.onResize = onResize
        self.onURLTap = onURLTap
        self.onTitleChange = onTitleChange
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            userDefaults: userDefaults,
            onSendData: onSendData,
            onResize: onResize,
            onURLTap: onURLTap,
            onTitleChange: onTitleChange
        )
    }

    public func makeUIView(context: Context) -> TerminalView {
        let fontSize = TerminalFontPreferences.loadFontSize(from: userDefaults)
        let font = UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        let options = TerminalOptions(
            termName: "xterm-256color",
            scrollback: Self.scrollbackLines
        )

        let terminalView = TerminalView(frame: .zero, font: font, options: options)
        terminalView.terminalDelegate = context.coordinator
        terminalView.allowMouseReporting = true
        terminalView.linkReporting = .implicit
        terminalView.keyboardAppearance = .dark
        terminalView.autocorrectionType = .no
        terminalView.autocapitalizationType = .none
        terminalView.spellCheckingType = .no
        terminalView.smartQuotesType = .no
        terminalView.smartDashesType = .no
        terminalView.smartInsertDeleteType = .no

        applyTheme(theme, to: terminalView)
        context.coordinator.appliedThemeID = theme.id
        context.coordinator.baseFontSize = CGFloat(fontSize)
        context.coordinator.terminalView = terminalView

        let pinchGesture = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )
        pinchGesture.delegate = context.coordinator
        terminalView.addGestureRecognizer(pinchGesture)

        let urlTapGesture = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleURLTap(_:))
        )
        urlTapGesture.numberOfTapsRequired = 1
        urlTapGesture.cancelsTouchesInView = false
        urlTapGesture.delegate = context.coordinator
        terminalView.addGestureRecognizer(urlTapGesture)

        bridge.attach(terminalView)
        return terminalView
    }

    public func updateUIView(_ uiView: TerminalView, context: Context) {
        context.coordinator.onSendData = onSendData
        context.coordinator.onResize = onResize
        context.coordinator.onURLTap = onURLTap
        context.coordinator.onTitleChange = onTitleChange
        context.coordinator.terminalView = uiView

        if context.coordinator.appliedThemeID != theme.id {
            applyTheme(theme, to: uiView)
            context.coordinator.appliedThemeID = theme.id
        }
        bridge.attach(uiView)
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
        var onSendData: @MainActor (Data) -> Void
        var onResize: @MainActor (TerminalSize) -> Void
        var onURLTap: @MainActor (DetectedURLMatch) -> Void
        var onTitleChange: (@MainActor (String) -> Void)?

        weak var terminalView: TerminalView?
        var appliedThemeID: String?
        var baseFontSize: CGFloat = CGFloat(TerminalFontPreferences.defaultFontSize)
        private var pinchStartFontSize: CGFloat = CGFloat(TerminalFontPreferences.defaultFontSize)
        private var lastEmittedURL: (url: URL, timestamp: Date)?

        init(
            userDefaults: UserDefaults,
            onSendData: @escaping @MainActor (Data) -> Void,
            onResize: @escaping @MainActor (TerminalSize) -> Void,
            onURLTap: @escaping @MainActor (DetectedURLMatch) -> Void,
            onTitleChange: (@MainActor (String) -> Void)?
        ) {
            self.userDefaults = userDefaults
            self.onSendData = onSendData
            self.onResize = onResize
            self.onURLTap = onURLTap
            self.onTitleChange = onTitleChange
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
                    terminalView.font = UIFont.monospacedSystemFont(
                        ofSize: CGFloat(rounded),
                        weight: .regular
                    )
                    baseFontSize = CGFloat(rounded)
                }
            case .ended, .cancelled:
                let finalSize = TerminalFontPreferences.clamp(Double(terminalView.font.pointSize))
                TerminalFontPreferences.saveFontSize(finalSize, to: userDefaults)
                baseFontSize = CGFloat(finalSize)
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

            let location = gesture.location(in: terminalView)
            let visibleY = location.y - terminalView.contentOffset.y
            let cellWidth = terminalView.bounds.width / CGFloat(totalCols)
            let cellHeight = terminalView.bounds.height / CGFloat(totalRows)
            guard cellWidth > 0, cellHeight > 0 else { return }

            let tappedCol = Int(floor(location.x / cellWidth))
            let tappedRow = Int(floor(visibleY / cellHeight))
            guard tappedRow >= 0, tappedRow < totalRows,
                  tappedCol >= 0, tappedCol < totalCols else {
                return
            }

            var snapshots: [TerminalRowSnapshot] = []
            snapshots.reserveCapacity(totalRows)

            for rowIndex in 0..<totalRows {
                guard let bufferLine = terminal.getLine(row: rowIndex) else {
                    snapshots.append(TerminalRowSnapshot(text: "", isWrappedFromPrevious: false))
                    continue
                }

                let text = bufferLine.translateToString(trimRight: false)
                var osc8Links: [Int: URL] = [:]
                let colLimit = min(totalCols, bufferLine.count)
                for col in 0..<colLimit {
                    if let payload = bufferLine[col].getPayload() as? String,
                       let url = WrappedURLDetector.parseOSC8Payload(payload) {
                        osc8Links[col] = url
                    }
                }

                snapshots.append(
                    TerminalRowSnapshot(
                        text: text,
                        isWrappedFromPrevious: bufferLine.isWrapped,
                        osc8Links: osc8Links
                    )
                )
            }

            if let match = WrappedURLDetector.detectURL(
                in: snapshots,
                tappedRow: tappedRow,
                tappedColumn: tappedCol
            ) {
                emitURLMatchIfNotDuplicate(match)
            }
        }

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        private func emitURLMatchIfNotDuplicate(_ match: DetectedURLMatch) {
            let now = Date()
            if let last = lastEmittedURL,
               last.url == match.url,
               now.timeIntervalSince(last.timestamp) < 0.25 {
                return
            }
            lastEmittedURL = (match.url, now)
            onURLTap(match)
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

        public nonisolated func scrolled(source: TerminalView, position: Double) {}

        public nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            let sourceKind: DetectedURLMatch.Source = params.isEmpty ? .wrappedText : .osc8
            Task { @MainActor [weak self] in
                guard let url = URL(string: link), WrappedURLDetector.isAllowedWebURL(url) else {
                    return
                }
                let match = DetectedURLMatch(
                    url: url,
                    displayString: url.absoluteString,
                    source: sourceKind
                )
                self?.emitURLMatchIfNotDuplicate(match)
            }
        }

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
