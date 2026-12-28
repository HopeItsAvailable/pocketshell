import SwiftUI
import UIKit

/// Scroll direction emitted when dragging the right-edge scrollbar in remote-scroll TUIs.
public enum TerminalScrollbarDirection: Equatable, Sendable {
    /// Scroll up toward older output (wheel up / Up arrow).
    case up
    /// Scroll down toward newer output (wheel down / Down arrow).
    case down
}

/// Pure geometry and drag-mapping math for `TerminalScrollbarOverlay`.
public enum TerminalScrollbarMath {
    public static let defaultMinThumbHeight: CGFloat = 44
    public static let defaultRemoteThumbHeight: CGFloat = 56
    public static let defaultMaxTrackFraction: CGFloat = 0.72
    public static let defaultEdgeSnapThreshold: Double = 0.005

    /// Clamps a relative scroll position to `0.0...1.0`, defaulting non-finite values to `1.0`.
    public static func clampPosition(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(1.0, max(0.0, value))
    }

    /// Snaps near-top/near-bottom positions to exact `0.0` or `1.0` so scrubbing to the bottom
    /// reliably re-engages terminal auto-follow.
    public static func snapEndpointPosition(
        _ value: Double,
        edgeThreshold: Double = defaultEdgeSnapThreshold
    ) -> Double {
        let clamped = clampPosition(value)
        if clamped <= edgeThreshold {
            return 0.0
        }
        if clamped >= 1.0 - edgeThreshold {
            return 1.0
        }
        return clamped
    }

    /// Computes a finger-friendly thumb height clamped inside `[minThumbHeight, trackHeight * maxTrackFraction]`.
    public static func thumbHeight(
        trackHeight: CGFloat,
        thumbProportion: CGFloat,
        isRemoteScrollMode: Bool,
        minThumbHeight: CGFloat = defaultMinThumbHeight,
        maxTrackFraction: CGFloat = defaultMaxTrackFraction
    ) -> CGFloat {
        guard trackHeight.isFinite, trackHeight > 0 else { return 0 }
        if isRemoteScrollMode {
            return min(trackHeight, max(min(minThumbHeight, trackHeight), min(defaultRemoteThumbHeight, trackHeight * 0.42)))
        }
        let safeProportion = thumbProportion.isFinite ? min(1.0, max(0.0, thumbProportion)) : 0.2
        let rawHeight = trackHeight * safeProportion
        let maxHeight = max(min(minThumbHeight, trackHeight), trackHeight * maxTrackFraction)
        let floorHeight = min(minThumbHeight, trackHeight)
        return min(trackHeight, max(floorHeight, min(maxHeight, rawHeight)))
    }

    /// Computes the thumb's top Y offset within the track for a normalized scroll position (`0...1`).
    public static func thumbOffsetY(
        position: Double,
        trackHeight: CGFloat,
        thumbHeight: CGFloat
    ) -> CGFloat {
        guard trackHeight.isFinite, thumbHeight.isFinite else { return 0 }
        let travel = max(0, trackHeight - thumbHeight)
        return CGFloat(clampPosition(position)) * travel
    }

    /// Returns true if a vertical touch coordinate lands inside (or within `hitSlop` of) the thumb.
    public static func isTouchWithinThumb(
        touchY: CGFloat,
        thumbTopY: CGFloat,
        thumbHeight: CGFloat,
        hitSlop: CGFloat = 12
    ) -> Bool {
        touchY >= (thumbTopY - hitSlop) && touchY <= (thumbTopY + thumbHeight + hitSlop)
    }

    /// Maps a touch Y coordinate along the scrollbar track into a normalized scroll position (`0...1`).
    /// When `grabOffsetInThumb` is provided, preserves the initial finger offset inside the thumb
    /// so grabbing the thumb never jumps under the user's finger.
    public static func scrollPosition(
        forTouchY touchY: CGFloat,
        trackHeight: CGFloat,
        thumbHeight: CGFloat,
        grabOffsetInThumb: CGFloat? = nil
    ) -> Double {
        guard touchY.isFinite, trackHeight.isFinite, thumbHeight.isFinite else { return 1.0 }
        let travel = trackHeight - thumbHeight
        guard travel > 0 else { return 1.0 }

        let anchor = grabOffsetInThumb ?? (thumbHeight * 0.5)
        let topY = touchY - anchor
        let normalized = Double(topY / travel)
        return snapEndpointPosition(normalized)
    }

