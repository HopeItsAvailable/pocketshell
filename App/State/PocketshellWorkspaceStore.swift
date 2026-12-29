import Foundation
import Observation
import PocketshellCore
import PocketshellUI
import PocketshellVoiceMedia
#if canImport(UIKit)
import UIKit
#endif

/// Sheet state for creating or editing a host profile in `HostEditorView`.
struct HostEditorSession: Identifiable, Equatable {
    let id: UUID
    let isEditing: Bool
    let existingHost: HostProfile?
    let initialDraft: HostDraft
    var stagedGeneratedKeyID: String?
    var errorMessage: String?

    init(
        id: UUID = UUID(),
        isEditing: Bool,
        existingHost: HostProfile?,
        initialDraft: HostDraft,
        stagedGeneratedKeyID: String? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.isEditing = isEditing
        self.existingHost = existingHost
        self.initialDraft = initialDraft
        self.stagedGeneratedKeyID = stagedGeneratedKeyID
        self.errorMessage = errorMessage
    }
}

/// Application composition root coordinating `PocketshellCore` (Keychain, Citadel SSH/SFTP,
/// SwiftTerm), `PocketshellUI` (Hosts, Editor, Settings, Workspace, CommandDial, ExtraKeys,
/// ArrowTrackpad, CopySheet, URLConfirmation), and `PocketshellVoiceMedia` (Apple Speech &
/// OpenAI-compatible Whisper API voice dictation, plus EXIF-preserving SFTP image upload).
@MainActor
@Observable
final class PocketshellWorkspaceStore {
    typealias TransportFactory = @MainActor (
        UUID,
        HostProfile,
        @escaping HostKeyChallengeHandler
    ) -> any TerminalTransportProtocol

    // MARK: - Observable UI State

    private(set) var hosts: [HostProfile] = []
    private(set) var sessions: [TerminalTabSession] = []
    var activeSessionID: UUID?
    var isShowingWorkspace: Bool = false

    var settings: PocketshellSettingsModel
    var snippets: [QuickSnippetModel]

    var keyEncoder = QuickKeyEncoder()
    var drawerPanel: ExtraKeysDrawerPanel = .collapsed
    var isExtraKeysVisible: Bool = true
    var isKeyboardVisible: Bool = false
    var isSelectModeActive: Bool = false
    var pendingURL: URLConfirmationPayload?
    var copySheetPayload: TerminalCopySnapshotPayload?

    var isSettingsPresented: Bool = false
    var isMediaIntakePresented: Bool = false
    var isNewTabHostPickerPresented: Bool = false
    var editorSession: HostEditorSession?
    var globalAlertError: String?
    private(set) var hasSavedWhisperAPIKey: Bool = false

    let hostKeyPrompter = HostKeyPromptCoordinator()
    let voiceStateMachine: VoiceSessionStateMachine

    // MARK: - Dependencies

    let hostStore: any HostStoreProtocol
    let knownHostsStore: any KnownHostsStoreProtocol
    let preferencesStore: AppPreferencesStore
    let voiceAPIKeyStore: VoiceAPIKeyStore

    @ObservationIgnored
    private let transportFactory: TransportFactory
    @ObservationIgnored
    private let voiceHaptics: ConfigurableVoiceHaptics
    @ObservationIgnored
    private let appleVoiceEngine: AppleSpeechVoiceEngine?
    @ObservationIgnored
    private let whisperVoiceEngine: WhisperAPIVoiceEngine?
    @ObservationIgnored
    private let routingVoiceBackend: RoutingSpeechBackend?
    @ObservationIgnored
    private let clipboardTextProvider: @MainActor () -> String?
    @ObservationIgnored
    private var pendingStagedKeyID: String?

