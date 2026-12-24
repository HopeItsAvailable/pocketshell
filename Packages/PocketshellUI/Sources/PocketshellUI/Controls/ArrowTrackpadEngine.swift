import CoreGraphics
import Foundation

/// Discrete arrow key directions emitted by the hold-and-drag screen arrow trackpad.
public enum ArrowDirection: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable, Codable {
    case up
    case down
    case left
    case right

    public var id: String { rawValue }

    /// Standard VT100/xterm ANSI CSI sequence for the arrow key.
    public var ansiSequence: String {
        switch self {
        case .up:
            return "\u{1B}[A"
        case .down:
            return "\u{1B}[B"
        case .right:
            return "\u{1B}[C"
        case .left:
            return "\u{1B}[D"
        }
    }

    /// Raw UTF-8 / ASCII byte representation of the ANSI escape sequence.
    public var ansiBytes: [UInt8] {
        Array(ansiSequence.utf8)
    }

    /// SF Symbol name for the directional HUD indicator.
    public var symbolName: String {
        switch self {
        case .up:
            return "arrow.up"
        case .down:
            return "arrow.down"
        case .left:
            return "arrow.left"
        case .right:
            return "arrow.right"
        }
    }

    public var isHorizontal: Bool {
        self == .left || self == .right
    }

    public var isVertical: Bool {
        self == .up || self == .down
    }
}

/// Pure-Swift gesture-to-arrow state machine for the Touch-and-Hold Screen Arrow Trackpad.
///
/// Tracks drag deltas relative to the hold anchor, enforces single-axis dominance to eliminate
/// diagonal jitter, resets remainders when switching axes or releasing, and emits discrete
/// `ArrowDirection` steps every `stepPoints`.
public struct ArrowTrackpadEngine: Equatable, Sendable {
    private enum Axis: Equatable, Sendable {
        case horizontal
        case vertical
    }

    /// Drag distance in points required to emit a single arrow step.
    public var stepPoints: Double {
        didSet {
            stepPoints = max(4.0, stepPoints)
        }
    }

    public private(set) var isActive: Bool = false
    public private(set) var activeDirection: ArrowDirection?
    public private(set) var emittedStepCount: Int = 0

    private var lastX: Double = 0
    private var lastY: Double = 0
    private var remainderX: Double = 0
    private var remainderY: Double = 0
    private var lockedAxis: Axis?

    public init(stepPoints: Double = 28.0) {
        self.stepPoints = max(4.0, stepPoints)
    }

    /// Activates trackpad mode at the given touch anchor coordinates.
    public mutating func begin(at x: Double, y: Double) {
        isActive = true
        activeDirection = nil
        emittedStepCount = 0
        lastX = x
        lastY = y
        remainderX = 0
        remainderY = 0
        lockedAxis = nil
    }

    /// Convenience `CGPoint` overload for UIKit/SwiftUI gesture bridges.
    public mutating func begin(at point: CGPoint) {
        begin(at: Double(point.x), y: Double(point.y))
    }

    /// Processes a drag movement to `(x, y)` and returns any discrete arrow steps triggered.
    ///
    /// Uses standard iOS screen coordinates (`+x` right, `-x` left, `-y` up, `+y` down).
    public mutating func update(to x: Double, y: Double) -> [ArrowDirection] {
        guard isActive else { return [] }

        let dx = x - lastX
        let dy = y - lastY
        lastX = x
        lastY = y

        remainderX += dx
        remainderY += dy

        let absX = abs(remainderX)
        let absY = abs(remainderY)
        let switchThreshold = stepPoints * 0.5

        // Discard leftover remainder from the previous axis once the user clearly switches axes.
        if let lockedAxis {
            switch lockedAxis {
            case .horizontal where absY >= switchThreshold && (abs(dy) > abs(dx) || absY > absX):
                remainderX = 0
                self.lockedAxis = .vertical
            case .vertical where absX >= switchThreshold && (abs(dx) > abs(dy) || absX > absY):
                remainderY = 0
                self.lockedAxis = .horizontal
            default:
                break
            }
        }

        let updatedAbsX = abs(remainderX)
        let updatedAbsY = abs(remainderY)

        if updatedAbsX >= updatedAbsY {
            guard updatedAbsX >= stepPoints else { return [] }
            let steps = Int(floor(updatedAbsX / stepPoints))
            let direction: ArrowDirection = remainderX >= 0 ? .right : .left
            let consumed = Double(steps) * stepPoints
            remainderX = remainderX >= 0 ? (remainderX - consumed) : (remainderX + consumed)
            remainderY = 0
            lockedAxis = .horizontal
            activeDirection = direction
            emittedStepCount += steps
            return Array(repeating: direction, count: steps)
        } else {
            guard updatedAbsY >= stepPoints else { return [] }
            let steps = Int(floor(updatedAbsY / stepPoints))
            let direction: ArrowDirection = remainderY < 0 ? .up : .down
            let consumed = Double(steps) * stepPoints
            remainderY = remainderY >= 0 ? (remainderY - consumed) : (remainderY + consumed)
            remainderX = 0
            lockedAxis = .vertical
            activeDirection = direction
            emittedStepCount += steps
            return Array(repeating: direction, count: steps)
        }
    }

    /// Convenience `CGPoint` overload for UIKit/SwiftUI gesture bridges.
    public mutating func update(to point: CGPoint) -> [ArrowDirection] {
        update(to: Double(point.x), y: Double(point.y))
    }

    /// Exits trackpad mode and resets all accumulated state.
    public mutating func end() {
        isActive = false
        activeDirection = nil
        emittedStepCount = 0
        lastX = 0
        lastY = 0
        remainderX = 0
        remainderY = 0
        lockedAxis = nil
    }
}
