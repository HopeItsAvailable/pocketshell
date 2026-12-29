import SwiftUI
import UIKit

/// Configurable screen region where a 1-finger hold activates the Arrow Trackpad vs Copy Sheet.
public enum HoldArrowZone: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable, Codable {
    case rightHalf
    case leftHalf
    case topHalf
    case bottomHalf
    case fullScreen
    case off

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rightHalf:
            return "Right Half Arrows / Left Copy"
        case .leftHalf:
            return "Left Half Arrows / Right Copy"
        case .topHalf:
            return "Top Half Arrows / Bottom Copy"
        case .bottomHalf:
            return "Bottom Half Arrows / Top Copy"
        case .fullScreen:
            return "Full Screen Arrows"
        case .off:
            return "Off / Full Screen Copy"
        }
    }

    public nonisolated func contains(_ location: CGPoint, in bounds: CGRect) -> Bool {
        guard !bounds.isEmpty, bounds.contains(location) else { return false }
        switch self {
        case .rightHalf:
            return location.x >= bounds.midX
        case .leftHalf:
            return location.x < bounds.midX
        case .topHalf:
            return location.y < bounds.midY
        case .bottomHalf:
            return location.y >= bounds.midY
        case .fullScreen:
            return true
        case .off:
            return false
        }
    }
}

/// Touch-and-hold transparent gesture layer + obsidian/mint directional HUD.
///
/// Passes single taps, quick scrolls, and two-finger pinch-to-zoom transparently through to the
/// underlying terminal canvas. After holding stationary for `holdDuration` (default `0.25s`):
/// - Inside the configured `HoldArrowZone` (when enabled): engages arrow trackpad mode with a
///   haptic pulse and emits discrete `ArrowDirection` steps as the finger drags.
/// - Outside the arrow zone (the Copy zone): invokes `onCopyZoneLongPress` to open the native
///   selectable Copy Screen Sheet cleanly with 1 finger.
public struct HoldArrowTrackpadOverlay: View {
    private let holdDuration: TimeInterval
    private let stepPoints: Double
    private let isEnabled: Bool
    private let isArrowTrackpadEnabled: Bool
    private let zone: HoldArrowZone
    private let hapticsEnabled: Bool
    private let excludedBottomRightSize: CGSize
    private let excludedTrailingWidth: CGFloat
    private let onArrow: (ArrowDirection) -> Void
    private let onCopyZoneLongPress: (() -> Void)?

    @State private var isTrackpadActive = false
    @State private var activeDirection: ArrowDirection?
    @State private var stepCount = 0

    public init(
        holdDuration: TimeInterval = 0.25,
        stepPoints: Double = 28.0,
        isEnabled: Bool = true,
        isArrowTrackpadEnabled: Bool = true,
        zone: HoldArrowZone = .fullScreen,
        hapticsEnabled: Bool = true,
        excludedBottomRightSize: CGSize = CGSize(width: 92, height: 92),
        excludedTrailingWidth: CGFloat = 0,
        onArrow: @escaping (ArrowDirection) -> Void,
        onCopyZoneLongPress: (() -> Void)? = nil
    ) {
        self.holdDuration = holdDuration
        self.stepPoints = stepPoints
        self.isEnabled = isEnabled
        self.isArrowTrackpadEnabled = isArrowTrackpadEnabled
        self.zone = zone
        self.hapticsEnabled = hapticsEnabled
        self.excludedBottomRightSize = excludedBottomRightSize
        self.excludedTrailingWidth = excludedTrailingWidth
        self.onArrow = onArrow
        self.onCopyZoneLongPress = onCopyZoneLongPress
    }

    /// Determines whether a touch at `location` inside `bounds` may initiate the arrow trackpad,
    /// excluding the bottom-right `CommandDial` puck and right-edge draggable scrollbar strip.
    public nonisolated static func shouldAcceptTouch(
        at location: CGPoint,
        in bounds: CGRect,
        excludedBottomRightSize: CGSize,
        excludedTrailingWidth: CGFloat
    ) -> Bool {
        shouldAcceptTouch(
            at: location,
            in: bounds,
            zone: .fullScreen,
            excludedBottomRightSize: excludedBottomRightSize,
            excludedTrailingWidth: excludedTrailingWidth
        )
    }

