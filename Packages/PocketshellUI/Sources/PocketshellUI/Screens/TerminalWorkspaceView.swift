import SwiftUI

/// Composable hybrid terminal workspace combining:
/// - Termius-style `SessionTabStripView` (auto-hides when `<= 1` tab)
/// - Generic `@ViewBuilder terminalCanvas` slot with `HoldArrowTrackpadOverlay`
/// - Dismissible reconnect banner
/// - Floating SSHHIP-style `CommandDialView`
/// - Pluggable `@ViewBuilder voiceOverlay` and `@ViewBuilder uploadBanner` slots
/// - Collapsible `ExtraKeysDrawerView` docked at the bottom
/// - Safe `URLConfirmationSheet` for multi-line wrapped URLs
public struct TerminalWorkspaceView<
    TerminalCanvas: View,
    VoiceOverlay: View,
    UploadBanner: View
>: View {
    private let tabs: [SessionTabModel]
    private let activeTabID: UUID?
    private let settings: PocketshellSettingsModel
    private let snippets: [QuickSnippetModel]
    private let isVoiceOverlayPresented: Bool
    private let isSelectModeActive: Bool

    @Binding private var keyEncoder: QuickKeyEncoder
    @Binding private var drawerPanel: ExtraKeysDrawerPanel
    @Binding private var isExtraKeysVisible: Bool
    @Binding private var pendingURL: URLConfirmationPayload?

    private let onBackToHosts: () -> Void
    private let onOpenSettings: () -> Void
    private let onSelectTab: (UUID) -> Void
    private let onCloseTab: (UUID) -> Void
    private let onAddTab: () -> Void
    private let onReconnect: () -> Void
    private let onSendSequence: (String) -> Void
    private let onCommandDialAction: (CommandDialAction) -> Void
    private let onVoiceTap: () -> Void
    private let onImageTap: () -> Void
    private let onRequestCopyScreen: (() -> Void)?
    private let onExitSelectMode: (() -> Void)?
    private let onInsertSnippet: (QuickSnippetModel, Bool) -> Void
    private let onAddSnippet: (QuickSnippetModel) -> Void
    private let onDeleteSnippet: (UUID) -> Void
    private let onOpenURL: (URL) -> Void

    private let terminalCanvas: () -> TerminalCanvas
    private let voiceOverlay: () -> VoiceOverlay
    private let uploadBanner: () -> UploadBanner

    @State private var dialStateMachine: CommandDialStateMachine
    @State private var isReconnectBannerDismissed = false

    public init(
        tabs: [SessionTabModel],
        activeTabID: UUID?,
        settings: PocketshellSettingsModel = PocketshellSettingsModel(),
        snippets: [QuickSnippetModel] = QuickSnippetModel.defaults,
        isVoiceOverlayPresented: Bool = false,
        isSelectModeActive: Bool = false,
        keyEncoder: Binding<QuickKeyEncoder>,
        drawerPanel: Binding<ExtraKeysDrawerPanel>,
        isExtraKeysVisible: Binding<Bool>,
        pendingURL: Binding<URLConfirmationPayload?>,
        onBackToHosts: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onSelectTab: @escaping (UUID) -> Void,
        onCloseTab: @escaping (UUID) -> Void,
        onAddTab: @escaping () -> Void,
        onReconnect: @escaping () -> Void,
        onSendSequence: @escaping (String) -> Void,
        onCommandDialAction: @escaping (CommandDialAction) -> Void,
        onVoiceTap: @escaping () -> Void,
        onImageTap: @escaping () -> Void,
        onRequestCopyScreen: (() -> Void)? = nil,
        onExitSelectMode: (() -> Void)? = nil,
        onInsertSnippet: @escaping (QuickSnippetModel, Bool) -> Void,
        onAddSnippet: @escaping (QuickSnippetModel) -> Void,
        onDeleteSnippet: @escaping (UUID) -> Void,
        onOpenURL: @escaping (URL) -> Void,
        @ViewBuilder terminalCanvas: @escaping () -> TerminalCanvas,
        @ViewBuilder voiceOverlay: @escaping () -> VoiceOverlay,
        @ViewBuilder uploadBanner: @escaping () -> UploadBanner
    ) {
        self.tabs = tabs
        self.activeTabID = activeTabID
        self.settings = settings
        self.snippets = snippets
        self.isVoiceOverlayPresented = isVoiceOverlayPresented
        self.isSelectModeActive = isSelectModeActive
        self._keyEncoder = keyEncoder
        self._drawerPanel = drawerPanel
        self._isExtraKeysVisible = isExtraKeysVisible
        self._pendingURL = pendingURL
        self.onBackToHosts = onBackToHosts
        self.onOpenSettings = onOpenSettings
        self.onSelectTab = onSelectTab
        self.onCloseTab = onCloseTab
        self.onAddTab = onAddTab
        self.onReconnect = onReconnect
        self.onSendSequence = onSendSequence
        self.onCommandDialAction = onCommandDialAction
        self.onVoiceTap = onVoiceTap
        self.onImageTap = onImageTap
        self.onRequestCopyScreen = onRequestCopyScreen
        self.onExitSelectMode = onExitSelectMode
        self.onInsertSnippet = onInsertSnippet
        self.onAddSnippet = onAddSnippet
        self.onDeleteSnippet = onDeleteSnippet
        self.onOpenURL = onOpenURL
        self.terminalCanvas = terminalCanvas
        self.voiceOverlay = voiceOverlay
        self.uploadBanner = uploadBanner
        self._dialStateMachine = State(
            initialValue: CommandDialStateMachine(
                rootNodes: CommandDialNode.rootNodes(customSlot: settings.dialCustomSlot)
            )
        )
    }

    private var activeTab: SessionTabModel? {
        if let activeTabID, let match = tabs.first(where: { $0.id == activeTabID }) {
            return match
        }
        return tabs.first
    }

    private var activeStatus: SessionConnectionStatus {
        activeTab?.status ?? .connected
    }

    public var body: some View {
        VStack(spacing: 0) {
            workspaceTopChrome

            SessionTabStripView(
                tabs: tabs,
                activeTabID: activeTab?.id,
                onSelectTab: onSelectTab,
                onCloseTab: onCloseTab,
                onAddTab: onAddTab
            )

            if activeStatus.needsReconnectBanner && !isReconnectBannerDismissed {
                reconnectBanner
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Main terminal viewport with Touch-and-Hold Arrow Trackpad & floating overlays.
            // Overlays are anchored to top/bottom edges so the middle terminal canvas remains 100%
            // unobstructed for scrolling even while Voice Dictation is active.
            ZStack {
                terminalCanvas()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                HoldArrowTrackpadOverlay(
                    holdDuration: settings.trackpadHoldDurationSeconds,
                    stepPoints: settings.trackpadStepPoints,
                    isEnabled: !dialStateMachine.isOpen && !isVoiceOverlayPresented && !isSelectModeActive,
                    isArrowTrackpadEnabled: settings.holdArrowEnabled,
                    zone: settings.holdArrowZone,
                    hapticsEnabled: settings.hapticsEnabled,
                    excludedTrailingWidth: TerminalScrollbarOverlay.touchStripWidth + 4,
                    onArrow: { direction in
                        onSendSequence(direction.ansiSequence)
                    },
                    onCopyZoneLongPress: onRequestCopyScreen
                )

                if !isVoiceOverlayPresented {
                    CommandDialView(
                        stateMachine: $dialStateMachine,
                        hapticsEnabled: settings.hapticsEnabled,
                        onAction: handleDialAction
                    )
                }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if isSelectModeActive {
                        selectModeBanner
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    uploadBanner()
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }
            .overlay(alignment: .bottom) {
                if isVoiceOverlayPresented {
                    voiceOverlay()
                        .padding(.horizontal, 12)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isExtraKeysVisible {
                ExtraKeysDrawerView(
                    encoder: $keyEncoder,
                    activePanel: $drawerPanel,
                    snippets: snippets,
                    hapticsEnabled: settings.hapticsEnabled,
                    onSendSequence: onSendSequence,
                    onVoiceTap: onVoiceTap,
                    onImageTap: onImageTap,
                    onCopyScreenTap: onRequestCopyScreen,
                    onInsertSnippet: onInsertSnippet,
                    onAddSnippet: onAddSnippet,
                    onDeleteSnippet: onDeleteSnippet
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(ObsidianTheme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: settings.dialCustomSlot) { _, newSlot in
            dialStateMachine = CommandDialStateMachine(
                rootNodes: CommandDialNode.rootNodes(customSlot: newSlot)
            )
        }
        .onChange(of: activeStatus) { _, _ in
            isReconnectBannerDismissed = false
        }
        .onChange(of: activeTab?.id) { _, _ in
            isReconnectBannerDismissed = false
            closeDialIfOpen()
        }
        .onChange(of: isVoiceOverlayPresented) { _, isPresented in
            if isPresented {
                closeDialIfOpen()
            }
        }
        .onChange(of: pendingURL) { _, newURL in
            if newURL != nil {
                closeDialIfOpen()
            }
        }
        .onChange(of: drawerPanel) { _, newPanel in
            if newPanel != .collapsed {
                closeDialIfOpen()
            }
        }
        .sheet(item: $pendingURL) { payload in
            URLConfirmationSheet(
                payload: payload,
                onOpenInBrowser: { url in
                    pendingURL = nil
                    onOpenURL(url)
                },
                onCancel: {
                    pendingURL = nil
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Top Workspace Chrome

    private var workspaceTopChrome: some View {
        HStack(spacing: 10) {
            Button {
                closeDialIfOpen()
                onBackToHosts()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Hosts")
                        .font(.system(size: 14, weight: .medium))
                }
                .foregroundStyle(ObsidianTheme.textSecondary)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to Hosts")

            Spacer()

            if let activeTab {
                HStack(spacing: 7) {
                    Circle()
                        .fill(activeTab.status.indicatorColor)
                        .frame(width: 7, height: 7)

                    Text(activeTab.displayTitle)
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ObsidianTheme.textPrimary)
                        .lineLimit(1)
                }
            }

            Spacer()

            HStack(spacing: 12) {
                if tabs.count <= 1 {
                    Button(action: onAddTab) {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ObsidianTheme.mintAccent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New tab")
                }

                Button {
                    closeDialIfOpen()
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ObsidianTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(ObsidianTheme.surface)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(ObsidianTheme.border)
                .frame(height: 1)
        }
    }

    // MARK: - Dismissible Reconnect Banner

    private var reconnectBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: activeStatus == .reconnecting ? "arrow.triangle.2.circlepath" : "wifi.slash")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(activeStatus.indicatorColor)

            Text(activeStatus.statusLabel)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ObsidianTheme.textPrimary)
                .lineLimit(1)

            Spacer()

            Button("Reconnect", action: onReconnect)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(ObsidianTheme.background)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(ObsidianTheme.mintAccent)
                )
                .buttonStyle(.plain)

            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    isReconnectBannerDismissed = true
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(ObsidianTheme.textSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss reconnect banner")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(ObsidianTheme.elevatedSurface)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(ObsidianTheme.coralAccent.opacity(0.45))
                .frame(height: 1)
        }
    }

    // MARK: - Select Mode Banner

    private var selectModeBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "selection.pin.in.out")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(ObsidianTheme.mintAccent)

            Text("Select Mode")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ObsidianTheme.textPrimary)

            Spacer()

            if let onRequestCopyScreen {
                Button("Copy Sheet") {
                    onExitSelectMode?()
                    onRequestCopyScreen()
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ObsidianTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .obsidianCard(cornerRadius: 8, fill: ObsidianTheme.elevatedSurface)
                .buttonStyle(.plain)
            }

            Button("Done") {
                onExitSelectMode?()
            }
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(ObsidianTheme.background)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(ObsidianTheme.mintAccent))
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .obsidianGlassPill(isHighlighted: true)
    }

    // MARK: - CommandDial Routing

    private func closeDialIfOpen() {
        if dialStateMachine.isOpen {
            dialStateMachine.close()
        }
    }

    private func handleDialAction(_ action: CommandDialAction) {
        switch action {
        case .openVoice:
            onVoiceTap()
        case .uploadImage:
            onImageTap()
        case .copyScreen:
            onRequestCopyScreen?()
        case .openSnippets:
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                isExtraKeysVisible = true
                drawerPanel = .snippets
            }
        case .toggleKeyboard, .toggleSelectMode, .sendKey, .tmux, .pasteClipboard:
            break
        }

        if let sequence = action.terminalSequence {
            onSendSequence(sequence)
        }
        onCommandDialAction(action)
    }
}

public extension TerminalWorkspaceView where VoiceOverlay == EmptyView, UploadBanner == EmptyView {
    init(
        tabs: [SessionTabModel],
        activeTabID: UUID?,
        settings: PocketshellSettingsModel = PocketshellSettingsModel(),
        snippets: [QuickSnippetModel] = QuickSnippetModel.defaults,
        keyEncoder: Binding<QuickKeyEncoder>,
        drawerPanel: Binding<ExtraKeysDrawerPanel>,
        isExtraKeysVisible: Binding<Bool>,
        pendingURL: Binding<URLConfirmationPayload?>,
        onBackToHosts: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onSelectTab: @escaping (UUID) -> Void,
        onCloseTab: @escaping (UUID) -> Void,
        onAddTab: @escaping () -> Void,
        onReconnect: @escaping () -> Void,
        onSendSequence: @escaping (String) -> Void,
        onCommandDialAction: @escaping (CommandDialAction) -> Void,
        onVoiceTap: @escaping () -> Void,
        onImageTap: @escaping () -> Void,
        onInsertSnippet: @escaping (QuickSnippetModel, Bool) -> Void,
        onAddSnippet: @escaping (QuickSnippetModel) -> Void,
        onDeleteSnippet: @escaping (UUID) -> Void,
        onOpenURL: @escaping (URL) -> Void,
        @ViewBuilder terminalCanvas: @escaping () -> TerminalCanvas
    ) {
        self.init(
            tabs: tabs,
            activeTabID: activeTabID,
            settings: settings,
            snippets: snippets,
            isVoiceOverlayPresented: false,
            keyEncoder: keyEncoder,
            drawerPanel: drawerPanel,
            isExtraKeysVisible: isExtraKeysVisible,
            pendingURL: pendingURL,
            onBackToHosts: onBackToHosts,
            onOpenSettings: onOpenSettings,
            onSelectTab: onSelectTab,
            onCloseTab: onCloseTab,
            onAddTab: onAddTab,
            onReconnect: onReconnect,
            onSendSequence: onSendSequence,
            onCommandDialAction: onCommandDialAction,
            onVoiceTap: onVoiceTap,
            onImageTap: onImageTap,
            onInsertSnippet: onInsertSnippet,
            onAddSnippet: onAddSnippet,
            onDeleteSnippet: onDeleteSnippet,
            onOpenURL: onOpenURL,
            terminalCanvas: terminalCanvas,
            voiceOverlay: { EmptyView() },
            uploadBanner: { EmptyView() }
        )
    }
}
