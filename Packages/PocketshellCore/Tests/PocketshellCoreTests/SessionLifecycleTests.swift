@preconcurrency import Citadel
import Foundation
import os
import PocketshellCore
import XCTest

private final class MockTerminalTransport: TerminalTransportProtocol {
    private struct Storage: Sendable {
        var state: SessionState = .disconnected
        var alive: Bool = false
        var handlesStartupInternally: Bool = false
        var livenessProbeOverride: Bool?
        var immediatePostConnectState: SessionState?
        var connectCount: Int = 0
        var disconnectCount: Int = 0
        var sentPayloads: [Data] = []
        var resizedSizes: [TerminalSize] = []
        var eventLog: [String] = []
        var connectedProfiles: [HostProfile] = []
        var connectGates: [CheckedContinuation<Void, Error>] = []
        var connectGateWaiter: (expectedCount: Int, continuation: CheckedContinuation<Void, Never>)?
        var suspendNextConnectCount: Int = 0
        var pendingConnectResumes: Int = 0
        var disconnectGates: [CheckedContinuation<Void, Never>] = []
        var disconnectGateWaiter: (expectedCount: Int, continuation: CheckedContinuation<Void, Never>)?
        var suspendNextDisconnectCount: Int = 0
        var pendingDisconnectResumes: Int = 0
        var sendDelayNanoseconds: UInt64 = 0
        var resizeDelayNanoseconds: UInt64 = 0
        var failNextSend: Bool = false
        var failNextConnectError: Error?
        var lifecycleLog: [String] = []
    }

    let stateStream: AsyncStream<SessionState>
    let outputStream: AsyncStream<Data>

    private let stateContinuation: AsyncStream<SessionState>.Continuation
    private let outputContinuation: AsyncStream<Data>.Continuation
    private let storage = OSAllocatedUnfairLock(initialState: Storage())

    init() {
        let statePair = AsyncStream.makeStream(of: SessionState.self, bufferingPolicy: .unbounded)
        self.stateStream = statePair.stream
        self.stateContinuation = statePair.continuation

        let outputPair = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        self.outputStream = outputPair.stream
        self.outputContinuation = outputPair.continuation
    }

    deinit {
        stateContinuation.finish()
        outputContinuation.finish()
    }

    var handlesStartupCommandInternally: Bool {
        storage.withLock { $0.handlesStartupInternally }
    }

    var state: SessionState {
        get async {
            storage.withLock { $0.state }
        }
    }

    func connect(to profile: HostProfile, initialSize: TerminalSize) async throws {
        let (shouldSuspend, injectedError) = storage.withLock { s -> (Bool, Error?) in
            s.connectCount += 1
            s.connectedProfiles.append(profile)
            s.lifecycleLog.append("connect:\(profile.name)")
            s.state = .connecting
            let error = s.failNextConnectError
            s.failNextConnectError = nil
            if s.suspendNextConnectCount > 0 {
                s.suspendNextConnectCount -= 1
                return (true, error)
            }
            return (false, error)
        }
        stateContinuation.yield(.connecting)

        if let injectedError {
            throw injectedError
        }

        if shouldSuspend {
            try await withCheckedThrowingContinuation { continuation in
                let (shouldResumeImmediately, waiter) = storage.withLock { s -> (Bool, CheckedContinuation<Void, Never>?) in
                    if s.pendingConnectResumes > 0 {
                        s.pendingConnectResumes -= 1
                        return (true, nil)
                    }
                    s.connectGates.append(continuation)
                    var readyWaiter: CheckedContinuation<Void, Never>?
                    if let pendingWaiter = s.connectGateWaiter, s.connectGates.count >= pendingWaiter.expectedCount {
                        s.connectGateWaiter = nil
                        readyWaiter = pendingWaiter.continuation
                    }
                    return (false, readyWaiter)
                }
                waiter?.resume()
                if shouldResumeImmediately {
                    continuation.resume()
                }
            }
        }

        let postState = storage.withLock { s -> SessionState? in
            let override = s.immediatePostConnectState
            s.immediatePostConnectState = nil
            if let override {
                s.state = override
                s.alive = override.isConnected
            } else {
                s.state = .connected
                s.alive = true
            }
            s.livenessProbeOverride = nil
            return override
        }
        if let postState {
            stateContinuation.yield(.connected)
            stateContinuation.yield(postState)
        } else {
            stateContinuation.yield(.connected)
        }
    }

