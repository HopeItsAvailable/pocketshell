import SwiftUI

/// Compact floating dark-glass mini pop-up docked unobtrusively near the bottom of the terminal
/// so the user can read and scroll terminal output comfortably while dictating.
///
/// Layout (single unified mini-card):
/// - Default compact state:
///   - Optional 1–2 line auto-scrolling tail preview (`maxHeight: 34pt`) with subtle expand chevron.
///   - Compact 44pt control row: `✕` Cancel · `⏸/🎙` Pause/Resume · inline coral pulse + status · `✓` Insert · mint `↵` Send.
/// - Expanded state (toggled via chevron): expands the scrollable transcript preview to `160pt`
///   for inspecting long multi-line dictations, then collapses cleanly on tap or session end.
public struct VoiceCapsuleView: View {
    internal struct AccessibilityElementDescriptor: Equatable, Sendable {
        let identifier: String
        let label: String
        let value: String?
        let isEnabled: Bool
    }

    internal enum AccessibilityID {
        static let transcriptPill = "voice.capsule.transcriptPill"
        static let toggleExpand = "voice.capsule.toggleExpand"
        static let errorMessage = "voice.capsule.errorMessage"
        static let dismissError = "voice.capsule.dismissError"
        static let cancel = "voice.capsule.cancel"
        static let pauseResume = "voice.capsule.pauseResume"
        static let insertOnly = "voice.capsule.insertOnly"
        static let insertAndEnter = "voice.capsule.insertAndEnter"
    }

    internal enum AccessibilityLabel {
        static let transcriptPill = "Live voice transcript"
        static let expandTranscript = "Expand live transcript"
        static let collapseTranscript = "Collapse live transcript"
        static let dismissError = "Dismiss voice error"
        static let cancel = "Cancel voice input"
        static let pause = "Pause voice input"
        static let resume = "Resume voice input"
        static let insertOnly = "Insert transcript without Enter"
        static let insertAndEnter = "Insert transcript and press Enter"
    }

    /// Default compact 1–2 line transcript tail height.
    internal static let compactTranscriptMaxHeight: CGFloat = 34
    /// Expanded scrollable transcript height when the user taps the expand chevron.
    internal static let expandedTranscriptMaxHeight: CGFloat = 160
    /// Compact circular control button diameter.
    internal static let controlButtonSize: CGFloat = 32

    @Bindable private var stateMachine: VoiceSessionStateMachine

    public init(stateMachine: VoiceSessionStateMachine) {
        self.stateMachine = stateMachine
    }

    internal var isExpanded: Bool {
        stateMachine.isTranscriptExpanded
    }

    internal var activeTranscriptMaxHeight: CGFloat {
        isExpanded ? Self.expandedTranscriptMaxHeight : Self.compactTranscriptMaxHeight
    }

    internal var toggleExpandAccessibilityLabel: String {
        isExpanded ? AccessibilityLabel.collapseTranscript : AccessibilityLabel.expandTranscript
    }

    internal var transcriptPillText: String? {
        guard stateMachine.state.isActive, !stateMachine.trimmedTranscript.isEmpty else {
            return nil
        }
        return stateMachine.trimmedTranscript
    }

    internal var autoEnterHintText: String? {
        guard stateMachine.state.isActive,
              stateMachine.trimmedTranscript.isEmpty,
              stateMachine.autoEnterEnabled else {
            return nil
        }
        return stateMachine.isPushToTalkActive ? "Release to send" : "AUTO ↵"
    }

    internal var pauseResumeAccessibilityLabel: String {
        stateMachine.state == .listening ? AccessibilityLabel.pause : AccessibilityLabel.resume
    }

    internal var isPauseResumeEnabled: Bool {
        stateMachine.state == .listening || stateMachine.state == .paused || stateMachine.state == .finalizing
    }