    init(
        hostStore: any HostStoreProtocol = KeychainHostStore(),
        knownHostsStore: any KnownHostsStoreProtocol = KeychainKnownHostsStore(),
        preferencesStore: AppPreferencesStore = AppPreferencesStore(),
        voiceAPIKeyStore: VoiceAPIKeyStore = VoiceAPIKeyStore(),
        transportFactory: TransportFactory? = nil,
        voiceBackend: (any SpeechRecognitionBackendProtocol)? = nil,
        voiceHapticsBase: any VoiceHapticsProtocol = SystemVoiceHaptics(),
        clipboardTextProvider: (@MainActor () -> String?)? = nil
    ) {
        self.hostStore = hostStore
        self.knownHostsStore = knownHostsStore
        self.preferencesStore = preferencesStore
        self.voiceAPIKeyStore = voiceAPIKeyStore

        let loadedSettings = preferencesStore.loadSettings()
        self.settings = loadedSettings
        self.snippets = preferencesStore.loadSnippets()

        let savedAPIKey = voiceAPIKeyStore.loadWhisperAPIKey()
        self.hasSavedWhisperAPIKey = savedAPIKey != nil

        let configurableHaptics = ConfigurableVoiceHaptics(
            base: voiceHapticsBase,
            isEnabled: loadedSettings.hapticsEnabled
        )
        self.voiceHaptics = configurableHaptics

        let effectiveBackend: any SpeechRecognitionBackendProtocol
        if let injectedBackend = voiceBackend {
            self.appleVoiceEngine = nil
            self.whisperVoiceEngine = nil
            self.routingVoiceBackend = nil
            effectiveBackend = injectedBackend
        } else {
            let apple = AppleSpeechVoiceEngine(
                locale: .current,
                customVocabulary: loadedSettings.voiceCustomVocabulary
            )
            let whisper = WhisperAPIVoiceEngine(
                configuration: Self.makeWhisperConfiguration(
                    settings: loadedSettings,
                    apiKey: savedAPIKey
                )
            )
            let router = RoutingSpeechBackend(
                appleBackend: apple,
                whisperBackend: whisper,
                initialRoute: loadedSettings.voiceEngine == .whisperAPI ? .whisperAPI : .appleOnDevice
            )
            self.appleVoiceEngine = apple
            self.whisperVoiceEngine = whisper
            self.routingVoiceBackend = router
            effectiveBackend = router
        }

        self.voiceStateMachine = VoiceSessionStateMachine(
            backend: effectiveBackend,
            haptics: configurableHaptics,
            autoEnterEnabled: loadedSettings.voiceAutoEnter,
            autoSendAfterPauseEnabled: loadedSettings.voiceAutoSendAfterPause,
            autoSendPauseDelaySeconds: loadedSettings.voiceAutoSendDelaySeconds
        )

        self.transportFactory = transportFactory ?? { _, _, challengeHandler in
            CitadelSSHClient(
                hostStore: hostStore,
                knownHostsStore: knownHostsStore,
                onHostKeyChallenge: challengeHandler
            )
        }

        self.clipboardTextProvider = clipboardTextProvider ?? {
            #if canImport(UIKit)
            UIPasteboard.general.string
            #else
            nil
            #endif
        }

        self.voiceStateMachine.onCommit = { [weak self] event in
            self?.sendSequenceToActiveSession(event.terminalPayload)
        }
    }

    // MARK: - Derived Projections

    var userDefaults: UserDefaults {
        preferencesStore.userDefaults
    }

    var hostCardModels: [HostCardModel] {
        hosts.map { HostProfileAdapter.toCardModel($0, hostStore: hostStore) }
    }

    var activeSession: TerminalTabSession? {
        if let activeSessionID, let match = sessions.first(where: { $0.id == activeSessionID }) {
            return match
        }
        return sessions.first
    }

    var sessionTabs: [SessionTabModel] {
        sessions.map(\.tabModel)
    }

    var isVoiceOverlayPresented: Bool {
        voiceStateMachine.state.isActive || voiceStateMachine.state.error != nil
    }

    /// Shows the floating bottom-left voice button only when the Extra Keys bar is hidden
    /// (since Extra Keys already includes a mic button) and no voice/drawer overlay is open.
    var isFloatingVoiceButtonVisible: Bool {
        !isVoiceOverlayPresented && !isExtraKeysVisible && drawerPanel == .collapsed
    }

    func terminalPalette(for host: HostProfile) -> TerminalThemePalette {
        ThemeAdapter.terminalPalette(for: host.themeID)
    }

