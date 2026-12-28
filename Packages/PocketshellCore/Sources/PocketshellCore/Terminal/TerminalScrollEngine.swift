import CoreGraphics
import Foundation

/// Active vertical scrolling mode for the terminal canvas and right-edge scrollbar.
public enum TerminalScrollMode: Equatable, Sendable {
    /// Local scrollback buffer owned by `UIScrollView` (`TerminalView`).
    case normalScrollback
    /// Remote application has enabled mouse tracking (`tmux`, `herdr`, `agy`, `vim`, `htop`).
    /// Single-finger vertical swipes and scrollbar drags emit mouse wheel events (`button 4`/`5`)
    /// rather than left-button drag selection.
    case mouseWheelReporting
    /// Alternate screen is active without mouse tracking (`less`, `man`, `git log`).
    /// Single-finger vertical swipes and scrollbar drags emit Up/Down cursor keys.
    case alternateScreenArrows

    /// True when scrolling forwards events to the remote PTY instead of moving local scrollback.
    public var isRemoteScroll: Bool {
        self != .normalScrollback
    }

    public static func resolve(
        allowMouseReporting: Bool,
        isMouseReportingEnabled: Bool,
        isAlternateBuffer: Bool
    ) -> TerminalScrollMode {
        if allowMouseReporting && isMouseReportingEnabled {
            return .mouseWheelReporting
        }
        if isAlternateBuffer {
            return .alternateScreenArrows
        }
        return .normalScrollback
    }
}

/// Direction of a discrete terminal scroll step.
public enum TerminalScrollDirection: Equatable, Sendable {
    /// Scroll toward older output (mouse wheel up / Up arrow).
    case up
    /// Scroll toward newer output (mouse wheel down / Down arrow).
    case down
}

/// Observable scroll state published by `TerminalViewBridge` for the right-edge draggable scrollbar.
public struct TerminalScrollState: Equatable, Sendable {
    public var mode: TerminalScrollMode
    /// Relative viewport position in `0.0` (oldest top) ... `1.0` (newest bottom).
    public var position: Double
    /// Visible rows divided by total buffer rows in `0.0` ... `1.0`.
    public var thumbProportion: CGFloat
    /// True when the local normal buffer currently has scrollback history to scroll.
    public var canScroll: Bool

    public static let idle = TerminalScrollState(
        mode: .normalScrollback,
        position: 1.0,
        thumbProportion: 1.0,
        canScroll: false
    )

    public init(
        mode: TerminalScrollMode,
        position: Double,
        thumbProportion: CGFloat,
        canScroll: Bool
    ) {
        self.mode = mode
        self.position = Self.clampUnit(position, fallback: 1.0)
        self.thumbProportion = CGFloat(Self.clampUnit(Double(thumbProportion), fallback: 1.0))
        self.canScroll = canScroll
    }

    /// True whenever the right-edge scrollbar should be visible and interactive.
    public var isScrollbarVisible: Bool {
        canScroll || mode.isRemoteScroll
    }

    /// Compares states with a small floating-point tolerance to prevent redundant SwiftUI redraws.
    public func isApproximatelyEqual(to other: TerminalScrollState) -> Bool {
        mode == other.mode
            && canScroll == other.canScroll
            && abs(position - other.position) < 0.0005
            && abs(thumbProportion - other.thumbProportion) < 0.002
    }

    private static func clampUnit(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(1.0, max(0.0, value))
    }
}

/// Accumulates fractional single-finger vertical swipe deltas into discrete wheel/arrow scroll steps.
///
/// Follows natural iOS touch-scroll direction:
/// - Swiping a finger **down** (`deltaY > 0`) pulls older content down into view (`.up`).
/// - Swiping a finger **up** (`deltaY < 0`) pushes newer content up into view (`.down`).
public struct TerminalWheelScrollAccumulator: Equatable, Sendable {
    public private(set) var remainderPoints: Double = 0
    public let maxStepsPerEvent: Int