    /// Translates vertical scrollbar drag deltas into discrete remote-scroll steps.
    ///
    /// Scrollbar drag matches thumb semantics:
    /// - Dragging the scrollbar thumb **up** (`deltaY < 0`) scrolls **up** toward older output (`.up`).
    /// - Dragging the scrollbar thumb **down** (`deltaY > 0`) scrolls **down** toward newer output (`.down`).
    public static func consumeRemoteDrag(
        deltaY: CGFloat,
        stepPoints: CGFloat = 14,
        remainder: inout CGFloat,
        maxStepsPerUpdate: Int = 6
    ) -> (direction: TerminalScrollbarDirection, count: Int)? {
        guard deltaY.isFinite, stepPoints.isFinite, stepPoints > 0, deltaY != 0 else {
            return nil
        }

        if (remainder > 0 && deltaY < 0) || (remainder < 0 && deltaY > 0) {
            remainder = 0
        }

        remainder += deltaY
        let rawSteps = Int(abs(remainder) / stepPoints)
        guard rawSteps > 0 else {
            return nil
        }

        let direction: TerminalScrollbarDirection = remainder < 0 ? .up : .down
        let emittedCount = min(rawSteps, max(1, maxStepsPerUpdate))
        if rawSteps > maxStepsPerUpdate {
            remainder = 0
        } else {
            let consumed = CGFloat(emittedCount) * stepPoints
            remainder += remainder > 0 ? -consumed : consumed
        }

        return (direction, emittedCount)
    }
}

/// Finger-friendly draggable vertical scrollbar overlay anchored along the terminal's right edge.
///
/// Provides a generous `32pt` touch hit strip with a visible mint/slate pill thumb that expands on
/// drag, reflects live scroll position in normal scrollback mode, scrubs smoothly to any point,
/// and sends discrete mouse-wheel / arrow scroll steps when in alternate-screen or mouse-reporting
/// TUI applications (`tmux`, `herdr`, `agy`, `less`).
public struct TerminalScrollbarOverlay: View {
    public nonisolated static let touchStripWidth: CGFloat = 32
    public nonisolated static let idleThumbWidth: CGFloat = 7
    public nonisolated static let draggingThumbWidth: CGFloat = 10

    public let position: Double
    public let thumbProportion: CGFloat
    public let canScrollLocal: Bool
    public let isRemoteScrollMode: Bool
    public let hapticsEnabled: Bool
    public let topInset: CGFloat
    public let bottomInset: CGFloat
    public let onScrubPosition: (Double) -> Void
    public let onRemoteScroll: (TerminalScrollbarDirection, Int) -> Void

    @GestureState private var isGestureActive = false
    @State private var isDragging = false
    @State private var activeDragPosition: Double?
    @State private var grabOffsetInThumb: CGFloat?
    @State private var lastDragY: CGFloat?
    @State private var remoteRemainder: CGFloat = 0
    @State private var lastEdgeHaptic: Int = 0

    public init(
        position: Double,
        thumbProportion: CGFloat,
        canScrollLocal: Bool,
        isRemoteScrollMode: Bool,
        hapticsEnabled: Bool = true,
        topInset: CGFloat = 10,
        bottomInset: CGFloat = 92,
        onScrubPosition: @escaping (Double) -> Void,
        onRemoteScroll: @escaping (TerminalScrollbarDirection, Int) -> Void
    ) {
        self.position = position
        self.thumbProportion = thumbProportion
        self.canScrollLocal = canScrollLocal
        self.isRemoteScrollMode = isRemoteScrollMode
        self.hapticsEnabled = hapticsEnabled
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.onScrubPosition = onScrubPosition
        self.onRemoteScroll = onRemoteScroll
    }

    public var isVisible: Bool {
        canScrollLocal || isRemoteScrollMode
    }

    private var displayedPosition: Double {
        if let activeDragPosition {
            return activeDragPosition
        }
        return isRemoteScrollMode ? 0.5 : TerminalScrollbarMath.clampPosition(position)
    }