    // MARK: - Host CRUD

    func loadInitialHosts() {
        do {
            hosts = try hostStore.seedDefaultPresetsIfEmpty()
        } catch {
            globalAlertError = error.localizedDescription
        }
    }

    func presentAddHost() {
        cleanupAbandonedStagedKeyIfNeeded()
        editorSession = HostEditorSession(
            isEditing: false,
            existingHost: nil,
            initialDraft: HostDraft(themeID: settings.defaultThemeID)
        )
    }

    func presentEditHost(_ card: HostCardModel) {
        cleanupAbandonedStagedKeyIfNeeded()
        let existing = hosts.first(where: { $0.id == card.id })
        editorSession = HostEditorSession(
            isEditing: true,
            existingHost: existing,
            initialDraft: card.toDraft()
        )
    }

    /// Generates an Ed25519 keypair into a staging Keychain keyID so cancelling the editor
    /// never overwrites an existing saved host's active key.
    func generateEd25519KeyForEditor() -> String {
        cleanupAbandonedStagedKeyIfNeeded()

        let stagedKeyID = "ed25519-\(UUID().uuidString.lowercased())"
        do {
            let pair = try hostStore.generateEd25519KeyPair(
                keyID: stagedKeyID,
                comment: "pocketshell"
            )
            pendingStagedKeyID = stagedKeyID
            editorSession?.stagedGeneratedKeyID = stagedKeyID
            editorSession?.errorMessage = nil
            return pair.openSSHPublicKey
        } catch {
            editorSession?.errorMessage = error.localizedDescription
            return ""
        }
    }

    func cancelHostEditor() {
        cleanupAbandonedStagedKeyIfNeeded()
        editorSession = nil
    }

    func cleanupAbandonedStagedKeyIfNeeded() {
        guard let abandonedKeyID = pendingStagedKeyID else { return }
        pendingStagedKeyID = nil
        try? hostStore.deleteKey(keyID: abandonedKeyID)
    }

    @discardableResult
    func saveHostDraft(_ draft: HostDraft) -> Bool {
        let currentSession = editorSession
        let existing = currentSession?.existingHost
            ?? draft.id.flatMap { id in hosts.first(where: { $0.id == id }) }
        let stagedKeyID = currentSession?.stagedGeneratedKeyID ?? pendingStagedKeyID

        do {
            let (profile, supersededAuth) = try HostProfileAdapter.makeProfile(
                from: draft,
                existing: existing,
                stagedGeneratedKeyID: stagedKeyID,
                hostStore: hostStore
            )
            try hostStore.saveHost(profile)

            // If a staged key was generated but not used (e.g. user switched authKind to password),
            // delete it now; otherwise keep it since `profile` now owns it.
            if let stagedKeyID {
                let stagedWasUsed: Bool
                if case .generatedEd25519(let usedID) = profile.authMethod {
                    stagedWasUsed = (usedID == stagedKeyID)
                } else {
                    stagedWasUsed = false
                }
                if !stagedWasUsed {
                    try? hostStore.deleteKey(keyID: stagedKeyID)
                }
            }
            pendingStagedKeyID = nil

            hosts = try hostStore.loadHosts()

            if let supersededAuth {
                HostProfileAdapter.deleteCredentialIfUnreferenced(
                    supersededAuth,
                    remainingHosts: hosts,
                    hostStore: hostStore
                )
            }

            // Propagate host edits (theme, upload directory, path rewrite, display name) to live tabs.
            for session in sessions where session.host.id == profile.id {
                session.host = profile
                session.updateUploadConfiguration(settings: settings)
            }

            editorSession = nil
            return true
        } catch {
            editorSession?.errorMessage = error.localizedDescription
            if editorSession == nil {
                globalAlertError = error.localizedDescription
            }
            return false
        }
    }

    func duplicateHost(_ card: HostCardModel) {
        guard let source = hosts.first(where: { $0.id == card.id }) else { return }
        var copy = source
        copy.id = UUID()
        copy.name = "\(source.name) Copy"

        do {
            try hostStore.saveHost(copy)
            hosts = try hostStore.loadHosts()
        } catch {
            globalAlertError = error.localizedDescription
        }
    }

