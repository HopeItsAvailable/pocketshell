import Foundation
import Observation
import PocketshellCore
import PocketshellUI
import PocketshellVoiceMedia
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Root SwiftUI shell composing `PocketshellCore`, `PocketshellUI`, and `PocketshellVoiceMedia`
/// via `PocketshellWorkspaceStore`.
struct AppShellView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var store: PocketshellWorkspaceStore
    @State private var presentedHostKeyChallengeID: UUID?

    init(store: PocketshellWorkspaceStore) {
        _store = State(initialValue: store)
    }

    var body: some View {
        @Bindable var bindableStore = store

        ZStack {
            ObsidianTheme.background.ignoresSafeArea()

            if store.isShowingWorkspace, !store.sessions.isEmpty {
                workspaceView
            } else {
                hostsHomeView
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if store.hosts.isEmpty {
                store.loadInitialHosts()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                store.handleSceneDidBecomeActive()
            case .background:
                store.handleSceneDidEnterBackground()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .sheet(
            item: $bindableStore.editorSession,
            onDismiss: {
                store.cleanupAbandonedStagedKeyIfNeeded()
            }
        ) { editorSession in
            HostEditorView(
                initialDraft: editorSession.initialDraft,
                isEditing: editorSession.isEditing,
                onGenerateEd25519Key: {
                    store.generateEd25519KeyForEditor()
                },
                onSave: { draft in
                    _ = store.saveHostDraft(draft)
                },
                onCancel: {
                    store.cancelHostEditor()
                }
            )
            .alert(
                "Unable to Save Host",
                isPresented: Binding(
                    get: { store.editorSession?.errorMessage != nil },
                    set: { isPresented in
                        if !isPresented {
                            store.editorSession?.errorMessage = nil
                        }
                    }
                )
            ) {
                Button("OK", role: .cancel) {
                    store.editorSession?.errorMessage = nil
                }
            } message: {
                Text(store.editorSession?.errorMessage ?? "")
            }
        }
        .sheet(isPresented: $bindableStore.isSettingsPresented) {
            SettingsView(
                settings: Binding(
                    get: { store.settings },
                    set: { store.applyUpdatedSettings($0) }
                ),
                hasSavedWhisperAPIKey: store.hasSavedWhisperAPIKey,
                onSaveWhisperAPIKey: { apiKey in
                    store.saveWhisperAPIKey(apiKey)
                },
                onClearWhisperAPIKey: {
                    store.clearWhisperAPIKey()
                },
                onDone: {
                    store.isSettingsPresented = false
                }
            )
        }
        .sheet(item: $bindableStore.copySheetPayload) { payload in
            TerminalCopySheetView(
                payload: payload,
                fontSize: store.settings.fontSize,
                fontPostScriptName: store.settings.terminalFont.postScriptName,
                onDone: {
                    store.copySheetPayload = nil
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $bindableStore.isMediaIntakePresented) {
            if let activeSession = store.activeSession {
                MediaIntakeSheet(coordinator: activeSession.uploadCoordinator)
            }
        }
        .sheet(isPresented: $bindableStore.isNewTabHostPickerPresented) {
            NewTabHostPickerSheet(
                hosts: store.hostCardModels,
                activeHostID: store.activeSession?.host.id,
                onSelectHost: { card in
                    store.isNewTabHostPickerPresented = false
                    _ = store.openSession(for: card)
                },
                onAddHost: {
                    store.isNewTabHostPickerPresented = false
                    store.presentAddHost()
                },
                onCancel: {
                    store.isNewTabHostPickerPresented = false
                }
            )
        }
        .alert(
            store.hostKeyPrompter.pendingChallenge?.isMismatch == true
                ? "Host Key Changed"
                : "Verify Host Key",
            isPresented: Binding(
                get: { store.hostKeyPrompter.pendingChallenge != nil },
                set: { isPresented in
                    if !isPresented, let dismissedID = presentedHostKeyChallengeID {
                        presentedHostKeyChallengeID = nil
                        Task { @MainActor in
                            if store.hostKeyPrompter.pendingChallenge?.id == dismissedID {
                                store.hostKeyPrompter.resolve(.reject, for: dismissedID)
                            }
                        }
                    }
                }
            ),
            presenting: store.hostKeyPrompter.pendingChallenge
        ) { challenge in
            if challenge.isMismatch {
                Button("Replace & Trust Key", role: .destructive) {
                    store.hostKeyPrompter.resolve(.trustAndSave, for: challenge.id)
                }
                Button("Reject Connection", role: .cancel) {
                    store.hostKeyPrompter.resolve(.reject, for: challenge.id)
                }
            } else {
                Button("Trust & Connect") {
                    store.hostKeyPrompter.resolve(.trustAndSave, for: challenge.id)
                }
                Button("Cancel", role: .cancel) {
                    store.hostKeyPrompter.resolve(.reject, for: challenge.id)
                }
            }
        } message: { challenge in
            Text(HostKeyPromptCoordinator.challengeMessage(for: challenge))
        }
        .onChange(of: store.hostKeyPrompter.pendingChallenge?.id, initial: true) { _, newID in
            if let newID {
                presentedHostKeyChallengeID = newID
            }
        }
        .alert(
            "Pocketshell Error",
            isPresented: Binding(
                get: { store.globalAlertError != nil },
                set: { isPresented in
                    if !isPresented {
                        store.globalAlertError = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {
                store.globalAlertError = nil
            }
        } message: {
            Text(store.globalAlertError ?? "")
        }
    }

    // MARK: - Connections Home

    private var hostsHomeView: some View {
        HostsListView(
            hosts: store.hostCardModels,
            onConnect: { card in
                _ = store.openSession(for: card)
            },
            onAddHost: {
                store.presentAddHost()
            },
            onEditHost: { card in
                store.presentEditHost(card)
            },
            onDuplicateHost: { card in
                store.duplicateHost(card)
            },
            onDeleteHost: { card in
                store.deleteHost(card)
            },
            onOpenSettings: {
                store.isSettingsPresented = true
            }
        )
        .safeAreaInset(edge: .bottom) {
            if !store.sessions.isEmpty {
                activeSessionsReturnBar
            }
        }
    }

    private var activeSessionsReturnBar: some View {
        let count = store.sessions.count
        let label = count == 1
            ? "Return to \(store.activeSession?.host.name ?? "Terminal")"
            : "Return to Terminal (\(count) active)"

        return Button {
            store.returnToActiveWorkspace()
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(store.activeSession?.connectionStatus.indicatorColor ?? ObsidianTheme.mintAccent)
                    .frame(width: 8, height: 8)

                Text(label)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.textPrimary)
                    .lineLimit(1)

                Spacer()

                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(ObsidianTheme.mintAccent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .obsidianGlassPill(isHighlighted: true)
            .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 6)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    // MARK: - Hybrid Terminal Workspace

    private var workspaceView: some View {
        @Bindable var bindableStore = store
        let shouldShowVoiceButton = store.isFloatingVoiceButtonVisible

        return TerminalWorkspaceView(
            tabs: store.sessionTabs,
            activeTabID: store.activeSession?.id,
            settings: store.settings,
            snippets: store.snippets,
            isVoiceOverlayPresented: store.isVoiceOverlayPresented,
            isSelectModeActive: store.isSelectModeActive,
            keyEncoder: $bindableStore.keyEncoder,
            drawerPanel: $bindableStore.drawerPanel,
            isExtraKeysVisible: $bindableStore.isExtraKeysVisible,
            pendingURL: $bindableStore.pendingURL,
            onBackToHosts: {
                store.returnToHosts()
            },
            onOpenSettings: {
                store.isSettingsPresented = true
            },
            onSelectTab: { tabID in
                store.selectTab(tabID)
            },
            onCloseTab: { tabID in
                store.closeTab(tabID)
            },
            onAddTab: {
                store.isNewTabHostPickerPresented = true
            },
            onReconnect: {
                store.reconnectActiveSession()
            },
            onSendSequence: { sequence in
                store.sendSequenceToActiveSession(sequence)
            },
            onCommandDialAction: { action in
                store.handleCommandDialAction(action)
            },
            onVoiceTap: {
                store.toggleVoiceDictation()
            },
            onImageTap: {
                store.presentMediaIntake()
            },
            onRequestCopyScreen: {
                store.presentCopyScreenSheet()
            },
            onExitSelectMode: {
                store.exitSelectMode()
            },
            onInsertSnippet: { snippet, runImmediately in
                store.insertSnippet(snippet, runImmediately: runImmediately)
            },
            onAddSnippet: { snippet in
                store.addSnippet(snippet)
            },
            onDeleteSnippet: { snippetID in
                store.deleteSnippet(snippetID)
            },
            onOpenURL: { url in
                openURL(url)
            },
            terminalCanvas: {
                terminalTabsCanvas
            },
            voiceOverlay: {
                VoiceCapsuleView(stateMachine: store.voiceStateMachine)
            },
            uploadBanner: {
                if let activeSession = store.activeSession {
                    UploadProgressBanner(coordinator: activeSession.uploadCoordinator)
                }
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            store.handleSystemKeyboardVisibilityChange(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            store.handleSystemKeyboardVisibilityChange(false)
        }
        .overlay(alignment: .bottomLeading) {
            VoicePushToTalkButton(
                stateMachine: store.voiceStateMachine,
                onBeforeStart: {
                    store.prepareForVoiceDictation()
                }
            )
            .padding(.leading, 20)
            .padding(.bottom, 20)
            .opacity(shouldShowVoiceButton ? 1 : 0)
            .allowsHitTesting(shouldShowVoiceButton)
        }
    }

    private var terminalTabsCanvas: some View {
        ZStack {
            ForEach(store.sessions) { session in
                let isActive = session.id == store.activeSession?.id
                let scrollState = session.terminalBridge.scrollState
                SwiftTermHostView(
                    bridge: session.terminalBridge,
                    theme: store.terminalPalette(for: session.host),
                    userDefaults: store.userDefaults,
                    onSendData: { data in
                        store.sendTerminalInput(data, for: session.id)
                    },
                    onResize: { size in
                        session.controller.enqueueResize(to: size)
                    },
                    onURLTap: { match in
                        store.handleURLTap(match, for: session.id)
                    },
                    onTitleChange: { title in
                        store.handleTitleChange(title, for: session.id)
                    },
                    onFontSizeChange: { newSize in
                        store.handlePinchFontSizeChange(newSize)
                    }
                )
                .overlay(alignment: .trailing) {
                    TerminalScrollbarOverlay(
                        position: scrollState.position,
                        thumbProportion: scrollState.thumbProportion,
                        canScrollLocal: scrollState.canScroll,
                        isRemoteScrollMode: scrollState.mode.isRemoteScroll,
                        hapticsEnabled: store.settings.hapticsEnabled,
                        onScrubPosition: { newPosition in
                            session.terminalBridge.scroll(toPosition: newPosition)
                        },
                        onRemoteScroll: { direction, steps in
                            let coreDirection: TerminalScrollDirection = direction == .up ? .up : .down
                            session.terminalBridge.sendRemoteScroll(direction: coreDirection, steps: steps)
                        }
                    )
                }
                .opacity(isActive ? 1 : 0)
                .allowsHitTesting(isActive)
                .accessibilityHidden(!isActive)
            }
        }
    }
}