    /// Zone-aware check determining whether a touch at `location` inside `bounds` belongs to the
    /// Arrow Trackpad region, excluding the bottom-right `CommandDial` puck and scrollbar strip.
    public nonisolated static func shouldAcceptTouch(
        at location: CGPoint,
        in bounds: CGRect,
        zone: HoldArrowZone,
        excludedBottomRightSize: CGSize,
        excludedTrailingWidth: CGFloat
    ) -> Bool {
        guard isInsideInteractiveCanvas(
            location,
            in: bounds,
            excludedBottomRightSize: excludedBottomRightSize,
            excludedTrailingWidth: excludedTrailingWidth
        ) else {
            return false
        }
        return zone.contains(location, in: bounds)
    }

    /// Determines whether a touch at `location` inside `bounds` belongs to the 1-finger Copy zone
    /// (the complement of the active Arrow Trackpad zone inside the interactive terminal canvas).
    public nonisolated static func shouldAcceptCopyHold(
        at location: CGPoint,
        in bounds: CGRect,
        zone: HoldArrowZone,
        isArrowTrackpadEnabled: Bool,
        excludedBottomRightSize: CGSize,
        excludedTrailingWidth: CGFloat
    ) -> Bool {
        guard isInsideInteractiveCanvas(
            location,
            in: bounds,
            excludedBottomRightSize: excludedBottomRightSize,
            excludedTrailingWidth: excludedTrailingWidth
        ) else {
            return false
        }
        if !isArrowTrackpadEnabled || zone == .off {
            return true
        }
        return !zone.contains(location, in: bounds)
    }

    private nonisolated static func isInsideInteractiveCanvas(
        _ location: CGPoint,
        in bounds: CGRect,
        excludedBottomRightSize: CGSize,
        excludedTrailingWidth: CGFloat
    ) -> Bool {
        guard !bounds.isEmpty, bounds.contains(location) else { return false }

        if excludedTrailingWidth > 0, location.x >= bounds.maxX - excludedTrailingWidth {
            return false
        }

        if excludedBottomRightSize.width > 0 && excludedBottomRightSize.height > 0 {
            let puckExclusionRect = CGRect(
                x: bounds.maxX - excludedBottomRightSize.width,
                y: bounds.maxY - excludedBottomRightSize.height,
                width: excludedBottomRightSize.width,
                height: excludedBottomRightSize.height
            )
            if puckExclusionRect.contains(location) {
                return false
            }
        }

        return true
    }

