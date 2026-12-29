import Foundation
import PocketshellCore
import PocketshellUI
import PocketshellVoiceMedia
import UIKit
import XCTest
@testable import Pocketshell

@MainActor
private final class TransportRegistry {
    var bySession: [UUID: MockAppTerminalTransport] = [:]
}

final class WorkspaceIntegrationTests: XCTestCase {
    @MainActor
    private func makeTestHarness(
        clipboardText: String? = "copied-text"
    ) -> (
        store: PocketshellWorkspaceStore,
        hostStore: KeychainHostStore,
        voiceBackend: MockAppSpeechBackend,
        transportsBySession: @MainActor () -> [UUID: MockAppTerminalTransport],
        defaultsSuite: String
    ) {
        let backend = InMemoryKeychainBackend()
        let hostStore = KeychainHostStore(backend: backend)
        let knownHosts = KeychainKnownHostsStore(backend: backend)
        let suiteName = "com.pocketshell.tests.workspace.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let preferences = AppPreferencesStore(userDefaults: defaults)
        let voiceBackend = MockAppSpeechBackend()

        let registry = TransportRegistry()
        let store = PocketshellWorkspaceStore(
            hostStore: hostStore,
            knownHostsStore: knownHosts,
            preferencesStore: preferences,
            voiceAPIKeyStore: VoiceAPIKeyStore(backend: backend),
            transportFactory: { sessionID, _, challengeHandler in
                let mock = MockAppTerminalTransport(onHostKeyChallenge: challengeHandler)
                registry.bySession[sessionID] = mock
                return mock
            },
            voiceBackend: voiceBackend,
            voiceHapticsBase: NoOpVoiceHaptics(),
            clipboardTextProvider: { clipboardText }
        )

        return (store, hostStore, voiceBackend, { registry.bySession }, suiteName)
    }

    @MainActor
    func testMultiTabSessionRoutingUnreadOutputAndTabCloseCleanup() async throws {
        let harness = makeTestHarness()
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()
        XCTAssertEqual(store.hosts.count, 2)

        let hostA = store.hosts[0] // dev-box (Linux SSH)
        let hostB = store.hosts[1] // workstation (Windows SSH)

        let sessionA = try XCTUnwrap(store.openSession(for: hostA))
        let connectedA = await waitUntil { sessionA.controller.state.isConnected }
        XCTAssertTrue(connectedA)

        let sessionB = try XCTUnwrap(store.openSession(for: hostB))
        let connectedB = await waitUntil { sessionB.controller.state.isConnected }
        XCTAssertTrue(connectedB)

        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.activeSessionID, sessionB.id)
        XCTAssertEqual(store.sessionTabs.count, 2)

        let transportA = try XCTUnwrap(harness.transportsBySession()[sessionA.id])
        let transportB = try XCTUnwrap(harness.transportsBySession()[sessionB.id])
        transportA.clearSentPayloads()
        transportB.clearSentPayloads()

        // Output arriving on background tab A marks unread output without disturbing active tab B
        transportA.emitOutput("background-ping\r\n")
        let markedUnread = await waitUntil { sessionA.hasUnreadOutput }
        XCTAssertTrue(markedUnread)
        XCTAssertFalse(sessionB.hasUnreadOutput)

        // Sending a sequence routes exclusively to active tab B
        store.sendSequenceToActiveSession("ls -la\r")
        let receivedOnB = await waitUntil { transportB.sentBytesConcatenated == "ls -la\r" }
        XCTAssertTrue(receivedOnB)
        XCTAssertEqual(transportA.sentBytesConcatenated, "")

        // Switching to tab A clears unread indicator and routes subsequent input to tab A
        store.selectTab(sessionA.id)
        XCTAssertEqual(store.activeSessionID, sessionA.id)
        XCTAssertFalse(sessionA.hasUnreadOutput)

        store.sendSequenceToActiveSession("pwd\r")
        let receivedOnA = await waitUntil { transportA.sentBytesConcatenated == "pwd\r" }
        XCTAssertTrue(receivedOnA)

        // Closing active tab A disconnects its transport and promotes tab B
        store.closeTab(sessionA.id)
        let disconnectedA = await waitUntil { transportA.disconnectCount == 1 }
        XCTAssertTrue(disconnectedA)
        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertEqual(store.activeSessionID, sessionB.id)
        XCTAssertTrue(store.isShowingWorkspace)