    func send(_ data: Data) async throws {
        let (delay, shouldFail) = storage.withLock { s -> (UInt64, Bool) in
            let fail = s.failNextSend
            s.failNextSend = false
            return (s.sendDelayNanoseconds, fail)
        }
        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
        if shouldFail {
            throw CitadelSSHError.ptyNotReady
        }
        storage.withLock { s in
            s.sentPayloads.append(data)
            let text = String(data: data, encoding: .utf8) ?? "<binary>"
            s.eventLog.append("send:\(text)")
        }
    }

    func resize(to size: TerminalSize) async throws {
        let delay = storage.withLock { $0.resizeDelayNanoseconds }
        if delay > 0 {
            try await Task.sleep(nanoseconds: delay)
        }
        storage.withLock { s in
            s.resizedSizes.append(size)
            s.eventLog.append("resize:\(size.cols)x\(size.rows)")
        }
    }

    func disconnect() async {
        let shouldSuspend = storage.withLock { s -> Bool in
            s.disconnectCount += 1
            s.lifecycleLog.append("disconnect:start")
            if s.suspendNextDisconnectCount > 0 {
                s.suspendNextDisconnectCount -= 1
                return true
            }
            return false
        }

        if shouldSuspend {
            await withCheckedContinuation { continuation in
                let (shouldResumeImmediately, waiter) = storage.withLock { s -> (Bool, CheckedContinuation<Void, Never>?) in
                    if s.pendingDisconnectResumes > 0 {
                        s.pendingDisconnectResumes -= 1
                        return (true, nil)
                    }
                    s.disconnectGates.append(continuation)
                    var readyWaiter: CheckedContinuation<Void, Never>?
                    if let pendingWaiter = s.disconnectGateWaiter, s.disconnectGates.count >= pendingWaiter.expectedCount {
                        s.disconnectGateWaiter = nil
                        readyWaiter = pendingWaiter.continuation
                    }
                    return (false, readyWaiter)
                }
                waiter?.resume()
                if shouldResumeImmediately {
                    continuation.resume()
                }
            }
        }

        storage.withLock { s in
            s.alive = false
            s.state = .disconnected
            s.lifecycleLog.append("disconnect:end")
        }
        stateContinuation.yield(.disconnected)
    }

    func isConnectionAlive() async -> Bool {
        storage.withLock { s in
            if let override = s.livenessProbeOverride {
                if !override {
                    s.alive = false
                    s.state = .disconnected
                }
                return override
            }
            return s.alive
        }
    }

    func uploadFile(
        data: Data,
        remoteDirectory: String,
        filename: String,
        pathRewriteRule: PathRewriteRule?,
        onProgress: (@Sendable (SFTPUploadProgress) -> Void)?
    ) async throws -> SFTPUploadResult {
        let cleanFilename = try RemotePathBuilder.validateFilename(filename)
        let remotePath = RemotePathBuilder.join(directory: remoteDirectory, filename: cleanFilename)
        let terminalPath = pathRewriteRule?.rewrite(remotePath) ?? remotePath
        let escaped = POSIXShellEscaper.escape(terminalPath, trailingSpace: true)
        onProgress?(SFTPUploadProgress(bytesUploaded: Int64(data.count), totalBytes: Int64(data.count)))
        return SFTPUploadResult(
            remoteSFTPPath: remotePath,
            terminalInsertPath: terminalPath,
            escapedTerminalPath: escaped,
            bytesUploaded: Int64(data.count)
        )
    }

    // MARK: - Test Controls

    func simulateUnexpectedDrop() {
        storage.withLock { s in
            s.alive = false
            s.state = .disconnected
        }
        stateContinuation.yield(.disconnected)
    }