    public init(maxStepsPerEvent: Int = 6) {
        self.maxStepsPerEvent = max(1, maxStepsPerEvent)
    }

    public mutating func consume(deltaY: Double, stepPoints: Double) -> [TerminalScrollDirection] {
        guard deltaY.isFinite,
              stepPoints.isFinite,
              stepPoints > 0,
              deltaY != 0 else {
            return []
        }

        // Immediately drop opposing residual on direction reversal so scrolling feels crisp.
        if (remainderPoints > 0 && deltaY < 0) || (remainderPoints < 0 && deltaY > 0) {
            remainderPoints = 0
        }

        remainderPoints += deltaY
        let rawSteps = Int(abs(remainderPoints) / stepPoints)
        guard rawSteps > 0 else {
            return []
        }

        let direction: TerminalScrollDirection = remainderPoints > 0 ? .up : .down
        let emittedCount = min(rawSteps, maxStepsPerEvent)
        if rawSteps > maxStepsPerEvent {
            remainderPoints = 0
        } else {
            let consumed = Double(emittedCount) * stepPoints
            remainderPoints += remainderPoints > 0 ? -consumed : consumed
        }

        return Array(repeating: direction, count: emittedCount)
    }

    public mutating func reset() {
        remainderPoints = 0
    }
}

/// Pure helpers for mouse-wheel encoding, alternate-screen arrow fallback, and gesture geometry.
public enum TerminalScrollEncoder {
    /// SwiftTerm / X11 button code for wheel scroll (`4` = wheel up, `5` = wheel down).
    public static func mouseWheelButton(for direction: TerminalScrollDirection) -> Int {
        switch direction {
        case .up:
            return 4
        case .down:
            return 5
        }
    }

    /// SGR mouse-wheel escape sequence (`CSI <64;col;rowM` / `CSI <65;col;rowM`) using 0-based `col`/`row`.
    public static func sgrMouseWheelSequence(
        direction: TerminalScrollDirection,
        col: Int,
        row: Int
    ) -> String {
        let code = direction == .up ? 64 : 65
        let col1Based = max(0, col) + 1
        let row1Based = max(0, row) + 1
        return "\u{1B}[<\(code);\(col1Based);\(row1Based)M"
    }

    /// Alternate-screen cursor key fallback when the remote app has not enabled mouse reporting.
    public static func alternateScrollArrowSequence(
        direction: TerminalScrollDirection,
        applicationCursor: Bool
    ) -> String {
        switch (direction, applicationCursor) {
        case (.up, false):
            return "\u{1B}[A"
        case (.up, true):
            return "\u{1B}OA"
        case (.down, false):
            return "\u{1B}[B"
        case (.down, true):
            return "\u{1B}OB"
        }
    }

    /// Maps a point in scroll-view bounds coordinates into clamped 0-based screen cell coordinates.
    public static func clampedGridCoordinate(
        point: CGPoint,
        bounds: CGRect,
        cellSize: CGSize,
        cols: Int,
        rows: Int
    ) -> (col: Int, row: Int) {
        guard cols > 0, rows > 0 else {
            return (0, 0)
        }
        let safeCellWidth = max(1.0, cellSize.width)
        let safeCellHeight = max(1.0, cellSize.height)
        let localX = point.x - bounds.minX
        let localY = point.y - bounds.minY
        let rawCol = Int(floor(localX / safeCellWidth))
        let rawRow = Int(floor(localY / safeCellHeight))
        return (
            col: min(max(0, rawCol), cols - 1),
            row: min(max(0, rawRow), rows - 1)
        )
    }

    /// Returns true when a pan gesture is predominantly vertical and should drive remote wheel scroll.
    public static func shouldBeginVerticalWheelPan(
        translation: CGPoint,
        velocity: CGPoint
    ) -> Bool {
        let vx = abs(velocity.x)
        let vy = abs(velocity.y)
        if vx > 0 || vy > 0 {
            return vy >= vx
        }
        let tx = abs(translation.x)
        let ty = abs(translation.y)
        return ty > 0 && ty >= tx
    }
}
