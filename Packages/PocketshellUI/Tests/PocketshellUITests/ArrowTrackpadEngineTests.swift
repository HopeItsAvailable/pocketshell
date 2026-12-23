import XCTest
import PocketshellUI

final class ArrowTrackpadEngineTests: XCTestCase {
    func testStepThresholdAndSingleAxisHorizontalDrag() {
        var engine = ArrowTrackpadEngine(stepPoints: 28)
        engine.begin(at: 100, y: 200)

        XCTAssertTrue(engine.isActive)
        XCTAssertNil(engine.activeDirection)

        // Below threshold: emits nothing
        XCTAssertEqual(engine.update(to: 120, y: 203), [])
        XCTAssertEqual(engine.emittedStepCount, 0)

        // Crossing 28pt rightward (total +30): emits 1 right step
        XCTAssertEqual(engine.update(to: 130, y: 204), [.right])
        XCTAssertEqual(engine.activeDirection, .right)
        XCTAssertEqual(engine.emittedStepCount, 1)

        // Continuing +26pt right (remainder 2 + 26 = 28): emits second right step
        XCTAssertEqual(engine.update(to: 156, y: 205), [.right])
        XCTAssertEqual(engine.emittedStepCount, 2)
    }

    func testMultiStepVerticalAndHorizontalDrags() {
        var engine = ArrowTrackpadEngine(stepPoints: 25)
        engine.begin(at: 200, y: 300)

        // Fast upward swipe (-78pt -> 3 up steps, remainder -3)
        XCTAssertEqual(engine.update(to: 204, y: 222), [.up, .up, .up])
        XCTAssertEqual(engine.activeDirection, .up)
        XCTAssertEqual(engine.emittedStepCount, 3)

        // Fast downward swipe (+55pt -> remainder -3 + 55 = +52 -> 2 down steps)
        XCTAssertEqual(engine.update(to: 204, y: 277), [.down, .down])
        XCTAssertEqual(engine.activeDirection, .down)
        XCTAssertEqual(engine.emittedStepCount, 5)

        // Fast leftward swipe (-56pt -> switches to horizontal, emits 2 left steps)
        XCTAssertEqual(engine.update(to: 148, y: 277), [.left, .left])
        XCTAssertEqual(engine.activeDirection, .left)
        XCTAssertEqual(engine.emittedStepCount, 7)
    }

    func testAxisSwitchResetsPreviousAxisRemainder() {
        var engine = ArrowTrackpadEngine(stepPoints: 28)
        engine.begin(at: 100, y: 100)

        // Emit one right step + leave +20pt horizontal remainder
        XCTAssertEqual(engine.update(to: 148, y: 100), [.right])

        // Clearly switch to vertical movement (+18pt down > half stepPoints, not yet 28pt)
        XCTAssertEqual(engine.update(to: 148, y: 118), [])

        // A small +10pt horizontal nudge should NOT trigger right because +20pt horizontal remainder was reset
        XCTAssertEqual(engine.update(to: 158, y: 118), [])

        // Continuing downward by +12pt completes the vertical step (18 + 12 = 30 >= 28)
        XCTAssertEqual(engine.update(to: 158, y: 130), [.down])
        XCTAssertEqual(engine.activeDirection, .down)
    }

    func testVerticalToHorizontalAxisSwitchResetsPreviousAxisRemainder() {
        var engine = ArrowTrackpadEngine(stepPoints: 28)
        engine.begin(at: 100, y: 100)

        XCTAssertEqual(engine.update(to: 100, y: 52), [.up])
        XCTAssertEqual(engine.update(to: 82, y: 52), [])
        XCTAssertEqual(engine.update(to: 82, y: 42), [])
        XCTAssertEqual(engine.update(to: 70, y: 42), [.left])
        XCTAssertEqual(engine.activeDirection, .left)
    }

    func testDiagonalDriftOnLockedAxisDoesNotPrematurelySwitch() {
        var engine = ArrowTrackpadEngine(stepPoints: 28)
        engine.begin(at: 100, y: 100)

        XCTAssertEqual(engine.update(to: 130, y: 100), [.right])
        XCTAssertEqual(engine.update(to: 155, y: 115), [])
        XCTAssertEqual(engine.update(to: 160, y: 118), [.right])
        XCTAssertEqual(engine.activeDirection, .right)
    }

    func testCustomSensitivityAndMinimumClamp() {
        var fastEngine = ArrowTrackpadEngine(stepPoints: 14)
        fastEngine.begin(at: 0, y: 0)
        XCTAssertEqual(fastEngine.update(to: 42, y: 0), [.right, .right, .right])

        // Step points clamp to minimum 4.0 to prevent division blowups
        let clamped = ArrowTrackpadEngine(stepPoints: 0)
        XCTAssertEqual(clamped.stepPoints, 4.0)
    }

    func testReleaseResetAndInactiveUpdatesIgnored() {
        var engine = ArrowTrackpadEngine(stepPoints: 28)
        XCTAssertEqual(engine.update(to: 100, y: 0), [])

        engine.begin(at: 50, y: 50)
        XCTAssertEqual(engine.update(to: 90, y: 50), [.right])
        XCTAssertTrue(engine.isActive)
        XCTAssertEqual(engine.emittedStepCount, 1)

        engine.end()
        XCTAssertFalse(engine.isActive)
        XCTAssertNil(engine.activeDirection)
        XCTAssertEqual(engine.emittedStepCount, 0)
        XCTAssertEqual(engine.update(to: 200, y: 50), [])

        // Re-beginning starts with zero leftover remainder
        engine.begin(at: 0, y: 0)
        XCTAssertEqual(engine.update(to: 20, y: 0), [])
    }

    func testArrowDirectionANSISequencesAndBytes() {
        XCTAssertEqual(ArrowDirection.up.ansiSequence, "\u{1B}[A")
        XCTAssertEqual(ArrowDirection.down.ansiSequence, "\u{1B}[B")
        XCTAssertEqual(ArrowDirection.right.ansiSequence, "\u{1B}[C")
        XCTAssertEqual(ArrowDirection.left.ansiSequence, "\u{1B}[D")

        XCTAssertEqual(ArrowDirection.up.ansiBytes, [0x1B, 0x5B, 0x41])
        XCTAssertEqual(ArrowDirection.down.ansiBytes, [0x1B, 0x5B, 0x42])
        XCTAssertEqual(ArrowDirection.right.ansiBytes, [0x1B, 0x5B, 0x43])
        XCTAssertEqual(ArrowDirection.left.ansiBytes, [0x1B, 0x5B, 0x44])
    }
}