        // Closing final tab B returns cleanly to Hosts home
        store.closeTab(sessionB.id)
        let disconnectedB = await waitUntil { transportB.disconnectCount == 1 }
        XCTAssertTrue(disconnectedB)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.activeSessionID)
        XCTAssertFalse(store.isShowingWorkspace)
    }

    @MainActor
    func testVoiceCommitInsertOnlyInsertEnterCancelAndPushToTalkAutoEnter() async throws {
        let harness = makeTestHarness()
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()
        let session = try XCTUnwrap(store.openSession(for: store.hosts[1]))
        let connected = await waitUntil { session.controller.state.isConnected }
        XCTAssertTrue(connected)

        let transport = try XCTUnwrap(harness.transportsBySession()[session.id])
        transport.clearSentPayloads()

        // 1. Tap-to-speak toggle starts non-push-to-talk listening, collapses drawer, and inserts without Enter (`✓`)
        store.drawerPanel = .snippets
        store.toggleVoiceDictation()
        let startedListening = await waitUntil { store.voiceStateMachine.state == .listening }
        XCTAssertTrue(startedListening)
        XCTAssertFalse(store.voiceStateMachine.isPushToTalkActive)
        XCTAssertEqual(store.drawerPanel, .collapsed)
        XCTAssertTrue(store.isVoiceOverlayPresented)
        store.voiceStateMachine.updatePartial("git status")
        _ = store.voiceStateMachine.commitInsertOnly()

        let gotInsertOnly = await waitUntil { transport.sentBytesConcatenated == "git status" }
        XCTAssertTrue(gotInsertOnly)
        XCTAssertFalse(store.isVoiceOverlayPresented)

        // 2. Tap-to-speak -> Insert + Enter (`↵`)
        transport.clearSentPayloads()
        store.toggleVoiceDictation()
        let startedSecond = await waitUntil { store.voiceStateMachine.state == .listening }
        XCTAssertTrue(startedSecond)
        XCTAssertFalse(store.voiceStateMachine.isPushToTalkActive)
        store.voiceStateMachine.updateFinal("fm --version")
        _ = store.voiceStateMachine.commitInsertAndEnter()

        let gotInsertEnter = await waitUntil { transport.sentBytesConcatenated == "fm --version\r" }
        XCTAssertTrue(gotInsertEnter)
        XCTAssertFalse(store.isVoiceOverlayPresented)

        // 3. Cancel (`✕`) sends nothing
        transport.clearSentPayloads()
        store.toggleVoiceDictation()
        let startedThird = await waitUntil { store.voiceStateMachine.state == .listening }
        XCTAssertTrue(startedThird)
        store.voiceStateMachine.updatePartial("rm -rf /")
        store.voiceStateMachine.cancel()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(transport.sentBytesConcatenated, "")
        XCTAssertFalse(store.isVoiceOverlayPresented)

        // 4. Tapping voice toggle again while listening cancels and dismisses cleanly
        transport.clearSentPayloads()
        store.toggleVoiceDictation()
        let startedFourth = await waitUntil { store.voiceStateMachine.state == .listening }
        XCTAssertTrue(startedFourth)
        store.voiceStateMachine.updatePartial("discard me")
        store.toggleVoiceDictation()
        XCTAssertEqual(store.voiceStateMachine.state, .idle)
        XCTAssertFalse(store.isVoiceOverlayPresented)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(transport.sentBytesConcatenated, "")

        // 5. Permission error keeps voice overlay visible so user sees error banner
        harness.voiceBackend.setPermission(.microphoneDenied)
        await store.voiceStateMachine.startListening(pushToTalk: false)
        XCTAssertNotNil(store.voiceStateMachine.state.error)
        XCTAssertTrue(store.isVoiceOverlayPresented)
        XCTAssertFalse(store.isFloatingVoiceButtonVisible)
        store.voiceStateMachine.dismissError()
        XCTAssertFalse(store.isVoiceOverlayPresented)

        // 6. Floating bottom-left voice mic auto-hides whenever Extra Keys bar is visible
        XCTAssertTrue(store.isExtraKeysVisible)
        XCTAssertFalse(store.isFloatingVoiceButtonVisible)

        store.isExtraKeysVisible = false
        XCTAssertTrue(store.isFloatingVoiceButtonVisible)

        store.drawerPanel = .snippets
        XCTAssertFalse(store.isFloatingVoiceButtonVisible)
        store.drawerPanel = .collapsed
        XCTAssertTrue(store.isFloatingVoiceButtonVisible)

        harness.voiceBackend.setPermission(.authorized)
        store.toggleVoiceDictation()
        let listeningWhileExtraKeysHidden = await waitUntil { store.voiceStateMachine.state == .listening }
        XCTAssertTrue(listeningWhileExtraKeysHidden)
        XCTAssertFalse(store.isFloatingVoiceButtonVisible)
        store.voiceStateMachine.cancel()
        XCTAssertTrue(store.isFloatingVoiceButtonVisible)

        store.isExtraKeysVisible = true
        XCTAssertFalse(store.isFloatingVoiceButtonVisible)
    }

    @MainActor
    func testSFTPUploadConvertsJPEGRewritesWindowsAndTildePathsAndInjectsToOriginTab() async throws {
        let harness = makeTestHarness()
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()

        // Host 1 is workstation (Windows SSH) with C:/Users/user/ -> /mnt/c/Users/user/ rewrite
        let winHost = store.hosts[1]
        XCTAssertEqual(winHost.username, "user")
        XCTAssertEqual(winHost.remoteUploadDirectory, "C:/Users/user/.term-uploads")
        XCTAssertEqual(
            winHost.pathRewriteRule,
            PathRewriteRule(sftpPrefix: "C:/Users/user/", ptyPrefix: "/mnt/c/Users/user/")
        )
        let linuxHost = store.hosts[0]

        let winSession = try XCTUnwrap(store.openSession(for: winHost))
        let connectedWin = await waitUntil { winSession.controller.state.isConnected }
        XCTAssertTrue(connectedWin)

        let winTransport = try XCTUnwrap(harness.transportsBySession()[winSession.id])
        winTransport.configureUpload(remotePathPrefix: "/C:/Users/user/.term-uploads")
        winTransport.clearSentPayloads()

        // Open a second tab so winSession is NOT active, verifying upload still injects into winSession
        let linuxSession = try XCTUnwrap(store.openSession(for: linuxHost))
        let connectedLinux = await waitUntil { linuxSession.controller.state.isConnected }
        XCTAssertTrue(connectedLinux)
        let linuxTransport = try XCTUnwrap(harness.transportsBySession()[linuxSession.id])
        linuxTransport.clearSentPayloads()

        let pngData = makeTestPNGData()
        let fixedDate = Date(timeIntervalSince1970: 1_735_300_800) // 2024-12-27 12:00:00 UTC

        await winSession.uploadCoordinator.uploadImageData(
            pngData,
            date: fixedDate,
            randomHex: { "ab12" }
        )

        let expectedInjected = "/mnt/c/Users/user/.term-uploads/img-20241227-120000-ab12.jpg "
        XCTAssertEqual(winSession.uploadCoordinator.state, .succeeded(injectedPath: expectedInjected))

        let injectedOnWin = await waitUntil { winTransport.sentBytesConcatenated == expectedInjected }
        XCTAssertTrue(injectedOnWin)
        XCTAssertEqual(linuxTransport.sentBytesConcatenated, "")

        // Verify tilde-prefixed rewrite rule (`~/.term-uploads/` -> `/mnt/c/Users/user/.term-uploads/`)
        var tildeHost = linuxHost
        tildeHost.id = UUID()
        tildeHost.name = "win-tilde"
        tildeHost.remoteUploadDirectory = "~/.term-uploads"
        tildeHost.pathRewriteRule = PathRewriteRule(
            sftpPrefix: "~/.term-uploads/",
            ptyPrefix: "/mnt/c/Users/user/.term-uploads/"
        )
        let tildeSession = try XCTUnwrap(store.openSession(for: tildeHost))
        let connectedTilde = await waitUntil { tildeSession.controller.state.isConnected }
        XCTAssertTrue(connectedTilde)
        let tildeTransport = try XCTUnwrap(harness.transportsBySession()[tildeSession.id])
        // Simulate SFTP realpath(".") expanding `~` to Windows home directory
        tildeTransport.configureUpload(remotePathPrefix: "C:/Users/user/.term-uploads")
        tildeTransport.clearSentPayloads()

        await tildeSession.uploadCoordinator.uploadImageData(
            pngData,
            date: fixedDate,
            randomHex: { "cd34" }
        )

        let expectedTildeInjected = "/mnt/c/Users/user/.term-uploads/img-20241227-120000-cd34.jpg "
        XCTAssertEqual(tildeSession.uploadCoordinator.state, .succeeded(injectedPath: expectedTildeInjected))
        let injectedTilde = await waitUntil { tildeTransport.sentBytesConcatenated == expectedTildeInjected }
        XCTAssertTrue(injectedTilde)

        // Verify multi-photo batch upload rewrites all Windows paths and injects space-separated paths to winSession
        winTransport.clearSentPayloads()
        let batchHex = BatchAppHexSequence(["aa01", "bb02"])
        await winSession.uploadCoordinator.uploadImageBatch(
            [pngData, pngData],
            date: fixedDate,
            randomHex: { batchHex.next() }
        )
        let expectedBatchInjected =
            "/mnt/c/Users/user/.term-uploads/img-20241227-120000-aa01.jpg "
            + "/mnt/c/Users/user/.term-uploads/img-20241227-120000-bb02.jpg "
        XCTAssertEqual(winSession.uploadCoordinator.state, .succeeded(injectedPath: expectedBatchInjected))
        let injectedBatchOnWin = await waitUntil { winTransport.sentBytesConcatenated == expectedBatchInjected }
        XCTAssertTrue(injectedBatchOnWin)
        XCTAssertEqual(linuxTransport.sentBytesConcatenated, "")

        // Verify explicit non-silent error surfacing on SFTP failure
        tildeTransport.configureUpload(failure: MockUploadError.sftpFailed("SFTP subsystem disabled"))
        tildeTransport.clearSentPayloads()

        await tildeSession.uploadCoordinator.uploadImageData(
            pngData,
            date: fixedDate,
            randomHex: { "ef56" }
        )
        XCTAssertEqual(tildeSession.uploadCoordinator.state, .failed(message: "SFTP subsystem disabled"))
        XCTAssertEqual(tildeTransport.sentBytesConcatenated, "")
    }

    @MainActor
    func testCommandDialExtraKeysStickyModifiersTrackpadSnippetsAndURLTap() async throws {
        let harness = makeTestHarness(clipboardText: "echo pasted")
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()
        let session = try XCTUnwrap(store.openSession(for: store.hosts[1]))
        let connected = await waitUntil { session.controller.state.isConnected }
        XCTAssertTrue(connected)

        let transport = try XCTUnwrap(harness.transportsBySession()[session.id])
        transport.clearSentPayloads()

        // 1. Sticky Ctrl modifier applied to software keyboard input (`Ctrl` + `c` -> 0x03)
        store.keyEncoder.toggleCtrl()
        XCTAssertTrue(store.keyEncoder.isCtrlArmed)
        store.sendTerminalInput(Data("c".utf8), for: session.id)
        XCTAssertFalse(store.keyEncoder.isCtrlArmed)
        let gotCtrlC = await waitUntil { transport.sentBytesConcatenated == "\u{03}" }
        XCTAssertTrue(gotCtrlC)

        // 2. CommandDial clipboard paste action
        transport.clearSentPayloads()
        store.handleCommandDialAction(.pasteClipboard)
        let gotPaste = await waitUntil { transport.sentBytesConcatenated == "echo pasted" }
        XCTAssertTrue(gotPaste)

        // 3. ArrowTrackpadEngine -> PTY ANSI arrow sequences
        transport.clearSentPayloads()
        var trackpad = ArrowTrackpadEngine(stepPoints: 20.0)
        trackpad.begin(at: 100, y: 100)
        let directions = trackpad.update(to: 100, y: 55) // 2 steps up
        for dir in directions {
            store.sendSequenceToActiveSession(dir.ansiSequence)
        }
        let gotArrows = await waitUntil { transport.sentBytesConcatenated == "\u{1B}[A\u{1B}[A" }
        XCTAssertTrue(gotArrows)

        // 4. Snippets insert vs run immediately + persistence
        transport.clearSentPayloads()
        let snippet = QuickSnippetModel(title: "Status", command: "git status")
        store.addSnippet(snippet)
        store.drawerPanel = .snippets
        store.insertSnippet(snippet, runImmediately: true)
        XCTAssertEqual(store.drawerPanel, .collapsed)
        let gotSnippet = await waitUntil { transport.sentBytesConcatenated == "git status\r" }
        XCTAssertTrue(gotSnippet)
        store.deleteSnippet(snippet.id)
        XCTAssertFalse(store.snippets.contains(where: { $0.id == snippet.id }))

        // 5. Wrapped URL tap opens confirmation payload with accurate isWrappedAcrossLines flag
        let wrappedURL = try XCTUnwrap(URL(string: "https://example.com/very/long/path"))
        store.handleURLTap(
            DetectedURLMatch(
                url: wrappedURL,
                displayString: wrappedURL.absoluteString,
                source: .wrappedText,
                isMultiLine: true
            ),
            for: session.id
        )
        XCTAssertEqual(store.pendingURL?.url, wrappedURL)
        XCTAssertEqual(store.pendingURL?.isWrappedAcrossLines, true)

        let singleLineURL = try XCTUnwrap(URL(string: "https://example.com/single"))
        store.handleURLTap(
            DetectedURLMatch(
                url: singleLineURL,
                displayString: singleLineURL.absoluteString,
                source: .wrappedText,
                isMultiLine: false
            ),
            for: session.id
        )
        XCTAssertEqual(store.pendingURL?.url, singleLineURL)
        XCTAssertEqual(store.pendingURL?.isWrappedAcrossLines, false)
    }

    @MainActor
    func testHostKeyPromptQueueAndForegroundReconnect() async throws {
        let harness = makeTestHarness()
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()

        // Test FIFO host-key verification queue across two concurrent challenges
        let challenge1 = HostKeyChallenge(
            hostname: "dev-box.ts.net",
            port: 2222,
            algorithm: "ssh-ed25519",
            fingerprintSHA256: "SHA256:first",
            publicKeyWireData: Data([1, 2, 3]),
            kind: .unknownHost
        )
        let challenge2 = HostKeyChallenge(
            hostname: "workstation.ts.net",
            port: 22,
            algorithm: "ssh-ed25519",
            fingerprintSHA256: "SHA256:second",
            publicKeyWireData: Data([4, 5, 6]),
            kind: .hostKeyMismatch(previousFingerprintSHA256: "SHA256:old", previousAlgorithm: "ssh-ed25519")
        )

        let sessionID1 = UUID()
        let sessionID2 = UUID()

        let task1 = Task { @MainActor in
            await store.hostKeyPrompter.prompt(for: challenge1, sessionID: sessionID1)
        }
        let task2 = Task { @MainActor in
            await store.hostKeyPrompter.prompt(for: challenge2, sessionID: sessionID2)
        }

        let bothQueued = await waitUntil { store.hostKeyPrompter.pendingChallenge?.id == challenge1.id }
        XCTAssertTrue(bothQueued)

        store.hostKeyPrompter.resolve(.trustAndSave, for: challenge1.id)
        XCTAssertNil(store.hostKeyPrompter.pendingChallenge)
        let decision1 = await task1.value
        XCTAssertEqual(decision1, .trustAndSave)

        let secondPromoted = await waitUntil { store.hostKeyPrompter.pendingChallenge?.id == challenge2.id }
        XCTAssertTrue(secondPromoted)
        XCTAssertTrue(store.hostKeyPrompter.pendingChallenge?.isMismatch == true)

        store.hostKeyPrompter.cancelChallenges(for: sessionID2)
        let decision2 = await task2.value
        XCTAssertEqual(decision2, .reject)
        XCTAssertNil(store.hostKeyPrompter.pendingChallenge)

        // Test foreground auto-reconnect after a dropped connection
        let session = try XCTUnwrap(store.openSession(for: store.hosts[1]))
        let connected = await waitUntil { session.controller.state.isConnected }
        XCTAssertTrue(connected)

        let transport = try XCTUnwrap(harness.transportsBySession()[session.id])
        XCTAssertEqual(transport.connectCount, 1)

        transport.simulateDrop()
        let dropped = await waitUntil { !session.controller.state.isConnected }
        XCTAssertTrue(dropped)

        store.handleSceneDidBecomeActive()
        let reconnected = await waitUntil {
            session.controller.state.isConnected && transport.connectCount == 2
        }
        XCTAssertTrue(reconnected)
    }

    @MainActor
    func testHostEditorStagingAndCancelDoesNotCorruptExistingKey() throws {
        let harness = makeTestHarness()
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()

        let host = store.hosts[0]
        guard case .generatedEd25519(let originalKeyID) = host.authMethod else {
            XCTFail("Expected generatedEd25519 preset")
            return
        }
        let originalPair = try harness.hostStore.generateEd25519KeyPair(keyID: originalKeyID, comment: "pocketshell")

        let card = try XCTUnwrap(store.hostCardModels.first(where: { $0.id == host.id }))
        store.presentEditHost(card)

        let stagedPubKey = store.generateEd25519KeyForEditor()
        XCTAssertTrue(stagedPubKey.hasPrefix("ssh-ed25519 "))
        XCTAssertNotEqual(stagedPubKey, originalPair.openSSHPublicKey)

        // Cancelling editor must delete staged key and leave original host key intact
        let stagedKeyID = try XCTUnwrap(store.editorSession?.stagedGeneratedKeyID)
        store.cancelHostEditor()

        XCTAssertNil(try harness.hostStore.loadPrivateKeyMaterial(keyID: stagedKeyID))
        XCTAssertEqual(
            try harness.hostStore.loadOpenSSHPublicKey(keyID: originalKeyID),
            originalPair.openSSHPublicKey
        )
    }

    @MainActor
    func testInactiveTabAndHostsViewRejectLiveTerminalInputAndURLTaps() async throws {
        let harness = makeTestHarness()
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()

        let sessionA = try XCTUnwrap(store.openSession(for: store.hosts[0]))
        let connectedA = await waitUntil { sessionA.controller.state.isConnected }
        XCTAssertTrue(connectedA)

        let sessionB = try XCTUnwrap(store.openSession(for: store.hosts[1]))
        let connectedB = await waitUntil { sessionB.controller.state.isConnected }
        XCTAssertTrue(connectedB)

        let transportA = try XCTUnwrap(harness.transportsBySession()[sessionA.id])
        let transportB = try XCTUnwrap(harness.transportsBySession()[sessionB.id])
        transportA.clearSentPayloads()
        transportB.clearSentPayloads()

        store.keyEncoder.toggleCtrl()
        store.sendTerminalInput(Data("secret".utf8), for: sessionA.id)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(transportA.sentBytesConcatenated, "")
        XCTAssertEqual(transportB.sentBytesConcatenated, "")
        XCTAssertTrue(store.keyEncoder.isCtrlArmed)

        store.sendTerminalInput(Data("c".utf8), for: sessionB.id)
        let gotCtrlCOnB = await waitUntil { transportB.sentBytesConcatenated == "\u{03}" }
        XCTAssertTrue(gotCtrlCOnB)
        XCTAssertEqual(transportA.sentBytesConcatenated, "")

        let url = try XCTUnwrap(URL(string: "https://example.com/inactive"))
        store.handleURLTap(
            DetectedURLMatch(url: url, displayString: url.absoluteString, source: .wrappedText),
            for: sessionA.id
        )
        XCTAssertNil(store.pendingURL)

        transportB.clearSentPayloads()
        store.returnToHosts()
        XCTAssertFalse(store.isShowingWorkspace)
        store.sendTerminalInput(Data("hidden".utf8), for: sessionB.id)
        store.handleURLTap(
            DetectedURLMatch(url: url, displayString: url.absoluteString, source: .wrappedText),
            for: sessionB.id
        )
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(transportB.sentBytesConcatenated, "")
        XCTAssertNil(store.pendingURL)
    }

    @MainActor
    func testAutoReconnectTracksSettingsChangesAndEditedHostProfiles() async throws {
        let harness = makeTestHarness()
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()

        var settings = store.settings
        settings.autoReconnect = false
        store.applyUpdatedSettings(settings)

        let draft = HostDraft(
            name: "lab-box",
            hostname: "lab-old.local",
            port: 22,
            username: "devuser",
            authKind: .password,
            password: "secret"
        )
        XCTAssertTrue(store.saveHostDraft(draft))
        let savedHost = try XCTUnwrap(store.hosts.first(where: { $0.name == "lab-box" }))
        XCTAssertTrue(savedHost.autoReconnect)

        let session = try XCTUnwrap(store.openSession(for: savedHost))
        let connected = await waitUntil { session.controller.state.isConnected }
        XCTAssertTrue(connected)

        let transport = try XCTUnwrap(harness.transportsBySession()[session.id])
        XCTAssertEqual(transport.connectCount, 1)
        XCTAssertEqual(transport.lastConnectedProfile?.hostname, "lab-old.local")

        transport.simulateDrop()
        let dropped = await waitUntil { !session.controller.state.isConnected }
        XCTAssertTrue(dropped)

        store.handleSceneDidBecomeActive()
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(transport.connectCount, 1)

        settings.autoReconnect = true
        store.applyUpdatedSettings(settings)

        store.handleSceneDidBecomeActive()
        let reconnectedAfterToggle = await waitUntil {
            session.controller.state.isConnected && transport.connectCount == 2
        }
        XCTAssertTrue(reconnectedAfterToggle)

        let card = try XCTUnwrap(store.hostCardModels.first(where: { $0.id == savedHost.id }))
        store.presentEditHost(card)
        var editedDraft = card.toDraft()
        editedDraft.hostname = "lab-new.local"
        editedDraft.portText = "2222"
        XCTAssertTrue(store.saveHostDraft(editedDraft))
        XCTAssertEqual(session.host.hostname, "lab-new.local")
        XCTAssertEqual(session.host.port, 2222)

        store.handleSceneDidBecomeActive()
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(transport.connectCount, 2)

        transport.simulateDrop()
        let droppedAfterEdit = await waitUntil { !session.controller.state.isConnected }
        XCTAssertTrue(droppedAfterEdit)

        store.handleSceneDidBecomeActive()
        let reconnectedWithUpdatedHost = await waitUntil {
            session.controller.state.isConnected
                && transport.connectCount == 3
                && transport.lastConnectedProfile?.hostname == "lab-new.local"
                && transport.lastConnectedProfile?.port == 2222
        }
        XCTAssertTrue(reconnectedWithUpdatedHost)
    }

    @MainActor
    func testPinchFontSizeBeyondSettingsBoundsReconcilesPreferences() throws {
        let harness = makeTestHarness()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: harness.defaultsSuite))
        defer { defaults.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        var settings = store.settings
        settings.fontSize = 24.0
        store.applyUpdatedSettings(settings)

        TerminalFontPreferences.saveFontSize(28.0, to: defaults)
        store.handlePinchFontSizeChange(28.0)
        XCTAssertEqual(store.settings.fontSize, 24.0)
        XCTAssertEqual(TerminalFontPreferences.loadFontSize(from: defaults), 24.0)

        settings.fontSize = 10.0
        store.applyUpdatedSettings(settings)

        TerminalFontPreferences.saveFontSize(9.0, to: defaults)
        store.handlePinchFontSizeChange(9.0)
        XCTAssertEqual(store.settings.fontSize, 10.0)
        XCTAssertEqual(TerminalFontPreferences.loadFontSize(from: defaults), 10.0)
    }

    @MainActor
    func testKeyboardSingleTapReopensAfterVoiceDismissalAndSystemHideSync() async throws {
        let harness = makeTestHarness()
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()
        let session = try XCTUnwrap(store.openSession(for: store.hosts[0]))
        let connected = await waitUntil { session.controller.state.isConnected }
        XCTAssertTrue(connected)

        // 1. Open keyboard via toggleKeyboard -> visible & focused
        store.handleCommandDialAction(.toggleKeyboard)
        XCTAssertTrue(store.isKeyboardVisible)
        XCTAssertTrue(store.isExtraKeysVisible)
        XCTAssertTrue(session.terminalBridge.isKeyboardFocused)

        // 2. Opening Voice hides keyboard AND syncs isKeyboardVisible == false (even if isExtraKeysVisible stayed true)
        store.toggleVoiceDictation()
        let started = await waitUntil { store.voiceStateMachine.state == .listening }
        XCTAssertTrue(started)
        XCTAssertFalse(store.isKeyboardVisible)
        XCTAssertFalse(session.terminalBridge.isKeyboardFocused)

        // 3. Cancel Voice -> tapping Keyboard button ONCE immediately reopens keyboard (no double-tap!)
        store.voiceStateMachine.cancel()
        store.handleCommandDialAction(.toggleKeyboard)
        XCTAssertTrue(store.isKeyboardVisible)
        XCTAssertTrue(store.isExtraKeysVisible)
        XCTAssertTrue(session.terminalBridge.isKeyboardFocused)

        // 4. System keyboard hide notification also syncs state so next single tap reopens immediately
        store.handleSystemKeyboardVisibilityChange(false)
        XCTAssertFalse(store.isKeyboardVisible)
        store.handleCommandDialAction(.toggleKeyboard)
        XCTAssertTrue(store.isKeyboardVisible)
        XCTAssertTrue(session.terminalBridge.isKeyboardFocused)

        // 5. Tapping Keyboard while visible hides it cleanly on 1 tap
        store.handleCommandDialAction(.toggleKeyboard)
        XCTAssertFalse(store.isKeyboardVisible)
        XCTAssertFalse(store.isExtraKeysVisible)
        XCTAssertFalse(session.terminalBridge.isKeyboardFocused)
    }

    @MainActor
    func testDirectInlineSelectionZonesWhisperKeychainAndBundledNerdFont() throws {
        let harness = makeTestHarness()
        defer { UserDefaults(suiteName: harness.defaultsSuite)?.removePersistentDomain(forName: harness.defaultsSuite) }

        let store = harness.store
        store.loadInitialHosts()
        let session = try XCTUnwrap(store.openSession(for: store.hosts[0]))

        let bounds = CGRect(x: 0, y: 0, width: 390, height: 700)
        let leftPoint = CGPoint(x: 80, y: 240)
        let rightPoint = CGPoint(x: 280, y: 240)

        // Default settings: Right Half Arrows / Left Select -> inline selection allowed on left only
        XCTAssertEqual(store.settings.dialCustomSlot, .tmux)
        XCTAssertEqual(session.terminalBridge.shouldAllowInlineSelectionAt?(leftPoint, bounds), true)
        XCTAssertEqual(session.terminalBridge.shouldAllowInlineSelectionAt?(rightPoint, bounds), false)

        // Switching zone to `.off` allows inline selection across the full terminal canvas
        var updated = store.settings
        updated.holdArrowZone = .off
        store.applyUpdatedSettings(updated)
        XCTAssertEqual(session.terminalBridge.shouldAllowInlineSelectionAt?(leftPoint, bounds), true)
        XCTAssertEqual(session.terminalBridge.shouldAllowInlineSelectionAt?(rightPoint, bounds), true)

        // Returning to Hosts screen disables inline terminal selection
        store.returnToHosts()
        XCTAssertEqual(session.terminalBridge.shouldAllowInlineSelectionAt?(leftPoint, bounds), false)

        // Whisper API key persists in Keychain (not UserDefaults) and clears cleanly
        XCTAssertFalse(store.hasSavedWhisperAPIKey)
        store.saveWhisperAPIKey("gsk_sample_key")
        XCTAssertTrue(store.hasSavedWhisperAPIKey)
        XCTAssertEqual(store.voiceAPIKeyStore.loadWhisperAPIKey(), "gsk_sample_key")
        store.clearWhisperAPIKey()
        XCTAssertFalse(store.hasSavedWhisperAPIKey)
        XCTAssertNil(store.voiceAPIKeyStore.loadWhisperAPIKey())

        // Verify bundled JetBrainsMono Nerd Font TTF is present in app bundle and loads via UIFont
        let bundledFontURL = Bundle.main.url(
            forResource: "JetBrainsMonoNerdFontMono-Regular",
            withExtension: "ttf"
        )
        XCTAssertNotNil(bundledFontURL, "Bundled Nerd Font TTF must be copied into Pocketshell.app resources")
        let loadedFont = UIFont(name: "JetBrainsMonoNFM-Regular", size: 14)
        XCTAssertNotNil(loadedFont, "UIAppFonts must register JetBrainsMonoNFM-Regular for runtime loading")
    }
}

private final class BatchAppHexSequence: @unchecked Sendable {
    private let lock = NSLock()
    private let items: [String]
    private var idx = 0

    init(_ items: [String]) {
        self.items = items
    }

    func next() -> String {
        lock.lock()
        defer { lock.unlock() }
        let value = items[idx % items.count]
        idx += 1
        return value
    }
}