    public var body: some View {
        ZStack {
            PassthroughLongPressBridge(
                holdDuration: holdDuration,
                stepPoints: stepPoints,
                isEnabled: isEnabled,
                isArrowTrackpadEnabled: isArrowTrackpadEnabled,
                zone: zone,
                hapticsEnabled: hapticsEnabled,
                excludedBottomRightSize: excludedBottomRightSize,
                excludedTrailingWidth: excludedTrailingWidth,
                onStateChange: { active, direction, count in
                    withAnimation(.easeOut(duration: 0.14)) {
                        isTrackpadActive = active
                        activeDirection = direction
                        stepCount = count
                    }
                },
                onArrow: onArrow,
                onCopyZoneLongPress: onCopyZoneLongPress
            )

            if isTrackpadActive {
                ArrowTrackpadHUDView(
                    activeDirection: activeDirection,
                    stepCount: stepCount
                )
                .allowsHitTesting(false)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
    }
}

/// Translucent directional compass HUD displayed while Touch-and-Hold Arrow Trackpad is active.
public struct ArrowTrackpadHUDView: View {
    public let activeDirection: ArrowDirection?
    public let stepCount: Int

    public init(activeDirection: ArrowDirection?, stepCount: Int = 0) {
        self.activeDirection = activeDirection
        self.stepCount = stepCount
    }

    public var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 6) {
                directionBadge(.up)

                HStack(spacing: 6) {
                    directionBadge(.left)

                    Circle()
                        .fill(
                            activeDirection == nil
                                ? ObsidianTheme.mintAccent.opacity(0.85)
                                : ObsidianTheme.elevatedSurface
                        )
                        .frame(width: 12, height: 12)
                        .frame(width: 34, height: 34)

                    directionBadge(.right)
                }

                directionBadge(.down)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(ObsidianTheme.surface.opacity(0.9))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(ObsidianTheme.mintAccent.opacity(0.45), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.55), radius: 20, x: 0, y: 10)

            HStack(spacing: 6) {
                Circle()
                    .fill(ObsidianTheme.mintAccent)
                    .frame(width: 6, height: 6)

                Text(stepCount > 0 ? "ARROWS · \(stepCount)" : "DRAG FOR ARROWS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(ObsidianTheme.textPrimary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .obsidianGlassPill(isHighlighted: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Arrow trackpad active")
    }

    private func directionBadge(_ direction: ArrowDirection) -> some View {
        let isHighlighted = activeDirection == direction
        return Image(systemName: direction.symbolName)
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(isHighlighted ? ObsidianTheme.background : ObsidianTheme.textSecondary)
            .frame(width: 36, height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHighlighted ? ObsidianTheme.mintAccent : ObsidianTheme.elevatedSurface.opacity(0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isHighlighted ? ObsidianTheme.mintAccent : ObsidianTheme.border,
                        lineWidth: 1
                    )
            )
            .scaleEffect(isHighlighted ? 1.08 : 1.0)
    }
}

// MARK: - UIKit Passthrough Long-Press Bridge

private struct PassthroughLongPressBridge: UIViewRepresentable {
    let holdDuration: TimeInterval
    let stepPoints: Double
    let isEnabled: Bool
    let isArrowTrackpadEnabled: Bool
    let zone: HoldArrowZone
    let hapticsEnabled: Bool
    let excludedBottomRightSize: CGSize
    let excludedTrailingWidth: CGFloat
    let onStateChange: @MainActor (Bool, ArrowDirection?, Int) -> Void
    let onArrow: (ArrowDirection) -> Void
    let onCopyZoneLongPress: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            stepPoints: stepPoints,
            isArrowTrackpadEnabled: isArrowTrackpadEnabled,
            zone: zone,
            hapticsEnabled: hapticsEnabled,
            excludedBottomRightSize: excludedBottomRightSize,
            excludedTrailingWidth: excludedTrailingWidth,
            onStateChange: onStateChange,
            onArrow: onArrow,
            onCopyZoneLongPress: onCopyZoneLongPress
        )
    }

    func makeUIView(context: Context) -> PassthroughAttachmentView {
        let view = PassthroughAttachmentView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        context.coordinator.passthroughView = view
        view.onContainerChange = { [weak coordinator = context.coordinator] hostView in
            coordinator?.attach(to: hostView)
        }
        context.coordinator.configure(
            holdDuration: holdDuration,
            stepPoints: stepPoints,
            isEnabled: isEnabled,
            isArrowTrackpadEnabled: isArrowTrackpadEnabled,
            zone: zone,
            hapticsEnabled: hapticsEnabled,
            excludedBottomRightSize: excludedBottomRightSize,
            excludedTrailingWidth: excludedTrailingWidth,
            onStateChange: onStateChange,
            onArrow: onArrow,
            onCopyZoneLongPress: onCopyZoneLongPress
        )
        return view
    }

    func updateUIView(_ uiView: PassthroughAttachmentView, context: Context) {
        context.coordinator.passthroughView = uiView
        context.coordinator.configure(
            holdDuration: holdDuration,
            stepPoints: stepPoints,
            isEnabled: isEnabled,
            isArrowTrackpadEnabled: isArrowTrackpadEnabled,
            zone: zone,
            hapticsEnabled: hapticsEnabled,
            excludedBottomRightSize: excludedBottomRightSize,
            excludedTrailingWidth: excludedTrailingWidth,
            onStateChange: onStateChange,
            onArrow: onArrow,
            onCopyZoneLongPress: onCopyZoneLongPress
        )
        if let containerView = uiView.resolveGestureContainerView() {
            context.coordinator.attach(to: containerView)
        }
    }

    static func dismantleUIView(_ uiView: PassthroughAttachmentView, coordinator: Coordinator) {
        uiView.onContainerChange = nil
        coordinator.dismantle()
    }

    /// Zero-hit-test view that resolves the enclosing shared UIKit container view so the
    /// recognizer listens across sibling SwiftUI views without intercepting taps, scrolls,
    /// or pinches itself.
    final class PassthroughAttachmentView: UIView {
        var onContainerChange: (@MainActor (UIView?) -> Void)?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            nil
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            onContainerChange?(resolveGestureContainerView())
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onContainerChange?(resolveGestureContainerView())
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil {
                onContainerChange?(nil)
            }
        }

        func resolveGestureContainerView() -> UIView? {
            guard window != nil else { return nil }
            var responder: UIResponder? = next
            while let current = responder {
                if let viewController = current as? UIViewController,
                   let hostView = viewController.viewIfLoaded {
                    return hostView
                }
                responder = current.next
            }
            var ancestor = superview
            while let parent = ancestor?.superview, !(parent is UIWindow) {
                ancestor = parent
            }
            return ancestor ?? superview
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var engine: ArrowTrackpadEngine
        private var isArrowTrackpadEnabled: Bool
        private var zone: HoldArrowZone
        private var hapticsEnabled: Bool
        private var excludedBottomRightSize: CGSize
        private var excludedTrailingWidth: CGFloat
        private var onStateChange: @MainActor (Bool, ArrowDirection?, Int) -> Void
        private var onArrow: (ArrowDirection) -> Void
        private var onCopyZoneLongPress: (() -> Void)?
        private var activeGestureIsCopyHold = false

        weak var passthroughView: UIView?

        private lazy var longPressRecognizer: UILongPressGestureRecognizer = {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            recognizer.numberOfTouchesRequired = 1
            recognizer.allowableMovement = 14
            recognizer.cancelsTouchesInView = true
            recognizer.delegate = self
            return recognizer
        }()

        private weak var attachedHostView: UIView?
        private var isDismantled = false
        private var isDeferringStateCallbacks = false

        init(
            stepPoints: Double,
            isArrowTrackpadEnabled: Bool,
            zone: HoldArrowZone,
            hapticsEnabled: Bool,
            excludedBottomRightSize: CGSize,
            excludedTrailingWidth: CGFloat,
            onStateChange: @escaping @MainActor (Bool, ArrowDirection?, Int) -> Void,
            onArrow: @escaping (ArrowDirection) -> Void,
            onCopyZoneLongPress: (() -> Void)?
        ) {
            self.engine = ArrowTrackpadEngine(stepPoints: stepPoints)
            self.isArrowTrackpadEnabled = isArrowTrackpadEnabled
            self.zone = zone
            self.hapticsEnabled = hapticsEnabled
            self.excludedBottomRightSize = excludedBottomRightSize
            self.excludedTrailingWidth = excludedTrailingWidth
            self.onStateChange = onStateChange
            self.onArrow = onArrow
            self.onCopyZoneLongPress = onCopyZoneLongPress
            super.init()
        }

        func configure(
            holdDuration: TimeInterval,
            stepPoints: Double,
            isEnabled: Bool,
            isArrowTrackpadEnabled: Bool,
            zone: HoldArrowZone,
            hapticsEnabled: Bool,
            excludedBottomRightSize: CGSize,
            excludedTrailingWidth: CGFloat,
            onStateChange: @escaping @MainActor (Bool, ArrowDirection?, Int) -> Void,
            onArrow: @escaping (ArrowDirection) -> Void,
            onCopyZoneLongPress: (() -> Void)?
        ) {
            isDeferringStateCallbacks = true
            defer { isDeferringStateCallbacks = false }

            engine.stepPoints = stepPoints
            self.isArrowTrackpadEnabled = isArrowTrackpadEnabled
            self.zone = zone
            self.hapticsEnabled = hapticsEnabled
            self.excludedBottomRightSize = excludedBottomRightSize
            self.excludedTrailingWidth = excludedTrailingWidth
            self.onStateChange = onStateChange
            self.onArrow = onArrow
            self.onCopyZoneLongPress = onCopyZoneLongPress
            longPressRecognizer.minimumPressDuration = max(0.12, holdDuration)
            let canRecognizeAnyHold = isEnabled && (isArrowTrackpadEnabled && zone != .off || onCopyZoneLongPress != nil)
            longPressRecognizer.isEnabled = canRecognizeAnyHold
            if !canRecognizeAnyHold, engine.isActive {
                engine.end()
                scheduleInactiveReset()
            }
        }

        func attach(to hostView: UIView?) {
            guard !isDismantled else { return }
            guard attachedHostView !== hostView else { return }
            detach()
            guard let hostView else { return }
            hostView.addGestureRecognizer(longPressRecognizer)
            attachedHostView = hostView
        }

        func detach() {
            isDeferringStateCallbacks = true
            defer { isDeferringStateCallbacks = false }

            if let attachedHostView {
                attachedHostView.removeGestureRecognizer(longPressRecognizer)
            }
            attachedHostView = nil
            if engine.isActive {
                engine.end()
                scheduleInactiveReset()
            }
        }

        func dismantle() {
            isDismantled = true
            passthroughView = nil
            if let attachedHostView {
                attachedHostView.removeGestureRecognizer(longPressRecognizer)
            }
            attachedHostView = nil
            engine.end()
        }

        private func scheduleInactiveReset() {
            Task { @MainActor [weak self] in
                guard let self, !self.isDismantled, !self.engine.isActive else { return }
                self.onStateChange(false, nil, 0)
            }
        }

        private func notifyStateChange(_ active: Bool, _ direction: ArrowDirection?, _ count: Int) {
            guard !isDismantled else { return }
            if isDeferringStateCallbacks {
                Task { @MainActor [weak self] in
                    guard let self, !self.isDismantled else { return }
                    self.onStateChange(
                        self.engine.isActive,
                        self.engine.activeDirection,
                        self.engine.emittedStepCount
                    )
                }
            } else {
                onStateChange(active, direction, count)
            }
        }

        @objc
        private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            let overlayView = passthroughView ?? recognizer.view
            let location = recognizer.location(in: overlayView)

            switch recognizer.state {
            case .began:
                let bounds = overlayView?.bounds ?? .zero
                let isArrowHold = isArrowTrackpadEnabled
                    && HoldArrowTrackpadOverlay.shouldAcceptTouch(
                        at: location,
                        in: bounds,
                        zone: zone,
                        excludedBottomRightSize: excludedBottomRightSize,
                        excludedTrailingWidth: excludedTrailingWidth
                    )

                if isArrowHold {
                    activeGestureIsCopyHold = false
                    engine.begin(at: location)
                    if hapticsEnabled {
                        let pulse = UIImpactFeedbackGenerator(style: .medium)
                        pulse.impactOccurred()
                    }
                    notifyStateChange(true, nil, 0)
                } else if let onCopyZoneLongPress {
                    activeGestureIsCopyHold = true
                    if hapticsEnabled {
                        let pulse = UIImpactFeedbackGenerator(style: .light)
                        pulse.impactOccurred()
                    }
                    onCopyZoneLongPress()
                }

            case .changed:
                guard !activeGestureIsCopyHold else { return }
                let emitted = engine.update(to: location)
                guard !emitted.isEmpty else { return }
                let tick = hapticsEnabled ? UIImpactFeedbackGenerator(style: .light) : nil
                for direction in emitted {
                    tick?.impactOccurred()
                    onArrow(direction)
                }
                notifyStateChange(true, engine.activeDirection, engine.emittedStepCount)

            case .ended, .cancelled, .failed:
                activeGestureIsCopyHold = false
                let wasActive = engine.isActive
                engine.end()
                if wasActive {
                    notifyStateChange(false, nil, 0)
                }

            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let overlayView = passthroughView,
                  overlayView.window != nil,
                  !overlayView.isHidden else {
                return false
            }
            let location = touch.location(in: overlayView)
            if isArrowTrackpadEnabled && HoldArrowTrackpadOverlay.shouldAcceptTouch(
                at: location,
                in: overlayView.bounds,
                zone: zone,
                excludedBottomRightSize: excludedBottomRightSize,
                excludedTrailingWidth: excludedTrailingWidth
            ) {
                return true
            }
            if onCopyZoneLongPress != nil && HoldArrowTrackpadOverlay.shouldAcceptCopyHold(
                at: location,
                in: overlayView.bounds,
                zone: zone,
                isArrowTrackpadEnabled: isArrowTrackpadEnabled,
                excludedBottomRightSize: excludedBottomRightSize,
                excludedTrailingWidth: excludedTrailingWidth
            ) {
                return true
            }
            return false
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer.numberOfTouches == 1
        }
    }
}