    func simulateHalfOpenSocket() {
        storage.withLock { s in
            s.livenessProbeOverride = false
        }
    }

    func yieldStaleStateEvent(_ state: SessionState) {
        stateContinuation.yield(state)
    }

    func setHandlesStartupInternally(_ value: Bool) {
        storage.withLock { $0.handlesStartupInternally = value }
    }

    func setImmediatePostConnectState(_ state: SessionState?) {
        storage.withLock { $0.immediatePostConnectState = state }
    }

    func setSuspendNextConnect(_ suspend: Bool) {
        storage.withLock { s in
            s.suspendNextConnectCount = suspend ? 1 : 0
            s.pendingConnectResumes = 0
        }
    }

    func setSuspendNextConnectCount(_ count: Int) {
        storage.withLock { s in
            s.suspendNextConnectCount = count
            s.pendingConnectResumes = 0
        }
    }

    func waitUntilConnectSuspended(count expectedCount: Int = 1) async {
        await withCheckedContinuation { continuation in
            let alreadySuspended = storage.withLock { s -> Bool in
                if s.connectGates.count >= expectedCount {
                    return true
                }
                s.connectGateWaiter = (expectedCount, continuation)
                return false
            }
            if alreadySuspended {
                continuation.resume()
            }
        }
    }

    func resumeSuspendedConnect() {
        let cont = storage.withLock { s -> CheckedContinuation<Void, Error>? in
            if !s.connectGates.isEmpty {
                return s.connectGates.removeFirst()
            }
            s.pendingConnectResumes += 1
            return nil
        }
        cont?.resume()
    }

    func setSendDelay(milliseconds: UInt64) {
        storage.withLock { $0.sendDelayNanoseconds = milliseconds * 1_000_000 }
    }

    func setResizeDelay(milliseconds: UInt64) {
        storage.withLock { $0.resizeDelayNanoseconds = milliseconds * 1_000_000 }
    }

    func setFailNextSend(_ fail: Bool) {
        storage.withLock { $0.failNextSend = fail }
    }

    func setFailNextConnectError(_ error: Error?) {
        storage.withLock { $0.failNextConnectError = error }
    }

    func setSuspendNextDisconnectCount(_ count: Int) {
        storage.withLock { s in
            s.suspendNextDisconnectCount = count
            s.pendingDisconnectResumes = 0
        }
    }

    func waitUntilDisconnectSuspended(count expectedCount: Int = 1) async {
        await withCheckedContinuation { continuation in
            let alreadySuspended = storage.withLock { s -> Bool in
                if s.disconnectGates.count >= expectedCount {
                    return true
                }
                s.disconnectGateWaiter = (expectedCount, continuation)
                return false
            }
            if alreadySuspended {
                continuation.resume()
            }
        }
    }

    func resumeSuspendedDisconnect() {
        let cont = storage.withLock { s -> CheckedContinuation<Void, Never>? in
            if !s.disconnectGates.isEmpty {
                return s.disconnectGates.removeFirst()
            }
            s.pendingDisconnectResumes += 1
            return nil
        }
        cont?.resume()
    }

    var connectCount: Int { storage.withLock { $0.connectCount } }
    var disconnectCount: Int { storage.withLock { $0.disconnectCount } }
    var resizedSizes: [TerminalSize] { storage.withLock { $0.resizedSizes } }
    var eventLog: [String] { storage.withLock { $0.eventLog } }
    var lifecycleLog: [String] { storage.withLock { $0.lifecycleLog } }
    var sentStrings: [String] {
        storage.withLock { s in
            s.sentPayloads.compactMap { String(data: $0, encoding: .utf8) }
        }
    }
}

@MainActor
final class SessionLifecycleTests: XCTestCase {
    func testConnectInjectsStartupCommand() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.linuxDevBoxPreset()

