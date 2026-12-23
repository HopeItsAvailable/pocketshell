import SwiftUI
import UIKit

/// Touch-and-hold transparent gesture layer + obsidian/mint directional HUD.
///
/// Passes single taps, quick scrolls, and two-finger pinch-to-zoom transparently through to the
/// underlying terminal canvas. After holding stationary for `holdDuration` (default `0.25s`),
/// engages arrow trackpad mode with a haptic pulse and emits discrete `ArrowDirection` steps as
/// the finger drags in any cardinal direction.
public struct HoldArrowTrackpadOverlay: View {
    private let holdDuration: TimeInterval
    private let stepPoints: Double
    private let isEnabled: Bool
    private let hapticsEnabled: Bool
    private let excludedBottomRightSize: CGSize
    private let onArrow: (ArrowDirection) -> Void

    @State private var isTrackpadActive = false
    @State private var activeDirection: ArrowDirection?
    @State private var stepCount = 0

    public init(
        holdDuration: TimeInterval = 0.25,
        stepPoints: Double = 28.0,
        isEnabled: Bool = true,
        hapticsEnabled: Bool = true,
        excludedBottomRightSize: CGSize = CGSize(width: 92, height: 92),
        onArrow: @escaping (ArrowDirection) -> Void
    ) {
        self.holdDuration = holdDuration
        self.stepPoints = stepPoints
        self.isEnabled = isEnabled
        self.hapticsEnabled = hapticsEnabled
        self.excludedBottomRightSize = excludedBottomRightSize
        self.onArrow = onArrow
    }

