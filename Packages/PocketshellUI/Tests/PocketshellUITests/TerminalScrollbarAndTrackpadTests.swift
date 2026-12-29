import CoreGraphics
import PocketshellUI
import XCTest

@MainActor
final class TerminalScrollbarAndTrackpadTests: XCTestCase {
    // MARK: - TerminalScrollbarMath

    func testThumbHeightClampingForLocalAndRemoteModes() {
        // Very long scrollback (5,000 lines, proportion ~0.005) enforces minimum finger-friendly thumb height.
        let tinyProportionHeight = TerminalScrollbarMath.thumbHeight(
            trackHeight: 500,
            thumbProportion: 0.005,
            isRemoteScrollMode: false
        )
        XCTAssertEqual(tinyProportionHeight, TerminalScrollbarMath.defaultMinThumbHeight, accuracy: 0.001)

        // Moderate scrollback scales proportionally.
        let midHeight = TerminalScrollbarMath.thumbHeight(
            trackHeight: 500,
            thumbProportion: 0.4,
            isRemoteScrollMode: false
        )
        XCTAssertEqual(midHeight, 200, accuracy: 0.001)

        // Nearly full viewport caps at maxTrackFraction so the thumb still has clear travel.
        let largeHeight = TerminalScrollbarMath.thumbHeight(
            trackHeight: 500,
            thumbProportion: 0.95,
            isRemoteScrollMode: false
        )
        XCTAssertEqual(largeHeight, 500 * TerminalScrollbarMath.defaultMaxTrackFraction, accuracy: 0.001)

        // Remote scroll mode uses a consistent grab-friendly pill thumb.
        let remoteHeight = TerminalScrollbarMath.thumbHeight(
            trackHeight: 500,
            thumbProportion: 0.0,
            isRemoteScrollMode: true
        )
        XCTAssertEqual(remoteHeight, TerminalScrollbarMath.defaultRemoteThumbHeight, accuracy: 0.001)

        // Zero or tiny track height degrades gracefully without NaN or overflow.
        XCTAssertEqual(
            TerminalScrollbarMath.thumbHeight(trackHeight: 0, thumbProportion: 0.5, isRemoteScrollMode: false),
            0
        )
        XCTAssertLessThanOrEqual(
            TerminalScrollbarMath.thumbHeight(trackHeight: 30, thumbProportion: 0.5, isRemoteScrollMode: true),
            30
        )
    }

    func testThumbOffsetAndTouchPositionMappingWithGrabAnchorAndEndpointSnapping() {
        let trackHeight: CGFloat = 460
        let thumbHeight: CGFloat = 60
        // Available travel = 400pt

        XCTAssertEqual(
            TerminalScrollbarMath.thumbOffsetY(position: 0.0, trackHeight: trackHeight, thumbHeight: thumbHeight),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            TerminalScrollbarMath.thumbOffsetY(position: 0.5, trackHeight: trackHeight, thumbHeight: thumbHeight),
            200,
            accuracy: 0.001
        )
        XCTAssertEqual(
            TerminalScrollbarMath.thumbOffsetY(position: 1.0, trackHeight: trackHeight, thumbHeight: thumbHeight),
            400,
            accuracy: 0.001
        )

        // Direct tap on track centers thumb at touchY.
        let midPos = TerminalScrollbarMath.scrollPosition(
            forTouchY: 230, // center of 460pt track
            trackHeight: trackHeight,
            thumbHeight: thumbHeight
        )
        XCTAssertEqual(midPos, 0.5, accuracy: 0.001)

        // Preserving grabOffsetInThumb keeps thumb anchored under finger without jumping.
        let anchoredPos = TerminalScrollbarMath.scrollPosition(
            forTouchY: 215, // 15pt below thumb top at 200
            trackHeight: trackHeight,
            thumbHeight: thumbHeight,
            grabOffsetInThumb: 15
        )
        XCTAssertEqual(anchoredPos, 0.5, accuracy: 0.001)

        // Near-top and near-bottom snap cleanly to exact 0.0 and 1.0.
        XCTAssertEqual(TerminalScrollbarMath.snapEndpointPosition(0.003), 0.0)
        XCTAssertEqual(TerminalScrollbarMath.snapEndpointPosition(0.997), 1.0)
        XCTAssertEqual(TerminalScrollbarMath.snapEndpointPosition(0.42), 0.42, accuracy: 0.0001)
        XCTAssertEqual(TerminalScrollbarMath.clampPosition(.nan), 1.0)

        // Touch-within-thumb hit-slop check.
        XCTAssertTrue(TerminalScrollbarMath.isTouchWithinThumb(touchY: 192, thumbTopY: 200, thumbHeight: 60))
        XCTAssertTrue(TerminalScrollbarMath.isTouchWithinThumb(touchY: 268, thumbTopY: 200, thumbHeight: 60))
        XCTAssertFalse(TerminalScrollbarMath.isTouchWithinThumb(touchY: 150, thumbTopY: 200, thumbHeight: 60))
    }

