import Foundation
import os
import PocketshellCore
import XCTest

private final class MockTerminalTransport: TerminalTransportProtocol {
    private struct Storage: Sendable {
        var state: SessionState = .disconnected
        var alive: Bool = false
        var connectCount: Int = 0
        var disconnectCount: Int = 0
        var sentPayloads: [Data] = []
        var resizedSizes: [TerminalSize] = []
        var connectedProfiles: [HostProfile] = []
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
        storage.withLock { s in
            s.connectCount += 1
            s.connectedProfiles.append(profile)
            s.state = .connected
            s.alive = true
        }
        stateContinuation.yield(.connected)
    }

    func send(_ data: Data) async throws {
        storage.withLock { s in
            s.sentPayloads.append(data)
        }
    }

    func resize(to size: TerminalSize) async throws {
        storage.withLock { s in
            s.resizedSizes.append(size)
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
        storage.withLock { $0.alive }
    }

    func uploadFile(
        data: Data,
        remoteDirectory: String,
        filename: String,
        pathRewriteRule: PathRewriteRule?,
        onProgress: (@Sendable (SFTPUploadProgress) -> Void)?
    ) async throws -> SFTPUploadResult {
        let remotePath = RemotePathBuilder.join(directory: remoteDirectory, filename: filename)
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

    var connectCount: Int { storage.withLock { $0.connectCount } }
    var disconnectCount: Int { storage.withLock { $0.disconnectCount } }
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

    func testDisconnectTransitionsStateToDisconnected() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        let profile = HostProfile.macbook20Preset()

        try await controller.connect(to: profile)
        XCTAssertEqual(controller.state, .connected)
        XCTAssertTrue(transport.sentStrings.isEmpty)

        await controller.disconnect()
        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertEqual(transport.disconnectCount, 1)
    }

    func testForegroundReturnTriggersAutoReconnectWhenDropped() async throws {
        let transport = MockTerminalTransport()
        let controller = TerminalSessionController(transport: transport)
        var profile = HostProfile.windows20WSL2Preset()
        profile.autoReconnect = true

        try await controller.connect(to: profile)
        XCTAssertEqual(transport.connectCount, 1)

        // While alive, foreground return does not trigger a redundant reconnect.
        let reconnectedWhileAlive = await controller.handleSceneDidBecomeActive()
        XCTAssertFalse(reconnectedWhileAlive)
        XCTAssertEqual(transport.connectCount, 1)

        // Simulate background socket drop.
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
}