    internal var accessibilityDescriptors: [AccessibilityElementDescriptor] {
        var descriptors: [AccessibilityElementDescriptor] = []
        if let voiceError = stateMachine.state.error {
            descriptors.append(
                AccessibilityElementDescriptor(
                    identifier: AccessibilityID.errorMessage,
                    label: voiceError.localizedDescription,
                    value: nil,
                    isEnabled: true
                )
            )
            descriptors.append(
                AccessibilityElementDescriptor(
                    identifier: AccessibilityID.dismissError,
                    label: AccessibilityLabel.dismissError,
                    value: nil,
                    isEnabled: true
                )
            )
        } else if let text = transcriptPillText {
            descriptors.append(
                AccessibilityElementDescriptor(
                    identifier: AccessibilityID.transcriptPill,
                    label: AccessibilityLabel.transcriptPill,
                    value: text,
                    isEnabled: true
                )
            )
            descriptors.append(
                AccessibilityElementDescriptor(
                    identifier: AccessibilityID.toggleExpand,
                    label: toggleExpandAccessibilityLabel,
                    value: nil,
                    isEnabled: true
                )
            )
        }

        if stateMachine.state.isActive {
            let canCommit = stateMachine.canCommitNow
            descriptors.append(
                AccessibilityElementDescriptor(
                    identifier: AccessibilityID.cancel,
                    label: AccessibilityLabel.cancel,
                    value: nil,
                    isEnabled: true
                )
            )
            descriptors.append(
                AccessibilityElementDescriptor(
                    identifier: AccessibilityID.pauseResume,
                    label: pauseResumeAccessibilityLabel,
                    value: nil,
                    isEnabled: isPauseResumeEnabled
                )
            )
            descriptors.append(
                AccessibilityElementDescriptor(
                    identifier: AccessibilityID.insertOnly,
                    label: AccessibilityLabel.insertOnly,
                    value: nil,
                    isEnabled: canCommit
                )
            )
            descriptors.append(
                AccessibilityElementDescriptor(
                    identifier: AccessibilityID.insertAndEnter,
                    label: AccessibilityLabel.insertAndEnter,
                    value: nil,
                    isEnabled: canCommit
                )
            )
        }
        return descriptors
    }

    internal func performToggleExpanded() {
        stateMachine.isTranscriptExpanded.toggle()
    }

    internal func performCancel() {
        stateMachine.cancel()
    }

    internal func performPauseOrResume() async {
        if stateMachine.state == .listening {
            stateMachine.pauseListening()
        } else if stateMachine.state == .paused || stateMachine.state == .finalizing {
            await stateMachine.resumeListening()
        }
    }

    @discardableResult
    internal func performInsertOnly() -> VoiceCommitEvent? {
        stateMachine.commitInsertOnly()
    }

    @discardableResult
    internal func performInsertAndEnter() -> VoiceCommitEvent? {
        stateMachine.commitInsertAndEnter()
    }

    internal func performDismissError() {
        stateMachine.dismissError()
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let voiceError = stateMachine.state.error {
                errorBanner(voiceError)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if stateMachine.state.isActive {
                miniPopupCard
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 6)
        .animation(.spring(response: 0.24, dampingFraction: 0.88), value: stateMachine.state)
        .animation(.spring(response: 0.24, dampingFraction: 0.88), value: stateMachine.isTranscriptExpanded)
        .animation(.easeOut(duration: 0.12), value: stateMachine.transcript)
    }

    // MARK: - Compact Unified Mini Pop-Up

    private var miniPopupCard: some View {
        let cornerRadius: CGFloat = transcriptPillText == nil ? 22 : 16
        return VStack(spacing: 0) {
            if let text = transcriptPillText {
                compactTranscriptSection(text: text)

                Rectangle()
                    .fill(VoiceMediaTheme.hairlineBorder.opacity(0.75))
                    .frame(height: 0.5)
            }

            compactControlRow
        }
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(VoiceMediaTheme.elevatedSurface.opacity(0.90))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    stateMachine.state == .listening
                        ? VoiceMediaTheme.coralAccent.opacity(0.42)
                        : VoiceMediaTheme.hairlineBorder,
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(0.42), radius: 12, x: 0, y: 5)
    }