    func testRemoteScrollbarDragTranslatesUpAndDownIncrements() {
        var remainder: CGFloat = 0

        // Dragging scrollbar thumb UP (deltaY < 0) scrolls UP toward older output.
        XCTAssertNil(TerminalScrollbarMath.consumeRemoteDrag(deltaY: -6, stepPoints: 14, remainder: &remainder))
        let upStep = TerminalScrollbarMath.consumeRemoteDrag(deltaY: -10, stepPoints: 14, remainder: &remainder)
        XCTAssertEqual(upStep?.direction, .up)
        XCTAssertEqual(upStep?.count, 1)
        XCTAssertEqual(remainder, -2, accuracy: 0.001)

        // Reversing direction DOWN (deltaY > 0) immediately clears negative remainder and emits .down.
        let downStep = TerminalScrollbarMath.consumeRemoteDrag(deltaY: 30, stepPoints: 14, remainder: &remainder)
        XCTAssertEqual(downStep?.direction, .down)
        XCTAssertEqual(downStep?.count, 2)
        XCTAssertEqual(remainder, 2, accuracy: 0.001)

        // Large jump caps steps per update and resets remainder.
        let burst = TerminalScrollbarMath.consumeRemoteDrag(
            deltaY: -400,
            stepPoints: 14,
            remainder: &remainder,
            maxStepsPerUpdate: 5
        )
        XCTAssertEqual(burst?.direction, .up)
        XCTAssertEqual(burst?.count, 5)
        XCTAssertEqual(remainder, 0, accuracy: 0.001)
    }

    func testScrollbarOverlayVisibilityContract() {
        let hidden = TerminalScrollbarOverlay(
            position: 1.0,
            thumbProportion: 1.0,
            canScrollLocal: false,
            isRemoteScrollMode: false,
            onScrubPosition: { _ in },
            onRemoteScroll: { _, _ in }
        )
        XCTAssertFalse(hidden.isVisible)

        let localScrollable = TerminalScrollbarOverlay(
            position: 0.5,
            thumbProportion: 0.25,
            canScrollLocal: true,
            isRemoteScrollMode: false,
            onScrubPosition: { _ in },
            onRemoteScroll: { _, _ in }
        )
        XCTAssertTrue(localScrollable.isVisible)

        let remoteScrollable = TerminalScrollbarOverlay(
            position: 1.0,
            thumbProportion: 0.25,
            canScrollLocal: false,
            isRemoteScrollMode: true,
            onScrubPosition: { _ in },
            onRemoteScroll: { _, _ in }
        )
        XCTAssertTrue(remoteScrollable.isVisible)
    }

    // MARK: - HoldArrowTrackpadOverlay Right-Edge Exclusion