    func deleteHost(_ card: HostCardModel) {
        let deletedProfile = hosts.first(where: { $0.id == card.id })
        do {
            try hostStore.deleteHost(id: card.id)
            hosts = try hostStore.loadHosts()
            if let deletedProfile {
                HostProfileAdapter.deleteCredentialIfUnreferenced(
                    deletedProfile.authMethod,
                    remainingHosts: hosts,
                    hostStore: hostStore
                )
            }
        } catch {
            globalAlertError = error.localizedDescription
        }
    }

    // MARK: - Multi-Session Lifecycle

    @discardableResult
    func openSession(for card: HostCardModel) -> TerminalTabSession? {
        guard let profile = hosts.first(where: { $0.id == card.id }) else {
            return nil
        }
        return openSession(for: profile)
    }

    @discardableResult
    func openSession(for profile: HostProfile) -> TerminalTabSession? {
        do {
            if case .generatedEd25519(let keyID) = profile.authMethod,
               try hostStore.loadPrivateKeyMaterial(keyID: keyID) == nil {
                _ = try hostStore.generateEd25519KeyPair(keyID: keyID, comment: "pocketshell")
            }
        } catch {
            globalAlertError = error.localizedDescription
            return nil
        }

        let sessionID = UUID()
        let prompter = self.hostKeyPrompter
        let challengeHandler: HostKeyChallengeHandler = { [weak prompter] challenge in
            guard let prompter else { return .reject }
            return await prompter.prompt(for: challenge, sessionID: sessionID)
        }

        let transport = transportFactory(sessionID, profile, challengeHandler)
        let controller = TerminalSessionController(transport: transport)
        let bridge = TerminalViewBridge()
        bridge.onKeyboardVisibilityChange = { [weak self] visible in
            guard let self, self.activeSessionID == sessionID else { return }
            self.isKeyboardVisible = visible
        }
        let uploadConfiguration = HostProfileAdapter.makeUploadConfiguration(
            for: profile,
            settings: settings
        )

        let uploadTransport = ClosureMediaUploadTransport { [weak self, weak controller] data, remoteDirectory, filename, onProgress in
            guard let controller else {
                throw CitadelSSHError.notConnected
            }
            let isConnected = await MainActor.run { controller.state.isConnected }
            guard isConnected else {
                throw CitadelSSHError.notConnected
            }
            let validatedFilename = try RemotePathBuilder.validateFilename(filename)
            let result = try await transport.uploadFile(
                data: data,
                remoteDirectory: remoteDirectory,
                filename: validatedFilename,
                pathRewriteRule: nil,
                onProgress: { progress in
                    onProgress(progress.fractionCompleted)
                }
            )
            let activeRewrite = await MainActor.run {
                self?.sessions.first(where: { $0.id == sessionID })?.uploadCoordinator.configuration.pathRewrite
            }
            return TerminalTabSession.resolveUploadPathForFormatting(
                remoteSFTPPath: result.remoteSFTPPath,
                requestedDirectory: remoteDirectory,
                filename: validatedFilename,
                pathRewrite: activeRewrite
            )
        }

        let uploadCoordinator = MediaUploadCoordinator(
            transport: uploadTransport,
            configuration: uploadConfiguration
        )

        let session = TerminalTabSession(
            id: sessionID,
            host: profile,
            transport: transport,
            controller: controller,
            terminalBridge: bridge,
            uploadCoordinator: uploadCoordinator
        )

        controller.setOutputHandler { [weak self] data in
            self?.handleOutput(data, for: sessionID)
        }

        uploadCoordinator.onInjectTerminalPath = { [weak self] formattedPath in
            self?.sendSequence(formattedPath, to: sessionID)
        }

        for existingSession in sessions {
            existingSession.terminalBridge.dismissKeyboard()
        }
        isKeyboardVisible = false
        exitSelectMode()

        sessions.append(session)
        activeSessionID = sessionID
        isShowingWorkspace = true
        isNewTabHostPickerPresented = false

        startConnectTask(for: session)
        return session
    }

