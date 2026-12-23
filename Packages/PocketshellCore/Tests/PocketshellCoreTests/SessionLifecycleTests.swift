import Foundation
import os
import PocketshellCore
import XCTest

private final class MockTerminalTransport: TerminalTransportProtocol {
    private struct Storage: Sendable {
        var state: SessionState = .disconnected
        var alive: Bool = false
        var livenessProbeOverride: Bool?
        var connectCount: Int = 0
        var disconnectCount: Int = 0
        var sentPayloads: [Data] = []
        var resizedSizes: [TerminalSize] = []
        var eventLog: [String] = []
        var connectedProfiles: [HostProfile] = []
        var connectGate: CheckedContinuation<Void, Error>?
        var connectGateWaiter: CheckedContinuation<Void, Never>?
        var suspendNextConnect: Bool = false
        var pendingConnectResume: Bool = false
        var sendDelayNanoseconds: UInt64 = 0
        var failNextSend: Bool = false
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

    var state: SessionState {
        get async {
            storage.withLock { $0.state }
        }
    }

    func connect(to profile: HostProfile, initialSize: TerminalSize) async throws {
        let shouldSuspend = storage.withLock { s -> Bool in
            s.connectCount += 1
            s.connectedProfiles.append(profile)
            s.state = .connecting
            let suspend = s.suspendNextConnect
            s.suspendNextConnect = false
            return suspend
        }
        stateContinuation.yield(.connecting)

        if shouldSuspend {
            try await withCheckedThrowingContinuation { continuation in
                let (shouldResumeImmediately, waiter) = storage.withLock { s -> (Bool, CheckedContinuation<Void, Never>?) in
                    let w = s.connectGateWaiter
                    s.connectGateWaiter = nil
                    if s.pendingConnectResume {
                        s.pendingConnectResume = false
                        return (true, w)
                    }
                    s.connectGate = continuation
                    return (false, w)
                }
                waiter?.resume()
                if shouldResumeImmediately {
                    continuation.resume()
                }
            }
        }

        storage.withLock { s in
            s.state = .connected
            s.alive = true
            s.livenessProbeOverride = nil
        }
        stateContinuation.yield(.connected)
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
        storage.withLock { s in
            s.resizedSizes.append(size)
            s.eventLog.append("resize:\(size.cols)x\(size.rows)")
        }
    }

    func disconnect() async {
        storage.withLock { s in
            s.disconnectCount += 1
            s.alive = false
            s.state = .disconnected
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

    func setSuspendNextConnect(_ suspend: Bool) {
        storage.withLock { s in
            s.suspendNextConnect = suspend
            s.pendingConnectResume = false
        }
    }

    func waitUntilConnectSuspended() async {
        await withCheckedContinuation { continuation in
            let alreadySuspended = storage.withLock { s -> Bool in
                if s.connectGate != nil {
                    return true
                }
                s.connectGateWaiter = continuation
                return false
            }
            if alreadySuspended {
                continuation.resume()
            }
        }
    }

    func resumeSuspendedConnect() {
        let cont = storage.withLock { s -> CheckedContinuation<Void, Error>? in
            if let c = s.connectGate {
                s.connectGate = nil
                return c
            }
            s.pendingConnectResume = true
            return nil
        }
        cont?.resume()
    }

    func setSendDelay(milliseconds: UInt64) {
        storage.withLock { $0.sendDelayNanoseconds = milliseconds * 1_000_000 }
    }

    func setFailNextSend(_ fail: Bool) {
        storage.withLock { $0.failNextSend = fail }
    }

    var connectCount: Int { storage.withLock { $0.connectCount } }
    var disconnectCount: Int { storage.withLock { $0.disconnectCount } }
    var resizedSizes: [TerminalSize] { storage.withLock { $0.resizedSizes } }
    var eventLog: [String] { storage.withLock { $0.eventLog } }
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
        let profile = HostProfile.windows20WSL2Preset()

        try await controller.connect(to: profile, initialSize: TerminalSize(cols: 100, rows: 32))

        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(transport.connectCount, 1)
        XCTAssertEqual(transport.sentStrings, ["fm\r"])
    }

    func testDisconnectTransitionsStateToDisconnectedAndClearsActiveProfile() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.macbook20Preset()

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
        var profile = HostProfile.windows20WSL2Preset()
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
        XCTAssertEqual(transport.sentStrings, ["fm\r", "fm\r"])
    }

    func testForegroundReturnDoesNotReconnectWhenAutoReconnectDisabled() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        var profile = HostProfile.macbook20Preset()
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
        let profile = HostProfile.windows20WSL2Preset()

        let connectTask = Task {
            try await controller.connect(to: profile, initialSize: .defaultSize)
        }

        await transport.waitUntilConnectSuspended()

        controller.enqueueResize(to: TerminalSize(cols: 46, rows: 35))
        transport.resumeSuspendedConnect()
        try await connectTask.value

        XCTAssertEqual(controller.state, .connected)
        XCTAssertEqual(controller.lastTerminalSize, TerminalSize(cols: 46, rows: 35))
        XCTAssertEqual(transport.eventLog, ["resize:46x35", "send:fm\r"])
    }

    func testForegroundBounceDuringConnectingDoesNotDuplicateHandshake() async throws {
        let transport = MockTerminalTransport()
        transport.setSuspendNextConnect(true)
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.windows20WSL2Preset()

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
        let profile = HostProfile.macbook20Preset()

        try await controller.connect(to: profile)
        XCTAssertEqual(controller.state, .connected)

        // Queued failure from an older drop while transport is currently connected
        transport.yieldStaleStateEvent(.failed("stale connection reset"))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(controller.state, .connected)

        // If startup command fails, queued .connected from stream must not overwrite .failed
        let wslProfile = HostProfile.windows20WSL2Preset()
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
        let profile = HostProfile.macbook20Preset()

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
        var profile = HostProfile.windows20WSL2Preset()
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
        XCTAssertEqual(transport.sentStrings, ["fm\r", "fm\r"])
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
        try await controller.connect(to: HostProfile.windows20WSL2Preset())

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
            username: "cisco",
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
}