    func testHoldArrowTrackpadExcludesRightEdgeScrollbarStripAndCommandDialPuck() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 700)
        let puckSize = CGSize(width: 92, height: 92)
        let trailingStrip = TerminalScrollbarOverlay.touchStripWidth + 4 // 36pt

        // Center of terminal canvas accepts touch-and-hold trackpad.
        XCTAssertTrue(
            HoldArrowTrackpadOverlay.shouldAcceptTouch(
                at: CGPoint(x: 180, y: 300),
                in: bounds,
                excludedBottomRightSize: puckSize,
                excludedTrailingWidth: trailingStrip
            )
        )

        // Just left of the scrollbar strip accepts touch-and-hold trackpad.
        XCTAssertTrue(
            HoldArrowTrackpadOverlay.shouldAcceptTouch(
                at: CGPoint(x: 350, y: 200),
                in: bounds,
                excludedBottomRightSize: puckSize,
                excludedTrailingWidth: trailingStrip
            )
        )

        // Inside the right-edge scrollbar strip (top, middle, bottom) is excluded!
        XCTAssertFalse(
            HoldArrowTrackpadOverlay.shouldAcceptTouch(
                at: CGPoint(x: 360, y: 60),
                in: bounds,
                excludedBottomRightSize: puckSize,
                excludedTrailingWidth: trailingStrip
            )
        )
        XCTAssertFalse(
            HoldArrowTrackpadOverlay.shouldAcceptTouch(
                at: CGPoint(x: 375, y: 340),
                in: bounds,
                excludedBottomRightSize: puckSize,
                excludedTrailingWidth: trailingStrip
            )
        )

        // Bottom-right CommandDial puck region remains excluded.
        XCTAssertFalse(
            HoldArrowTrackpadOverlay.shouldAcceptTouch(
                at: CGPoint(x: 310, y: 640),
                in: bounds,
                excludedBottomRightSize: puckSize,
                excludedTrailingWidth: trailingStrip
            )
        )

        // Out-of-bounds touches are rejected.
        XCTAssertFalse(
            HoldArrowTrackpadOverlay.shouldAcceptTouch(
                at: CGPoint(x: -5, y: 200),
                in: bounds,
                excludedBottomRightSize: puckSize,
                excludedTrailingWidth: trailingStrip
            )
        )
    }

    func testHoldArrowZonesAndInlineSelectionPassthroughComplementGeometry() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let puckSize = CGSize(width: 92, height: 92)
        let trailingStrip: CGFloat = 36

        let leftTop = CGPoint(x: 100, y: 200)
        let rightTop = CGPoint(x: 280, y: 200)
        let leftBottom = CGPoint(x: 100, y: 600)
        let rightBottom = CGPoint(x: 280, y: 550)
        let scrollbarPoint = CGPoint(x: 380, y: 300)
        let dialPuckPoint = CGPoint(x: 330, y: 740)

        // Right Half Arrows / Left Select
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: rightTop, in: bounds, zone: .rightHalf, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertFalse(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: leftTop, in: bounds, zone: .rightHalf, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: leftTop, in: bounds, zone: .rightHalf, isArrowTrackpadEnabled: true, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertFalse(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: rightTop, in: bounds, zone: .rightHalf, isArrowTrackpadEnabled: true, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))

        // Left Half Arrows / Right Select
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: leftTop, in: bounds, zone: .leftHalf, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertFalse(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: rightTop, in: bounds, zone: .leftHalf, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: rightTop, in: bounds, zone: .leftHalf, isArrowTrackpadEnabled: true, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))

        // Top Half Arrows / Bottom Select
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: leftTop, in: bounds, zone: .topHalf, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertFalse(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: leftBottom, in: bounds, zone: .topHalf, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: leftBottom, in: bounds, zone: .topHalf, isArrowTrackpadEnabled: true, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))

        // Bottom Half Arrows / Top Select
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: rightBottom, in: bounds, zone: .bottomHalf, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertFalse(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: rightTop, in: bounds, zone: .bottomHalf, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: rightTop, in: bounds, zone: .bottomHalf, isArrowTrackpadEnabled: true, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))

        // Full Screen Arrows -> inline selection never competes with arrow trackpad inside canvas
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: leftTop, in: bounds, zone: .fullScreen, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertFalse(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: leftTop, in: bounds, zone: .fullScreen, isArrowTrackpadEnabled: true, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))

        // Off (Full Screen Select) or toggle disabled -> arrow trackpad off, full canvas inline selection active
        XCTAssertFalse(HoldArrowTrackpadOverlay.shouldAcceptTouch(at: rightTop, in: bounds, zone: .off, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: rightTop, in: bounds, zone: .off, isArrowTrackpadEnabled: true, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertTrue(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: rightTop, in: bounds, zone: .rightHalf, isArrowTrackpadEnabled: false, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))

        // Scrollbar strip and CommandDial puck remain excluded from inline selection too.
        XCTAssertFalse(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: scrollbarPoint, in: bounds, zone: .off, isArrowTrackpadEnabled: false, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
        XCTAssertFalse(HoldArrowTrackpadOverlay.shouldAllowInlineSelection(at: dialPuckPoint, in: bounds, zone: .off, isArrowTrackpadEnabled: false, excludedBottomRightSize: puckSize, excludedTrailingWidth: trailingStrip))
    }
}