    func selectTab(_ sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        let previousSession = activeSession
        exitSelectMode()
        if previousSession?.id != sessionID {
            let shouldTransferFocus = isKeyboardVisible || (previousSession?.terminalBridge.isKeyboardFocused ?? false)
            for existingSession in sessions where existingSession.id != sessionID {
                existingSession.terminalBridge.dismissKeyboard()
            }
            activeSessionID = sessionID
            if shouldTransferFocus {
                session.terminalBridge.focusKeyboard()
                isKeyboardVisible = true
            } else {
                isKeyboardVisible = false
            }
        } else {
            activeSessionID = sessionID
        }
        session.hasUnreadOutput = false
        isShowingWorkspace = true
    }

    func closeTab(_ sessionID: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let wasActive = (activeSessionID == sessionID)
        if wasActive {
            exitSelectMode()
        }
        let session = sessions.remove(at: index)

        session.cancelLifecycle()
        hostKeyPrompter.cancelChallenges(for: sessionID)
        session.uploadCoordinator.dismiss()
        session.terminalBridge.dismissKeyboard()
        session.terminalBridge.reset()

        if wasActive {
            if sessions.isEmpty {
                activeSessionID = nil
            } else {
                let nextIndex = min(index, sessions.count - 1)
                activeSessionID = sessions[nextIndex].id
                sessions[nextIndex].hasUnreadOutput = false
            }
        }

        if sessions.isEmpty {
            teardownWorkspaceOverlays()
            isShowingWorkspace = false
        }

        let controller = session.controller
        Task { @MainActor in
            await controller.disconnect()
        }
    }

    func reconnectActiveSession() {
        guard let activeSession else { return }
        reconnectSession(activeSession.id)
    }

    func reconnectSession(_ sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        startConnectTask(for: session)
    }

    func returnToHosts() {
        if voiceStateMachine.state.isActive {
            voiceStateMachine.cancel()
        }
        voiceStateMachine.dismissError()
        isMediaIntakePresented = false
        isNewTabHostPickerPresented = false
        copySheetPayload = nil
        exitSelectMode()
        for session in sessions {
            session.terminalBridge.dismissKeyboard()
        }
        isKeyboardVisible = false
        isShowingWorkspace = false
    }

    func returnToActiveWorkspace() {
        guard !sessions.isEmpty else { return }
        if activeSessionID == nil {
            activeSessionID = sessions.first?.id
        }
        isShowingWorkspace = true
    }

    func handleSceneDidBecomeActive() {
        guard settings.autoReconnect else { return }

        for session in sessions {
            guard session.controller.state != .connecting,
                  session.controller.state != .reconnecting,
                  session.lifecycleTask == nil else {
                continue
            }

            session.lifecycleAttemptID &+= 1
            let attemptID = session.lifecycleAttemptID
            var effectiveProfile = session.host
            effectiveProfile.autoReconnect = true

            session.lifecycleTask = Task { @MainActor [weak self, weak session] in
                guard let self, let session else { return }
                defer {
                    if session.lifecycleAttemptID == attemptID {
                        self.hostKeyPrompter.cancelChallenges(for: session.id)
                        session.lifecycleTask = nil
                    }
                }
                if session.controller.activeProfile == effectiveProfile {
                    let didReconnect = await session.controller.handleSceneDidBecomeActive()
                    if didReconnect && session.lifecycleAttemptID == attemptID {
                        session.lastErrorMessage = nil
                    }
                } else {
                    let alive = await session.transport.isConnectionAlive()
                    guard session.lifecycleAttemptID == attemptID,
                          session.controller.state != .connecting,
                          session.controller.state != .reconnecting else {
                        return
                    }
                    if alive && session.controller.state.isConnected {
                        return
                    }
                    var latestProfile = session.host
                    latestProfile.autoReconnect = true
                    do {
                        try await session.controller.connect(
                            to: latestProfile,
                            initialSize: session.controller.lastTerminalSize
                        )
                        if session.lifecycleAttemptID == attemptID {
                            session.lastErrorMessage = nil
                        }
                    } catch is CancellationError {
                    } catch {
                        if session.lifecycleAttemptID == attemptID {
                            session.lastErrorMessage = error.localizedDescription
                        }
                    }
                }
            }
        }
    }