    private func compactTranscriptSection(text: String) -> some View {
        HStack(alignment: isExpanded ? .top : .center, spacing: 6) {
            ViewThatFits(in: .vertical) {
                transcriptTextView(text)
                    .fixedSize(horizontal: false, vertical: true)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: isExpanded) {
                        VStack(alignment: .leading, spacing: 0) {
                            transcriptTextView(text)
                            Color.clear
                                .frame(height: 1)
                                .id("voice.transcript.bottom")
                        }
                    }
                    .onAppear {
                        proxy.scrollTo("voice.transcript.bottom", anchor: .bottom)
                    }
                    .onChange(of: text) { _, _ in
                        proxy.scrollTo("voice.transcript.bottom", anchor: .bottom)
                    }
                    .onChange(of: stateMachine.isTranscriptExpanded) { _, _ in
                        proxy.scrollTo("voice.transcript.bottom", anchor: .bottom)
                    }
                }
            }
            .frame(maxHeight: activeTranscriptMaxHeight)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(AccessibilityLabel.transcriptPill)
            .accessibilityValue(text)
            .accessibilityIdentifier(AccessibilityID.transcriptPill)

            if stateMachine.autoEnterEnabled {
                autoEnterTag()
            }

            expandToggleButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func transcriptTextView(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .lineSpacing(1.5)
            .foregroundStyle(VoiceMediaTheme.primaryText)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var expandToggleButton: some View {
        Button {
            performToggleExpanded()
        } label: {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(VoiceMediaTheme.secondaryText)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(VoiceMediaTheme.controlFill.opacity(0.85))
                )
                .overlay(
                    Circle()
                        .strokeBorder(VoiceMediaTheme.hairlineBorder, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(toggleExpandAccessibilityLabel)
        .accessibilityIdentifier(AccessibilityID.toggleExpand)
    }

    private var compactControlRow: some View {
        HStack(spacing: 6) {
            cancelButton
            pauseResumeButton

            Spacer(minLength: 2)

            HStack(spacing: 6) {
                if stateMachine.state == .transcribing {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                        .tint(VoiceMediaTheme.mintAccent)
                        .frame(height: 14)
                } else {
                    VoiceWaveformView(
                        levels: stateMachine.audioLevels,
                        isActive: stateMachine.state == .listening,
                        barCount: 5,
                        maxHeight: 14
                    )
                }

                statusLabel

                if let hintText = autoEnterHintText {
                    autoEnterTag(hintText)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 2)

            insertOnlyButton
            insertAndEnterButton
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func autoEnterTag(_ text: String = "AUTO ↵") -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .lineLimit(1)
            .foregroundStyle(VoiceMediaTheme.mintAccent)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(VoiceMediaTheme.mintAccent.opacity(0.14))
            )
            .overlay(
                Capsule()
                    .strokeBorder(VoiceMediaTheme.mintAccent.opacity(0.35), lineWidth: 0.75)
            )
    }

    private func errorBanner(_ voiceError: VoiceError) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "mic.slash.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VoiceMediaTheme.coralAccent)

            Text(voiceError.localizedDescription)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(VoiceMediaTheme.primaryText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier(AccessibilityID.errorMessage)

            Button {
                performDismissError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(VoiceMediaTheme.secondaryText)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(VoiceMediaTheme.controlFill))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AccessibilityLabel.dismissError)
            .accessibilityIdentifier(AccessibilityID.dismissError)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(VoiceMediaTheme.elevatedSurface.opacity(0.92))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(VoiceMediaTheme.coralAccent.opacity(0.55), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.38), radius: 10, x: 0, y: 4)
    }

    // MARK: - Compact Controls

    private var cancelButton: some View {
        Button {
            performCancel()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VoiceMediaTheme.coralAccent)
                .frame(width: Self.controlButtonSize, height: Self.controlButtonSize)
                .background(
                    Circle()
                        .fill(VoiceMediaTheme.controlFill.opacity(0.92))
                )
                .overlay(
                    Circle()
                        .strokeBorder(VoiceMediaTheme.hairlineBorder, lineWidth: 1)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AccessibilityLabel.cancel)
        .accessibilityIdentifier(AccessibilityID.cancel)
    }

    private var pauseResumeButton: some View {
        let isListening = stateMachine.state == .listening
        let isEnabled = isPauseResumeEnabled
        return Button {
            Task { @MainActor in
                await performPauseOrResume()
            }
        } label: {
            Image(systemName: isListening ? "pause.fill" : "mic.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(
                    isEnabled
                        ? (isListening ? VoiceMediaTheme.primaryText : VoiceMediaTheme.mintAccent)
                        : VoiceMediaTheme.secondaryText.opacity(0.45)
                )
                .frame(width: Self.controlButtonSize, height: Self.controlButtonSize)
                .background(
                    Circle()
                        .fill(VoiceMediaTheme.controlFill.opacity(0.92))
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            (!isListening && isEnabled)
                                ? VoiceMediaTheme.mintAccent.opacity(0.45)
                                : VoiceMediaTheme.hairlineBorder,
                            lineWidth: 1
                        )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(pauseResumeAccessibilityLabel)
        .accessibilityIdentifier(AccessibilityID.pauseResume)
    }

    private var insertOnlyButton: some View {
        let canCommit = stateMachine.canCommitNow
        return Button {
            _ = performInsertOnly()
        } label: {
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(
                    canCommit
                        ? VoiceMediaTheme.mintAccent
                        : VoiceMediaTheme.mintAccent.opacity(0.35)
                )
                .frame(width: Self.controlButtonSize, height: Self.controlButtonSize)
                .background(
                    Circle()
                        .fill(VoiceMediaTheme.controlFill.opacity(0.92))
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            canCommit
                                ? VoiceMediaTheme.mintAccent.opacity(0.45)
                                : VoiceMediaTheme.hairlineBorder,
                            lineWidth: 1
                        )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canCommit)
        .accessibilityLabel(AccessibilityLabel.insertOnly)
        .accessibilityIdentifier(AccessibilityID.insertOnly)
    }

    private var insertAndEnterButton: some View {
        let canCommit = stateMachine.canCommitNow
        return Button {
            _ = performInsertAndEnter()
        } label: {
            Image(systemName: "return")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(VoiceMediaTheme.obsidianBackground)
                .frame(width: Self.controlButtonSize, height: Self.controlButtonSize)
                .background(
                    Circle()
                        .fill(
                            canCommit
                                ? VoiceMediaTheme.mintAccent
                                : VoiceMediaTheme.mintAccent.opacity(0.38)
                        )
                )
                .shadow(
                    color: canCommit ? VoiceMediaTheme.mintAccent.opacity(0.35) : .clear,
                    radius: 8,
                    x: 0,
                    y: 2
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canCommit)
        .accessibilityLabel(AccessibilityLabel.insertAndEnter)
        .accessibilityIdentifier(AccessibilityID.insertAndEnter)
    }

    private var statusLabel: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 5.5, height: 5.5)

            Text(statusText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(VoiceMediaTheme.primaryText.opacity(0.92))
                .lineLimit(1)
        }
    }

    private var statusDotColor: Color {
        switch stateMachine.state {
        case .listening:
            return VoiceMediaTheme.coralAccent
        case .paused:
            return Color(red: 0.98, green: 0.75, blue: 0.25)
        case .transcribing, .finalizing:
            return VoiceMediaTheme.mintAccent
        case .requestingPermission, .idle, .error:
            return VoiceMediaTheme.secondaryText
        }
    }

    internal var statusText: String {
        switch stateMachine.state {
        case .requestingPermission:
            return "Starting…"
        case .listening:
            return "Speak now"
        case .paused:
            return "Paused"
        case .transcribing:
            return "Transcribing…"
        case .finalizing:
            return "Review"
        case .idle, .error:
            return ""
        }
    }
}

/// Coral-red animated waveform bar visualizer for the floating voice mini pop-up.
public struct VoiceWaveformView: View {
    public let levels: [CGFloat]
    public let isActive: Bool
    public let barCount: Int
    public let maxHeight: CGFloat

    public init(
        levels: [CGFloat],
        isActive: Bool,
        barCount: Int = 7,
        maxHeight: CGFloat = 22
    ) {
        self.levels = levels
        self.isActive = isActive
        self.barCount = max(1, barCount)
        self.maxHeight = max(8, maxHeight)
    }

    public var body: some View {
        let samples = normalizedSamples(count: barCount)
        let barWidth: CGFloat = maxHeight <= 16 ? 2.5 : 3.5
        let spacing: CGFloat = maxHeight <= 16 ? 2.0 : 3.5

        HStack(alignment: .center, spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { index in
                Capsule()
                    .fill(VoiceMediaTheme.coralAccent)
                    .frame(
                        width: barWidth,
                        height: barHeight(for: samples[index], index: index, total: barCount)
                    )
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.08), value: samples)
        .accessibilityHidden(true)
    }

    private func normalizedSamples(count: Int) -> [CGFloat] {
        guard !levels.isEmpty else {
            return Array(repeating: 0, count: count)
        }
        if levels.count >= count {
            return Array(levels.suffix(count))
        }
        let padding = Array(repeating: CGFloat(0), count: count - levels.count)
        return padding + levels
    }

    private func barHeight(for level: CGFloat, index: Int, total: Int) -> CGFloat {
        let minHeight: CGFloat = maxHeight <= 16 ? 3.5 : 5
        guard isActive else {
            return minHeight
        }

        let center = CGFloat(total - 1) / 2.0
        let distance = abs(CGFloat(index) - center) / max(center, 1)
        let shapeWeight = max(0.35, 1.0 - distance * 0.55)
        let clamped = min(max(level, 0.08), 1.0)
        return minHeight + (maxHeight - minHeight) * clamped * shapeWeight
    }
}

/// Single-tap hands-free microphone control:
/// - Tap once while idle (or after an error) to start non-push-to-talk listening (`pushToTalk: false`),
///   keeping `VoiceCapsuleView` open until the user taps `✓`, `↵`, or `✕`.
/// - Tap again while active to cancel and dismiss cleanly.
public struct VoicePushToTalkButton: View {
    internal enum Accessibility {
        static let identifier = "voice.tapToSpeak.button"
        static let startLabel = "Tap to speak"
        static let stopLabel = "Stop voice input"
    }

    @Bindable private var stateMachine: VoiceSessionStateMachine
    private let onBeforeStart: (@MainActor () -> Void)?
    @State private var toggleTask: Task<Void, Never>?

    public init(
        stateMachine: VoiceSessionStateMachine,
        onBeforeStart: (@MainActor () -> Void)? = nil
    ) {
        self.stateMachine = stateMachine
        self.onBeforeStart = onBeforeStart
    }

    internal var accessibilityLabelText: String {
        stateMachine.state.isActive ? Accessibility.stopLabel : Accessibility.startLabel
    }

    internal func performTap() async {
        if stateMachine.state.isActive {
            stateMachine.cancel()
        } else {
            onBeforeStart?()
            await stateMachine.startListening(pushToTalk: false)
        }
    }

    public var body: some View {
        let isActive = stateMachine.state.isActive
        Button {
            if stateMachine.state.isActive {
                toggleTask?.cancel()
                toggleTask = nil
                stateMachine.cancel()
            } else {
                toggleTask?.cancel()
                toggleTask = Task {
                    await performTap()
                }
            }
        } label: {
            Image(systemName: isActive ? "mic.fill" : "mic")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(
                    isActive
                        ? VoiceMediaTheme.coralAccent
                        : VoiceMediaTheme.primaryText
                )
                .frame(width: 44, height: 44)
                .background(
                    Circle()
                        .fill(
                            isActive
                                ? VoiceMediaTheme.coralAccent.opacity(0.18)
                                : VoiceMediaTheme.controlFill
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive
                                ? VoiceMediaTheme.coralAccent.opacity(0.6)
                                : VoiceMediaTheme.hairlineBorder,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityIdentifier(Accessibility.identifier)
    }
}
