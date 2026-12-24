import SwiftUI
import UIKit

/// Floating bottom-right SSHHIP-inspired radial `⌘` CommandDial.
///
/// Supports both tap-to-navigate and press-and-drag radial selection with a live floating
/// breadcrumb pill (`⌘ ▸ Input ▸ Image`, `⌘ ▸ Tmux ▸ Windows ▸ Next`), mint active highlights,
/// and tactile `UISelectionFeedbackGenerator` feedback.
public struct CommandDialView: View {
    @Binding private var stateMachine: CommandDialStateMachine
    private let hapticsEnabled: Bool
    private let onAction: (CommandDialAction) -> Void

    @State private var isDraggingHub = false

    private let hubSize: CGFloat = 58
    private var dialCoordinateSpace: NamedCoordinateSpace {
        .named("PocketshellCommandDial")
    }

    public init(
        stateMachine: Binding<CommandDialStateMachine>,
        hapticsEnabled: Bool = true,
        onAction: @escaping (CommandDialAction) -> Void
    ) {
        self._stateMachine = stateMachine
        self.hapticsEnabled = hapticsEnabled
        self.onAction = onAction
    }

    public var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if stateMachine.isOpen {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            stateMachine.close()
                        }
                    }
                    .transition(.opacity)
            }

            dialCluster
                .padding(.trailing, 20)
                .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .coordinateSpace(dialCoordinateSpace)
    }

    // MARK: - Radial Cluster

    private var dialCluster: some View {
        let nodes = stateMachine.currentNodes
        let radius = arcRadius(for: nodes.count)
        let nodeDiameter = nodeSize(for: nodes.count)

        return ZStack(alignment: .bottomTrailing) {
            if stateMachine.isOpen {
                // Concentric dashed guide rings anchored on the hub center.
                concentricGuideRings(radius: radius)
                    .offset(x: 0, y: 0)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .bottomTrailing)))

                // Floating live breadcrumb pill positioned cleanly above the arc.
                breadcrumbPill
                    .offset(x: 0, y: -(radius + nodeDiameter * 0.5 + 34))
                    .transition(.opacity.combined(with: .move(edge: .bottom)))

                // Quarter-circle radial nodes.
                ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                    let point = nodeOffset(index: index, total: nodes.count, radius: radius)
                    let isHighlighted = stateMachine.highlightedNodeID == node.id

                    radialNodeButton(node: node, diameter: nodeDiameter, isHighlighted: isHighlighted)
                        .offset(x: point.x, y: point.y)
                        .transition(
                            .scale(scale: 0.35, anchor: .bottomTrailing)
                                .combined(with: .opacity)
                        )
                }
            }

            hubPuck
        }
    }

    private func concentricGuideRings(radius: CGFloat) -> some View {
        ZStack {
            Circle()
                .strokeBorder(
                    ObsidianTheme.border.opacity(0.7),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 6])
                )
                .frame(width: radius * 2, height: radius * 2)

            Circle()
                .strokeBorder(
                    ObsidianTheme.border.opacity(0.4),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 7])
                )
                .frame(width: radius * 1.25, height: radius * 1.25)
        }
        .frame(width: hubSize, height: hubSize)
    }

    private var breadcrumbPill: some View {
        let segments = stateMachine.breadcrumbSegments
        return HStack(spacing: 6) {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                if index > 0 {
                    Image(systemName: "arrowtriangle.right.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(ObsidianTheme.textMuted)
                }

                let isLeaf = index == segments.count - 1 && segments.count > 1
                Text(segment)
                    .font(ObsidianTheme.breadcrumbFont)
                    .foregroundStyle(isLeaf ? ObsidianTheme.textPrimary : ObsidianTheme.mintAccent)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .obsidianGlassPill(isHighlighted: true)
        .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 6)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stateMachine.breadcrumbText)
    }

    private func radialNodeButton(
        node: CommandDialNode,
        diameter: CGFloat,
        isHighlighted: Bool
    ) -> some View {
        Button {
            handleNodeTap(node)
        } label: {
            ZStack {
                Circle()
                    .fill(
                        isHighlighted
                            ? ObsidianTheme.mintAccent
                            : ObsidianTheme.elevatedSurface.opacity(0.95)
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isHighlighted
                                    ? ObsidianTheme.mintAccent
                                    : ObsidianTheme.border.opacity(0.95),
                                lineWidth: 1
                            )
                    )
                    .shadow(
                        color: isHighlighted
                            ? ObsidianTheme.mintAccent.opacity(0.42)
                            : Color.black.opacity(0.45),
                        radius: isHighlighted ? 12 : 8,
                        x: 0,
                        y: 4
                    )

                if let shortText = node.shortText {
                    Text(shortText)
                        .font(.system(size: shortText.count > 3 ? 10 : 12, weight: .bold, design: .rounded))
                        .foregroundStyle(isHighlighted ? ObsidianTheme.background : ObsidianTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 4)
                } else {
                    Image(systemName: node.symbolName)
                        .font(.system(size: diameter * 0.39, weight: .semibold))
                        .foregroundStyle(isHighlighted ? ObsidianTheme.background : ObsidianTheme.textPrimary)
                }
            }
            .frame(width: diameter, height: diameter)
            .scaleEffect(isHighlighted ? 1.12 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.72), value: isHighlighted)
        }
        .buttonStyle(.plain)
        .frame(width: hubSize, height: hubSize)
        .accessibilityLabel(node.title)
    }

    private var hubPuck: some View {
        let showBackArrow = stateMachine.isOpen && stateMachine.canGoBack

        return ZStack {
            Circle()
                .fill(ObsidianTheme.surface.opacity(0.92))
                .overlay(
                    Circle()
                        .strokeBorder(
                            stateMachine.isOpen
                                ? ObsidianTheme.mintAccent.opacity(0.55)
                                : ObsidianTheme.border,
                            lineWidth: 1.25
                        )
                )
                .shadow(color: Color.black.opacity(0.5), radius: 14, x: 0, y: 6)

            Image(systemName: showBackArrow ? "chevron.left" : "command")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(ObsidianTheme.mintAccent)
        }
        .frame(width: hubSize, height: hubSize)
        .contentShape(Circle())
        .gesture(hubDragOrTapGesture)
        .scaleEffect(isDraggingHub ? 0.94 : 1.0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showBackArrow ? "Command dial back" : (stateMachine.isOpen ? "Close command dial" : "Open command dial"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            handleHubTap()
        }
    }

    // MARK: - Press-and-Drag + Tap Gesture

    private var hubDragOrTapGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: dialCoordinateSpace)
            .onChanged { value in
                let distance = CGFloat(hypot(Double(value.translation.width), Double(value.translation.height)))
                if distance >= 22 {
                    if !isDraggingHub {
                        isDraggingHub = true
                    }
                    if !stateMachine.isOpen {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                            stateMachine.open()
                        }
                        triggerSelectionHaptic()
                    }
                    updateHighlight(for: value.translation)
                } else if isDraggingHub {
                    stateMachine.highlight(nodeID: nil)
                }
            }
            .onEnded { value in
                let distance = CGFloat(hypot(Double(value.translation.width), Double(value.translation.height)))
                defer { isDraggingHub = false }

                if distance < 22 {
                    handleHubTap()
                    return
                }

                let hadHighlight = stateMachine.highlightedNodeID != nil
                withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                    if let action = stateMachine.commitHighlighted() {
                        triggerCommitHaptic()
                        onAction(action)
                    } else if hadHighlight {
                        triggerSelectionHaptic()
                    }
                }
            }
    }

    private func handleHubTap() {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
            if !stateMachine.isOpen {
                stateMachine.open()
            } else if stateMachine.canGoBack {
                stateMachine.goBack()
            } else {
                stateMachine.close()
            }
        }
        triggerSelectionHaptic()
    }

    private func handleNodeTap(_ node: CommandDialNode) {
        withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
            if let action = stateMachine.select(nodeID: node.id) {
                triggerCommitHaptic()
                onAction(action)
            } else {
                triggerSelectionHaptic()
            }
        }
    }

    private func updateHighlight(for translation: CGSize) {
        let nodes = stateMachine.currentNodes
        guard !nodes.isEmpty else { return }

        let radius = arcRadius(for: nodes.count)
        let dragPoint = CGPoint(x: translation.width, y: translation.height)

        var bestNodeID: String?
        var bestDistance = CGFloat.greatestFiniteMagnitude

        for (index, node) in nodes.enumerated() {
            let nodePoint = nodeOffset(index: index, total: nodes.count, radius: radius)
            let dist = CGFloat(hypot(Double(dragPoint.x - nodePoint.x), Double(dragPoint.y - nodePoint.y)))
            if dist < bestDistance {
                bestDistance = dist
                bestNodeID = node.id
            }
        }

        // Only lock onto a node when the finger is reasonably near the arc.
        let resolvedID = bestDistance <= 78 ? bestNodeID : nil
        if stateMachine.highlightedNodeID != resolvedID {
            stateMachine.highlight(nodeID: resolvedID)
            if resolvedID != nil {
                triggerSelectionHaptic()
            }
        }
    }

    // MARK: - Quarter-Circle Arc Geometry

    private func arcRadius(for count: Int) -> CGFloat {
        switch count {
        case 0...4:
            return 116
        case 5:
            return 126
        default:
            return 154
        }
    }

    private func nodeSize(for count: Int) -> CGFloat {
        count >= 6 ? 42 : 48
    }

    /// Computes node center offset relative to the bottom-right hub center.
    /// Places nodes along the top-left quarter-circle arc (`-88°` up to `-178°` left, or `-184°` when `total >= 6`).
    private func nodeOffset(index: Int, total: Int, radius: CGFloat) -> CGPoint {
        guard total > 0 else { return .zero }
        let startDegrees: Double = -88.0
        let endDegrees: Double = total >= 6 ? -184.0 : -178.0

        let angleDegrees: Double
        if total == 1 {
            angleDegrees = -135.0
        } else {
            let fraction = Double(index) / Double(total - 1)
            angleDegrees = startDegrees + (endDegrees - startDegrees) * fraction
        }

        let radians = angleDegrees * .pi / 180.0
        return CGPoint(
            x: CGFloat(cos(radians)) * radius,
            y: CGFloat(sin(radians)) * radius
        )
    }

    // MARK: - Haptics

    private func triggerSelectionHaptic() {
        guard hapticsEnabled else { return }
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }

    private func triggerCommitHaptic() {
        guard hapticsEnabled else { return }
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }
}