        try await controller.connect(to: profile, initialSize: TerminalSize(cols: 100, rows: 32))

        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(transport.connectCount, 1)
        XCTAssertEqual(transport.sentStrings, ["tmux attach || tmux\r"])
    }

    func testDisconnectTransitionsStateToDisconnectedAndClearsActiveProfile() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.windowsWorkstationPreset()

        try await controller.connect(to: profile)
        XCTAssertEqual(controller.state, .connected)
        XCTAssertTrue(transport.sentStrings.isEmpty)

        await controller.disconnect()
        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertNil(controller.activeProfile)
        XCTAssertEqual(transport.disconnectCount, 1)

        // Foreground return after explicit disconnect must NOT auto-reconnect
        let reconnected = await controller.handleSceneDidBecomeActive()
        XCTAssertFalse(reconnected)
        XCTAssertEqual(transport.connectCount, 1)
    }

    func testForegroundReturnTriggersAutoReconnectWhenDropped() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        var profile = HostProfile.linuxDevBoxPreset()
        profile.autoReconnect = true

        try await controller.connect(to: profile)
        XCTAssertEqual(transport.connectCount, 1)

        let reconnectedWhileAlive = await controller.handleSceneDidBecomeActive()
        XCTAssertFalse(reconnectedWhileAlive)
        XCTAssertEqual(transport.connectCount, 1)

        transport.simulateUnexpectedDrop()

        let didReconnect = await controller.handleSceneDidBecomeActive()
        XCTAssertTrue(didReconnect)
        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(transport.connectCount, 2)
        XCTAssertEqual(transport.sentStrings, ["tmux attach || tmux\r", "tmux attach || tmux\r"])
    }

    func testForegroundReturnDoesNotReconnectWhenAutoReconnectDisabled() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        var profile = HostProfile.windowsWorkstationPreset()
        profile.autoReconnect = false

        try await controller.connect(to: profile)
        transport.simulateUnexpectedDrop()

        let didReconnect = await controller.handleSceneDidBecomeActive()
        XCTAssertFalse(didReconnect)
        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertEqual(transport.connectCount, 1)
    }

    func testResizeDuringConnectingIsReconciledBeforeStartupCommand() async throws {
        let transport = MockTerminalTransport()
        transport.setSuspendNextConnect(true)
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.linuxDevBoxPreset()

        let connectTask = Task {
            try await controller.connect(to: profile, initialSize: .defaultSize)
        }

        await transport.waitUntilConnectSuspended()

        controller.enqueueResize(to: TerminalSize(cols: 46, rows: 35))
        transport.resumeSuspendedConnect()
        try await connectTask.value

        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(controller.lastTerminalSize, TerminalSize(cols: 46, rows: 35))
        XCTAssertEqual(transport.eventLog, ["resize:46x35", "send:tmux attach || tmux\r"])
    }

    func testForegroundBounceDuringConnectingDoesNotDuplicateHandshake() async throws {
        let transport = MockTerminalTransport()
        transport.setSuspendNextConnect(true)
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.linuxDevBoxPreset()

        let connectTask = Task {
            try await controller.connect(to: profile)
        }

        await transport.waitUntilConnectSuspended()

        let didReconnect = await controller.handleSceneDidBecomeActive()
        XCTAssertFalse(didReconnect)
        XCTAssertEqual(transport.connectCount, 1)

        transport.resumeSuspendedConnect()
        try await connectTask.value
        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(transport.connectCount, 1)
    }

    func testStaleStreamEventsDoNotOverwriteControllerState() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.windowsWorkstationPreset()

        try await controller.connect(to: profile)
        XCTAssertEqual(controller.state, .connected)

        // Queued failure from an older drop while transport is currently connected
        transport.yieldStaleStateEvent(.failed("stale connection reset"))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(controller.state, .connected)

        // If startup command fails, queued .connected from stream must not overwrite .failed
        let wslProfile = HostProfile.linuxDevBoxPreset()
        transport.setFailNextSend(true)
        do {
            try await controller.connect(to: wslProfile)
            XCTFail("Expected startup command failure")
        } catch {
        }
        try await Task.sleep(for: .milliseconds(30))
        if case .failed = controller.state {
        } else {
            XCTFail("Expected .failed state after startup command error, got \(controller.state)")
        }
    }

    func testOutboundEnqueuePreservesFIFOOrderAndCoalescesConsecutiveResizes() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.windowsWorkstationPreset()

        try await controller.connect(to: profile)
        transport.setSendDelay(milliseconds: 15)

        controller.enqueueSend(Data("a".utf8))
        controller.enqueueSend(Data("b".utf8))
        controller.enqueueResize(to: TerminalSize(cols: 50, rows: 20))
        controller.enqueueResize(to: TerminalSize(cols: 60, rows: 25))
        controller.enqueueSend(Data("c".utf8))

        // Wait for ordered queue to flush by awaiting a final send
        try await controller.sendText("d")

        XCTAssertEqual(
            transport.eventLog,
            ["send:a", "send:b", "resize:60x25", "send:c", "send:d"]
        )
    }

    func testHalfOpenSocketDetectedByForegroundProbeTriggersReconnect() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        var profile = HostProfile.linuxDevBoxPreset()
        profile.autoReconnect = true

        try await controller.connect(to: profile)
        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(transport.connectCount, 1)

        // Local state still reports connected, but round-trip probe detects half-open socket
        transport.simulateHalfOpenSocket()

        let didReconnect = await controller.handleSceneDidBecomeActive()
        XCTAssertTrue(didReconnect)
        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(transport.connectCount, 2)
        XCTAssertEqual(transport.sentStrings, ["tmux attach || tmux\r", "tmux attach || tmux\r"])
    }

    func testLivenessProbeTimesOutPromptlyOnHungOperation() async {
        let clock = ContinuousClock()
        let start = clock.now
        let hungAlive = await LivenessProbe.run(timeout: .milliseconds(60)) {
            try? await Task.sleep(for: .seconds(10))
            return true
        }
        let elapsed = start.duration(to: clock.now)

        XCTAssertFalse(hungAlive)
        XCTAssertLessThan(elapsed, .seconds(1))

        let healthyAlive = await LivenessProbe.run(timeout: .seconds(1)) {
            true
        }
        XCTAssertTrue(healthyAlive)
    }

    func testUploadFileRejectsTraversalAndControlCharactersAtControllerBoundary() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        try await controller.connect(to: HostProfile.linuxDevBoxPreset())

        for badFilename in ["../../.ssh/authorized_keys", "/", "sub/img.jpg", "img\u{03}id\r.jpg"] {
            do {
                _ = try await controller.uploadFile(data: Data([1, 2, 3]), filename: badFilename)
                XCTFail("Expected invalidRemotePath for \(badFilename.debugDescription)")
            } catch let error as CitadelSSHError {
                XCTAssertEqual(error, .invalidRemotePath(badFilename))
            }
        }
    }

    func testCitadelClientRejectsNon32ByteGeneratedEd25519KeyMaterial() async throws {
        let backend = InMemoryKeychainBackend()
        let hostStore = KeychainHostStore(backend: backend)
        let knownHosts = KeychainKnownHostsStore(backend: backend)
        try backend.save(
            Data("not-32-bytes".utf8),
            service: KeychainHostStore.ServiceNamespace.privateKeys,
            account: "bad-generated-key"
        )

        let client = CitadelSSHClient(hostStore: hostStore, knownHostsStore: knownHosts)
        let profile = HostProfile(
            name: "test",
            hostname: "127.0.0.1",
            port: 2222,
            username: "devuser",
            authMethod: .generatedEd25519(keyID: "bad-generated-key")
        )

        do {
            try await client.connect(to: profile, initialSize: .defaultSize)
            XCTFail("Expected unsupportedPrivateKey for non-32-byte generated Ed25519 key")
        } catch let error as CitadelSSHError {
            if case .unsupportedPrivateKey = error {
            } else {
                XCTFail("Expected unsupportedPrivateKey, got \(error)")
            }
        }

        let finalState = await client.state
        if case .failed = finalState {
        } else {
            XCTFail("Expected .failed state, got \(finalState)")
        }
    }

    func testLivenessProbeClassifiesServerRepliedErrorsAsAliveAndTransportErrorsAsDead() {
        XCTAssertTrue(LivenessProbe.isServerRepliedAliveError(CitadelError.commandOutputTooLarge))
        XCTAssertTrue(LivenessProbe.isServerRepliedAliveError(CitadelError.channelFailure))

        XCTAssertFalse(LivenessProbe.isServerRepliedAliveError(CitadelError.channelCreationFailed))
        XCTAssertFalse(LivenessProbe.isServerRepliedAliveError(CitadelSSHError.notConnected))
        XCTAssertFalse(LivenessProbe.isServerRepliedAliveError(CancellationError()))
    }

    func testImmediateDisconnectDuringConnectDoesNotLeaveControllerStuckConnected() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.windowsWorkstationPreset()

        transport.setImmediatePostConnectState(.disconnected)
        try await controller.connect(to: profile)
        XCTAssertEqual(controller.state, .disconnected)

        transport.setImmediatePostConnectState(.failed("remote PTY exited"))
        try await controller.connect(to: profile)
        XCTAssertEqual(controller.state, .failed("remote PTY exited"))

        // Sibling path: foreground auto-reconnect hitting an immediate remote close
        try await controller.connect(to: profile)
        XCTAssertEqual(controller.state, .connected)
        transport.simulateUnexpectedDrop()
        transport.setImmediatePostConnectState(.disconnected)
        let didReconnect = await controller.handleSceneDidBecomeActive()
        XCTAssertFalse(didReconnect)
        XCTAssertEqual(controller.state, .disconnected)
    }

    func testSupersededConnectDoesNotCancelNewerPreConnectResizeTask() async throws {
        let transport = MockTerminalTransport()
        transport.setHandlesStartupInternally(true)
        transport.setSuspendNextConnectCount(2)
        transport.setResizeDelay(milliseconds: 50)
        let controller = TerminalSessionController(transport: transport)
        let hostA = HostProfile.linuxDevBoxPreset()
        let hostB = HostProfile.windowsWorkstationPreset()

        let firstConnect = Task {
            try await controller.connect(to: hostA, initialSize: .defaultSize)
        }
        await transport.waitUntilConnectSuspended(count: 1)

        let secondConnect = Task {
            try await controller.connect(to: hostB, initialSize: .defaultSize)
        }
        await transport.waitUntilConnectSuspended(count: 2)

        controller.enqueueResize(to: TerminalSize(cols: 46, rows: 35))
        await Task.yield()

        transport.resumeSuspendedConnect()
        do {
            try await firstConnect.value
            XCTFail("Expected superseded connect to throw CancellationError")
        } catch is CancellationError {
        }

        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(transport.resizedSizes, [TerminalSize(cols: 46, rows: 35)])

        transport.resumeSuspendedConnect()
        try await secondConnect.value
        XCTAssertEqual(controller.state, .connected)
    }

    func testConnectWaitsForInFlightDisconnectBeforeOpeningNextSession() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let hostA = HostProfile.linuxDevBoxPreset()
        let hostB = HostProfile.windowsWorkstationPreset()

        try await controller.connect(to: hostA)
        XCTAssertEqual(controller.state, .connected)

        transport.setSuspendNextDisconnectCount(1)
        let disconnectTask = Task {
            await controller.disconnect()
        }
        await transport.waitUntilDisconnectSuspended(count: 1)

        let connectTask = Task {
            try await controller.connect(to: hostB)
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(transport.connectCount, 1)

        transport.resumeSuspendedDisconnect()
        await disconnectTask.value
        try await connectTask.value

        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(controller.activeProfile?.id, hostB.id)
        XCTAssertEqual(
            transport.lifecycleLog,
            ["connect:\(hostA.name)", "disconnect:start", "disconnect:end", "connect:\(hostB.name)"]
        )
    }

    func testRetryConnectWaitsForFailedConnectErrorDisconnectBeforeConnecting() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let hostA = HostProfile.linuxDevBoxPreset()
        let hostB = HostProfile.windowsWorkstationPreset()

        transport.setFailNextConnectError(CitadelSSHError.notConnected)
        transport.setSuspendNextDisconnectCount(1)

        let failedConnect = Task {
            try await controller.connect(to: hostA)
        }
        await transport.waitUntilDisconnectSuspended(count: 1)

        let retryConnect = Task {
            try await controller.connect(to: hostB)
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(transport.connectCount, 1)

        transport.resumeSuspendedDisconnect()
        do {
            try await failedConnect.value
            XCTFail("Expected initial connect failure")
        } catch {
        }
        try await retryConnect.value

        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(controller.activeProfile?.id, hostB.id)
        XCTAssertEqual(
            transport.lifecycleLog,
            ["connect:\(hostA.name)", "disconnect:start", "disconnect:end", "connect:\(hostB.name)"]
        )
    }

    func testCancelledConnectTransitionsToDisconnectedInsteadOfFailed() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.windowsWorkstationPreset()

        transport.setFailNextConnectError(CancellationError())

        do {
            try await controller.connect(to: profile)
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        }

        XCTAssertEqual(controller.state, .disconnected)
    }

    // MARK: - Issue #13: NetworkWakePreflight & Transient Reconnect Retry

    func testNetworkWakePreflightPrefersResolvedIPv4WhileTOFUStaysKeyedByLogicalHostname() async throws {
        struct TransientNetworkError: Error, Sendable {}

        let recordedProbes = OSAllocatedUnfairLock<[String]>(initialState: [])
        let recordedConnectHosts = OSAllocatedUnfairLock<[String]>(initialState: [])

        let connectedHost = try await NetworkWakePreflight.connectWithWakeAndRetry(
            hostname: "dev-box.tail-demo.ts.net",
            port: 2222,
            timeout: .milliseconds(250),
            retryDelay: .zero,
            probe: { hostname, port, _ in
                recordedProbes.withLock { $0.append("\(hostname):\(port)") }
                return NetworkWakePreflightResult(resolvedHost: "100.64.42.7", didReachReady: true)
            },
            connect: { connectHost, connectPort in
                recordedConnectHosts.withLock { $0.append("\(connectHost):\(connectPort)") }
                return connectHost
            }
        )

        XCTAssertEqual(connectedHost, "100.64.42.7")
        XCTAssertEqual(recordedProbes.withLock { $0 }, ["dev-box.tail-demo.ts.net:2222"])
        XCTAssertEqual(recordedConnectHosts.withLock { $0 }, ["100.64.42.7:2222"])

        // Verify TOFU known_hosts storage remains keyed by logical `profile.hostname`, never the resolved IP.
        let backend = InMemoryKeychainBackend()
        let knownHosts = KeychainKnownHostsStore(backend: backend)
        let verifier = TOFUHostKeyVerifier(store: knownHosts) { _ in .trustAndSave }
        try await verifier.verify(
            hostname: "dev-box.tail-demo.ts.net",
            port: 2222,
            algorithm: "ssh-ed25519",
            publicKeyWireData: Data([1, 2, 3, 4])
        )
        XCTAssertNotNil(try knownHosts.loadHostKey(hostname: "dev-box.tail-demo.ts.net", port: 2222))
        XCTAssertNil(try knownHosts.loadHostKey(hostname: "100.64.42.7", port: 2222))

        // Probe timeout / nil IP falls back cleanly to original logical hostname.
        let fallbackHosts = OSAllocatedUnfairLock<[String]>(initialState: [])
        let fallbackResult = try await NetworkWakePreflight.connectWithWakeAndRetry(
            hostname: "dev-box.tail-demo.ts.net",
            port: 2222,
            timeout: .milliseconds(50),
            retryDelay: .zero,
            probe: { _, _, _ in
                NetworkWakePreflightResult(resolvedHost: nil, didReachReady: false)
            },
            connect: { connectHost, _ in
                fallbackHosts.withLock { $0.append(connectHost) }
                return connectHost
            }
        )
        XCTAssertEqual(fallbackResult, "dev-box.tail-demo.ts.net")
        XCTAssertEqual(fallbackHosts.withLock { $0 }, ["dev-box.tail-demo.ts.net"])

        // Single clean retry on transient failure re-runs wake probe and succeeds on attempt 2.
        let probeCalls = OSAllocatedUnfairLock<Int>(initialState: 0)
        let connectAttempts = OSAllocatedUnfairLock<[String]>(initialState: [])
        let retriedResult = try await NetworkWakePreflight.connectWithWakeAndRetry(
            hostname: "dev-box.tail-demo.ts.net",
            port: 2222,
            timeout: .milliseconds(50),
            retryDelay: .milliseconds(10),
            probe: { _, _, _ in
                let call = probeCalls.withLock { count -> Int in
                    count += 1
                    return count
                }
                if call == 1 {
                    return NetworkWakePreflightResult(resolvedHost: nil, didReachReady: false)
                }
                return NetworkWakePreflightResult(resolvedHost: "100.64.42.9", didReachReady: true)
            },
            connect: { connectHost, _ in
                let attempt = connectAttempts.withLock { list -> Int in
                    list.append(connectHost)
                    return list.count
                }
                if attempt == 1 {
                    throw TransientNetworkError()
                }
                return connectHost
            }
        )

        XCTAssertEqual(retriedResult, "100.64.42.9")
        XCTAssertEqual(probeCalls.withLock { $0 }, 2)
        XCTAssertEqual(
            connectAttempts.withLock { $0 },
            ["dev-box.tail-demo.ts.net", "100.64.42.9"]
        )
    }

    func testNetworkWakePreflightDoesNotRetryNonRetryableErrorsOrCancellationAndFormatsIPs() async throws {
        // Non-retryable errors must never trigger a second wake probe or connect attempt.
        let nonRetryableErrors: [Error] = [
            CancellationError(),
            HostKeyVerificationError.untrustedUnknownHost(
                hostname: "dev-box.ts.net",
                port: 22,
                fingerprintSHA256: "SHA256:abc"
            ),
            CitadelSSHError.missingCredential("none"),
            AuthenticationFailed(),
            SSHClientError.allAuthenticationOptionsFailed,
            CitadelError.unauthorized
        ]

        for nonRetryable in nonRetryableErrors {
            XCTAssertFalse(SSHConnectRetryPolicy.isRetryableConnectError(nonRetryable))
            let attempts = OSAllocatedUnfairLock<Int>(initialState: 0)
            do {
                _ = try await NetworkWakePreflight.connectWithWakeAndRetry(
                    hostname: "dev-box.ts.net",
                    port: 22,
                    timeout: .milliseconds(50),
                    retryDelay: .zero,
                    probe: { _, _, _ in
                        NetworkWakePreflightResult(resolvedHost: "100.64.1.10", didReachReady: true)
                    },
                    connect: { _, _ -> String in
                        attempts.withLock { $0 += 1 }
                        throw nonRetryable
                    }
                )
                XCTFail("Expected non-retryable error to be thrown")
            } catch {
                XCTAssertEqual(attempts.withLock { $0 }, 1)
            }
        }

        // Pure IPv4/IPv6 formatting & effectiveConnectHost fallback checks.
        XCTAssertEqual(NetworkWakePreflight.formatIPv4(bytes: Data([100, 64, 1, 42])), "100.64.1.42")
        XCTAssertNil(NetworkWakePreflight.formatIPv4(bytes: Data([100, 64, 1])))

        let tailscaleV6Bytes = Data([
            0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x02
        ])
        XCTAssertEqual(NetworkWakePreflight.formatIPv6(bytes: tailscaleV6Bytes), "fd7a:115c:a1e0::1:2")
        XCTAssertEqual(
            NetworkWakePreflightResult(resolvedHost: "   ", didReachReady: true)
                .effectiveConnectHost(fallbackHostname: "host.ts.net"),
            "host.ts.net"
        )
    }
}