    func handleSceneDidEnterBackground() {
        if voiceStateMachine.state.isActive {
            voiceStateMachine.cancel()
        }
    }

    func handleOutput(_ data: Data, for sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        session.terminalBridge.feed(data)
        if !isShowingWorkspace || activeSessionID != sessionID {
            session.hasUnreadOutput = true
        }
    }

    func handleTitleChange(_ title: String, for sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        session.terminalTitle = trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Terminal Input, CommandDial, ExtraKeys, Snippets & URL

    func sendTerminalInput(_ data: Data, for sessionID: UUID) {
        guard !data.isEmpty,
              isShowingWorkspace,
              let session = activeSession,
              session.id == sessionID else {
            return
        }

        if keyEncoder.hasArmedModifier,
           let text = String(data: data, encoding: .utf8),
           !text.isEmpty {
            let encoded = keyEncoder.encodeText(text)
            session.controller.enqueueSend(Data(encoded.utf8))
        } else {
            session.controller.enqueueSend(data)
        }
    }

    func sendSequenceToActiveSession(_ sequence: String) {
        guard let activeSession else { return }
        sendSequence(sequence, to: activeSession.id)
    }

    func sendSequence(_ sequence: String, to sessionID: UUID) {
        guard !sequence.isEmpty,
              let session = sessions.first(where: { $0.id == sessionID }) else {
            return
        }
        session.controller.enqueueSend(Data(sequence.utf8))
    }

    /// Handles workspace-level `CommandDialAction` side effects not already performed by
    /// `TerminalWorkspaceView` (which already invokes `onSendSequence` for `.sendKey`/`.tmux`,
    /// `onVoiceTap` for `.openVoice`, `onImageTap` for `.uploadImage`, `onRequestCopyScreen`
    /// for `.copyScreen`, and updates `drawerPanel` for `.openSnippets`).
    func handleCommandDialAction(_ action: CommandDialAction) {
        switch action {
        case .pasteClipboard:
            if let text = clipboardTextProvider(), !text.isEmpty {
                sendSequenceToActiveSession(text)
            }
        case .toggleKeyboard:
            toggleKeyboardSynchronized()
        case .toggleSelectMode:
            toggleSelectMode()
        case .copyScreen, .openVoice, .uploadImage, .openSnippets, .sendKey, .tmux:
            break
        }
    }

    /// Toggles the iOS software keyboard using the true synchronized visibility state so that
    /// after Voice dictation (or any sheet/system dismissal) hides the keyboard, a single tap
    /// immediately reopens it instead of requiring two taps.
    func toggleKeyboardSynchronized() {
        let currentlyVisible = isKeyboardVisible || (activeSession?.terminalBridge.isKeyboardFocused ?? false)
        if currentlyVisible {
            isExtraKeysVisible = false
            drawerPanel = .collapsed
            isKeyboardVisible = false
            activeSession?.terminalBridge.dismissKeyboard()
        } else {
            exitSelectMode()
            isExtraKeysVisible = true
            isKeyboardVisible = true
            activeSession?.terminalBridge.focusKeyboard()
        }
    }

    /// Synchronizes keyboard visibility from UIKit keyboard show/hide notifications.
    func handleSystemKeyboardVisibilityChange(_ visible: Bool) {
        isKeyboardVisible = visible
        activeSession?.terminalBridge.syncKeyboardVisibility(visible)
    }

    func presentCopyScreenSheet() {
        guard let activeSession else { return }
        exitSelectMode()
        activeSession.terminalBridge.dismissKeyboard()
        isKeyboardVisible = false
        let snapshot = activeSession.terminalBridge.captureTextSnapshot()
        copySheetPayload = TerminalCopySnapshotPayload(
            title: activeSession.host.name,
            visibleText: snapshot.visibleText,
            scrollbackText: snapshot.scrollbackText
        )
    }

    func toggleSelectMode() {
        let next = !isSelectModeActive
        isSelectModeActive = next
        if next {
            activeSession?.terminalBridge.dismissKeyboard()
            isKeyboardVisible = false
        }
        activeSession?.terminalBridge.setSelectionMode(next)
    }

    func exitSelectMode() {
        guard isSelectModeActive else { return }
        isSelectModeActive = false
        for session in sessions {
            session.terminalBridge.setSelectionMode(false)
        }
    }

    func insertSnippet(_ snippet: QuickSnippetModel, runImmediately: Bool) {
        let payload = runImmediately ? (snippet.command + "\r") : snippet.command
        sendSequenceToActiveSession(payload)
        if runImmediately {
            drawerPanel = .collapsed
        }
    }

    func addSnippet(_ snippet: QuickSnippetModel) {
        snippets.append(snippet)
        preferencesStore.saveSnippets(snippets)
    }

    func deleteSnippet(_ id: UUID) {
        snippets.removeAll { $0.id == id }
        preferencesStore.saveSnippets(snippets)
    }

    func handleURLTap(_ match: DetectedURLMatch, for sessionID: UUID) {
        guard isShowingWorkspace, activeSession?.id == sessionID else {
            return
        }
        if let payload = URLConfirmationAdapter.makePayload(from: match) {
            pendingURL = payload
        }
    }

    // MARK: - Voice & Media

    func prepareForVoiceDictation() {
        exitSelectMode()
        activeSession?.terminalBridge.dismissKeyboard()
        isKeyboardVisible = false
        drawerPanel = .collapsed
    }

    func startVoiceDictation() {
        prepareForVoiceDictation()
        Task { @MainActor in
            await voiceStateMachine.startListening(pushToTalk: false)
        }
    }

    func toggleVoiceDictation() {
        if voiceStateMachine.state.isActive {
            voiceStateMachine.cancel()
        } else {
            startVoiceDictation()
        }
    }

    func presentMediaIntake() {
        guard let activeSession else { return }
        activeSession.updateUploadConfiguration(settings: settings)
        activeSession.terminalBridge.dismissKeyboard()
        isKeyboardVisible = false
        isMediaIntakePresented = true
    }

    func saveWhisperAPIKey(_ apiKey: String) {
        do {
            try voiceAPIKeyStore.saveWhisperAPIKey(apiKey)
            let saved = voiceAPIKeyStore.loadWhisperAPIKey()
            hasSavedWhisperAPIKey = saved != nil
            whisperVoiceEngine?.updateConfiguration(
                Self.makeWhisperConfiguration(settings: settings, apiKey: saved)
            )
        } catch {
            globalAlertError = error.localizedDescription
        }
    }

    func clearWhisperAPIKey() {
        do {
            try voiceAPIKeyStore.deleteWhisperAPIKey()
            hasSavedWhisperAPIKey = false
            whisperVoiceEngine?.updateConfiguration(
                Self.makeWhisperConfiguration(settings: settings, apiKey: nil)
            )
        } catch {
            globalAlertError = error.localizedDescription
        }
    }

    // MARK: - Settings & Font Size Sync

    func applyUpdatedSettings(_ newSettings: PocketshellSettingsModel) {
        let sanitized = PocketshellSettingsModel(
            fontSize: newSettings.fontSize,
            terminalFont: newSettings.terminalFont,
            dialCustomSlot: newSettings.dialCustomSlot,
            holdArrowEnabled: newSettings.holdArrowEnabled,
            holdArrowZone: newSettings.holdArrowZone,
            trackpadHoldMilliseconds: newSettings.trackpadHoldMilliseconds,
            trackpadStepPoints: newSettings.trackpadStepPoints,
            voiceAutoEnter: newSettings.voiceAutoEnter,
            voiceAutoSendAfterPause: newSettings.voiceAutoSendAfterPause,
            voiceAutoSendDelaySeconds: newSettings.voiceAutoSendDelaySeconds,
            voiceEngine: newSettings.voiceEngine,
            voiceCustomVocabulary: newSettings.voiceCustomVocabulary,
            whisperEndpointURL: newSettings.whisperEndpointURL,
            whisperModel: newSettings.whisperModel,
            jpegQuality: newSettings.jpegQuality,
            maxImageDimensionPx: newSettings.maxImageDimensionPx,
            autoReconnect: newSettings.autoReconnect,
            hapticsEnabled: newSettings.hapticsEnabled,
            defaultThemeID: newSettings.defaultThemeID
        )
        settings = sanitized
        preferencesStore.saveSettings(sanitized)

        voiceStateMachine.autoEnterEnabled = sanitized.voiceAutoEnter
        voiceStateMachine.autoSendAfterPauseEnabled = sanitized.voiceAutoSendAfterPause
        voiceStateMachine.autoSendPauseDelaySeconds = sanitized.voiceAutoSendDelaySeconds
        voiceHaptics.isEnabled = sanitized.hapticsEnabled

        appleVoiceEngine?.updateCustomVocabulary(sanitized.voiceCustomVocabulary)
        whisperVoiceEngine?.updateConfiguration(
            Self.makeWhisperConfiguration(
                settings: sanitized,
                apiKey: voiceAPIKeyStore.loadWhisperAPIKey()
            )
        )
        routingVoiceBackend?.setRoute(
            sanitized.voiceEngine == .whisperAPI ? .whisperAPI : .appleOnDevice
        )

        let coreFontFamily = TerminalFontAdapter.coreFamily(for: sanitized.terminalFont)
        for session in sessions {
            session.terminalBridge.applyFont(family: coreFontFamily, size: sanitized.fontSize)
            session.updateUploadConfiguration(settings: sanitized)
        }
    }

    func handlePinchFontSizeChange(_ newSize: Double) {
        let clamped = min(max(newSize, 10.0), 24.0)
        let settingsChanged = abs(settings.fontSize - clamped) >= 0.25
        let outOfBounds = abs(newSize - clamped) >= 0.01
        guard settingsChanged || outOfBounds else { return }

        if settingsChanged {
            settings.fontSize = clamped
        }
        preferencesStore.saveSettings(settings)
        let coreFontFamily = TerminalFontAdapter.coreFamily(for: settings.terminalFont)
        for session in sessions {
            session.terminalBridge.applyFont(family: coreFontFamily, size: clamped)
        }
    }

    private static func makeWhisperConfiguration(
        settings: PocketshellSettingsModel,
        apiKey: String?
    ) -> WhisperAPIVoiceConfiguration {
        WhisperAPIVoiceConfiguration(
            endpointURLString: settings.whisperEndpointURL,
            model: settings.whisperModel,
            apiKey: apiKey,
            prompt: DeveloperVoiceVocabulary.whisperPrompt(customRaw: settings.voiceCustomVocabulary)
        )
    }

    // MARK: - Private Helpers

    private func startConnectTask(for session: TerminalTabSession) {
        session.cancelLifecycle()
        hostKeyPrompter.cancelChallenges(for: session.id)
        session.lastErrorMessage = nil
        session.terminalBridge.clearPendingOutput()

        let attemptID = session.lifecycleAttemptID
        var effectiveProfile = session.host
        effectiveProfile.autoReconnect = true
        let initialSize = session.terminalBridge.currentSize()

        session.lifecycleTask = Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            defer {
                if session.lifecycleAttemptID == attemptID {
                    self.hostKeyPrompter.cancelChallenges(for: session.id)
                    session.lifecycleTask = nil
                }
            }
            do {
                try await session.controller.connect(
                    to: effectiveProfile,
                    initialSize: initialSize
                )
            } catch is CancellationError {
            } catch {
                if session.lifecycleAttemptID == attemptID {
                    session.lastErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private func teardownWorkspaceOverlays() {
        if voiceStateMachine.state.isActive {
            voiceStateMachine.cancel()
        }
        voiceStateMachine.dismissError()
        isMediaIntakePresented = false
        isNewTabHostPickerPresented = false
        copySheetPayload = nil
        exitSelectMode()
        isKeyboardVisible = false
        pendingURL = nil
        drawerPanel = .collapsed
        keyEncoder.clearModifiers()
    }
}