    public var body: some View {
        Group {
            if isVisible {
                GeometryReader { geometry in
                    let trackHeight = max(0, geometry.size.height)
                    let thumbHeight = TerminalScrollbarMath.thumbHeight(
                        trackHeight: trackHeight,
                        thumbProportion: thumbProportion,
                        isRemoteScrollMode: isRemoteScrollMode
                    )
                    let thumbTopY = TerminalScrollbarMath.thumbOffsetY(
                        position: displayedPosition,
                        trackHeight: trackHeight,
                        thumbHeight: thumbHeight
                    )
                    let thumbWidth = isDragging ? Self.draggingThumbWidth : Self.idleThumbWidth

                    ZStack(alignment: .topTrailing) {
                        // Subtle translucent track rail so the draggable edge is immediately discoverable.
                        Capsule(style: .continuous)
                            .fill(ObsidianTheme.border.opacity(isDragging ? 0.85 : 0.45))
                            .frame(width: isDragging ? 5 : 2.5, height: trackHeight)
                            .padding(.trailing, isDragging ? 6.5 : 7.25)

                        // Rounded mint/slate pill thumb that expands and glows mint while dragging.
                        Capsule(style: .continuous)
                            .fill(thumbFillColor)
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(thumbBorderColor, lineWidth: 1)
                            )
                            .frame(width: thumbWidth, height: thumbHeight)
                            .shadow(
                                color: isDragging ? ObsidianTheme.mintAccent.opacity(0.45) : Color.black.opacity(0.35),
                                radius: isDragging ? 8 : 3,
                                x: 0,
                                y: 1
                            )
                            .padding(.trailing, isDragging ? 4 : 5)
                            .offset(y: thumbTopY)
                            .animation(.easeOut(duration: 0.12), value: isDragging)
                    }
                    .frame(width: Self.touchStripWidth, height: trackHeight, alignment: .topTrailing)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .updating($isGestureActive) { _, state, _ in
                                state = true
                            }
                            .onChanged { value in
                                handleDragChanged(
                                    value: value,
                                    trackHeight: trackHeight,
                                    thumbHeight: thumbHeight
                                )
                            }
                            .onEnded { _ in
                                resetDragState(animated: isRemoteScrollMode)
                            }
                    )
                }
                .padding(.top, topInset)
                .padding(.bottom, bottomInset)
                .frame(width: Self.touchStripWidth)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Terminal scrollbar")
                .accessibilityValue(accessibilityPositionText)
                .accessibilityIdentifier("terminal.scrollbar")
            } else {
                Color.clear
                    .frame(width: Self.touchStripWidth)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: isGestureActive) { _, active in
            if !active {
                resetDragState(animated: isRemoteScrollMode)
            }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible {
                resetDragState(animated: false)
            }
        }
        .onChange(of: isRemoteScrollMode) { _, _ in
            resetDragState(animated: false)
        }
    }

    private var thumbFillColor: Color {
        if isDragging {
            return ObsidianTheme.mintAccent
        }
        if isRemoteScrollMode {
            return ObsidianTheme.mintAccent.opacity(0.58)
        }
        return ObsidianTheme.textSecondary.opacity(0.72)
    }

    private var thumbBorderColor: Color {
        if isDragging {
            return ObsidianTheme.mintAccent
        }
        return ObsidianTheme.mintAccent.opacity(isRemoteScrollMode ? 0.85 : 0.45)
    }

    private var accessibilityPositionText: String {
        if isRemoteScrollMode {
            return "Remote scroll"
        }
        let percent = Int((TerminalScrollbarMath.clampPosition(displayedPosition) * 100).rounded())
        return "\(percent) percent"
    }

    private func handleDragChanged(
        value: DragGesture.Value,
        trackHeight: CGFloat,
        thumbHeight: CGFloat
    ) {
        let touchY = value.location.y

        if !isDragging {
            isDragging = true
            lastDragY = touchY
            remoteRemainder = 0
            lastEdgeHaptic = 0

            if hapticsEnabled {
                let impact = UIImpactFeedbackGenerator(style: .light)
                impact.impactOccurred()
            }

            if !isRemoteScrollMode {
                let currentThumbTop = TerminalScrollbarMath.thumbOffsetY(
                    position: position,
                    trackHeight: trackHeight,
                    thumbHeight: thumbHeight
                )
                if TerminalScrollbarMath.isTouchWithinThumb(
                    touchY: touchY,
                    thumbTopY: currentThumbTop,
                    thumbHeight: thumbHeight
                ) {
                    grabOffsetInThumb = min(max(0, touchY - currentThumbTop), thumbHeight)
                } else {
                    grabOffsetInThumb = nil
                }
            }
        }

        if isRemoteScrollMode {
            let previousY = lastDragY ?? touchY
            let deltaY = touchY - previousY
            lastDragY = touchY

            // Reflect finger drag smoothly along the track while scrubbing a remote TUI.
            activeDragPosition = TerminalScrollbarMath.scrollPosition(
                forTouchY: touchY,
                trackHeight: trackHeight,
                thumbHeight: thumbHeight
            )

            if let step = TerminalScrollbarMath.consumeRemoteDrag(
                deltaY: deltaY,
                stepPoints: 14,
                remainder: &remoteRemainder
            ) {
                onRemoteScroll(step.direction, step.count)
                if hapticsEnabled {
                    let selection = UISelectionFeedbackGenerator()
                    selection.selectionChanged()
                }
            }
        } else {
            let nextPosition = TerminalScrollbarMath.scrollPosition(
                forTouchY: touchY,
                trackHeight: trackHeight,
                thumbHeight: thumbHeight,
                grabOffsetInThumb: grabOffsetInThumb
            )
            activeDragPosition = nextPosition
            onScrubPosition(nextPosition)

            if hapticsEnabled {
                let edgeState = nextPosition == 0.0 ? -1 : (nextPosition == 1.0 ? 1 : 0)
                if edgeState != 0 && edgeState != lastEdgeHaptic {
                    let selection = UISelectionFeedbackGenerator()
                    selection.selectionChanged()
                }
                lastEdgeHaptic = edgeState
            }
        }
    }

    private func resetDragState(animated: Bool) {
        guard isDragging
            || activeDragPosition != nil
            || grabOffsetInThumb != nil
            || lastDragY != nil
            || remoteRemainder != 0
            || lastEdgeHaptic != 0 else {
            return
        }
        isDragging = false
        grabOffsetInThumb = nil
        lastDragY = nil
        remoteRemainder = 0
        lastEdgeHaptic = 0
        if animated {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                activeDragPosition = nil
            }
        } else {
            activeDragPosition = nil
        }
    }
}