    public var body: some View {
        ZStack {
            PassthroughLongPressBridge(
                holdDuration: holdDuration,
                stepPoints: stepPoints,
                isEnabled: isEnabled,
                hapticsEnabled: hapticsEnabled,
                excludedBottomRightSize: excludedBottomRightSize,
                onStateChange: { active, direction, count in
                    withAnimation(.easeOut(duration: 0.14)) {
                        isTrackpadActive = active
                        activeDirection = direction
                        stepCount = count
                    }
                },
                onArrow: onArrow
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
    let hapticsEnabled: Bool
    let excludedBottomRightSize: CGSize
    let onStateChange: (Bool, ArrowDirection?, Int) -> Void
    let onArrow: (ArrowDirection) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            stepPoints: stepPoints,
            hapticsEnabled: hapticsEnabled,
            excludedBottomRightSize: excludedBottomRightSize,
            onStateChange: onStateChange,
            onArrow: onArrow
        )
    }

    func makeUIView(context: Context) -> PassthroughAttachmentView {
        let view = PassthroughAttachmentView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        context.coordinator.passthroughView = view
        view.onSuperviewChange = { [weak coordinator = context.coordinator] hostView in
            coordinator?.attach(to: hostView)
        }
        context.coordinator.configure(
            holdDuration: holdDuration,
            stepPoints: stepPoints,
            isEnabled: isEnabled,
            hapticsEnabled: hapticsEnabled,
            excludedBottomRightSize: excludedBottomRightSize,
            onStateChange: onStateChange,
            onArrow: onArrow
        )
        return view
    }

    func updateUIView(_ uiView: PassthroughAttachmentView, context: Context) {
        context.coordinator.passthroughView = uiView
        context.coordinator.configure(
            holdDuration: holdDuration,
            stepPoints: stepPoints,
            isEnabled: isEnabled,
            hapticsEnabled: hapticsEnabled,
            excludedBottomRightSize: excludedBottomRightSize,
            onStateChange: onStateChange,
            onArrow: onArrow
        )
        if let superview = uiView.superview {
            context.coordinator.attach(to: superview)
        }
    }

    static func dismantleUIView(_ uiView: PassthroughAttachmentView, coordinator: Coordinator) {
        uiView.onSuperviewChange = nil
        coordinator.passthroughView = nil
        coordinator.detach()
    }

    /// Zero-hit-test view that forwards superview attachment so the recognizer listens on the
    /// shared container without ever intercepting taps, scrolls, or pinches itself.
    final class PassthroughAttachmentView: UIView {
        var onSuperviewChange: ((UIView?) -> Void)?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            nil
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            onSuperviewChange?(superview)
        }

        override func willMove(toSuperview newSuperview: UIView?) {
            super.willMove(toSuperview: newSuperview)
            if newSuperview == nil {
                onSuperviewChange?(nil)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var engine: ArrowTrackpadEngine
        private var hapticsEnabled: Bool
        private var excludedBottomRightSize: CGSize
        private var onStateChange: (Bool, ArrowDirection?, Int) -> Void
        private var onArrow: (ArrowDirection) -> Void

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

        init(
            stepPoints: Double,
            hapticsEnabled: Bool,
            excludedBottomRightSize: CGSize,
            onStateChange: @escaping (Bool, ArrowDirection?, Int) -> Void,
            onArrow: @escaping (ArrowDirection) -> Void
        ) {
            self.engine = ArrowTrackpadEngine(stepPoints: stepPoints)
            self.hapticsEnabled = hapticsEnabled
            self.excludedBottomRightSize = excludedBottomRightSize
            self.onStateChange = onStateChange
            self.onArrow = onArrow
            super.init()
        }

        func configure(
            holdDuration: TimeInterval,
            stepPoints: Double,
            isEnabled: Bool,
            hapticsEnabled: Bool,
            excludedBottomRightSize: CGSize,
            onStateChange: @escaping (Bool, ArrowDirection?, Int) -> Void,
            onArrow: @escaping (ArrowDirection) -> Void
        ) {
            longPressRecognizer.minimumPressDuration = max(0.12, holdDuration)
            longPressRecognizer.isEnabled = isEnabled
            engine.stepPoints = stepPoints
            self.hapticsEnabled = hapticsEnabled
            self.excludedBottomRightSize = excludedBottomRightSize
            self.onStateChange = onStateChange
            self.onArrow = onArrow
        }

        func attach(to hostView: UIView?) {
            guard attachedHostView !== hostView else { return }
            detach()
            guard let hostView else { return }
            hostView.addGestureRecognizer(longPressRecognizer)
            attachedHostView = hostView
        }

        func detach() {
            if let attachedHostView {
                attachedHostView.removeGestureRecognizer(longPressRecognizer)
            }
            attachedHostView = nil
            if engine.isActive {
                engine.end()
                onStateChange(false, nil, 0)
            }
        }

        @objc
        private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            let location = recognizer.location(in: recognizer.view)

            switch recognizer.state {
            case .began:
                engine.begin(at: location)
                if hapticsEnabled {
                    let pulse = UIImpactFeedbackGenerator(style: .medium)
                    pulse.impactOccurred()
                }
                onStateChange(true, nil, 0)

            case .changed:
                let emitted = engine.update(to: location)
                guard !emitted.isEmpty else { return }
                let tick = hapticsEnabled ? UIImpactFeedbackGenerator(style: .light) : nil
                for direction in emitted {
                    tick?.impactOccurred()
                    onArrow(direction)
                }
                onStateChange(true, engine.activeDirection, engine.emittedStepCount)

            case .ended, .cancelled, .failed:
                engine.end()
                onStateChange(false, nil, 0)

            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let overlayView = passthroughView else { return false }
            let location = touch.location(in: overlayView)
            guard overlayView.bounds.contains(location) else { return false }

            // Avoid competing with the floating bottom-right CommandDial puck.
            if excludedBottomRightSize.width > 0 && excludedBottomRightSize.height > 0 {
                let puckExclusionRect = CGRect(
                    x: overlayView.bounds.maxX - excludedBottomRightSize.width,
                    y: overlayView.bounds.maxY - excludedBottomRightSize.height,
                    width: excludedBottomRightSize.width,
                    height: excludedBottomRightSize.height
                )
                if puckExclusionRect.contains(location) {
                    return false
                }
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer.numberOfTouches == 1
        }
    }
}
