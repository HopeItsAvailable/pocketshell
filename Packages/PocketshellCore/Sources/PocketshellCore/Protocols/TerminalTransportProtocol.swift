import Foundation
import Observation
import os

/// Terminal grid dimensions in character cells.
public struct TerminalSize: Equatable, Hashable, Sendable {
    public var cols: Int
    public var rows: Int

    public init(cols: Int, rows: Int) {
        self.cols = max(1, cols)
        self.rows = max(1, rows)
    }

    public static let defaultSize = TerminalSize(cols: 80, rows: 24)
}

/// Progress snapshot reported during SFTP upload streaming.
public struct SFTPUploadProgress: Equatable, Hashable, Sendable {
    public let bytesUploaded: Int64
    public let totalBytes: Int64

    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return 1.0 }
        return min(1.0, max(0.0, Double(bytesUploaded) / Double(totalBytes)))
    }

    public init(bytesUploaded: Int64, totalBytes: Int64) {
        self.bytesUploaded = bytesUploaded
        self.totalBytes = totalBytes
    }
}

/// Result returned when an SFTP file upload finishes.
public struct SFTPUploadResult: Equatable, Hashable, Sendable {
    public let remoteSFTPPath: String
    public let terminalInsertPath: String
    public let escapedTerminalPath: String
    public let bytesUploaded: Int64

    public init(
        remoteSFTPPath: String,
        terminalInsertPath: String,
        escapedTerminalPath: String,
        bytesUploaded: Int64
    ) {
        self.remoteSFTPPath = remoteSFTPPath
        self.terminalInsertPath = terminalInsertPath
        self.escapedTerminalPath = escapedTerminalPath
        self.bytesUploaded = bytesUploaded
    }
}

/// SFTP upload capability exposed over an active SSH transport.
public protocol SFTPUploadServiceProtocol: Sendable {
    func uploadFile(
        data: Data,
        remoteDirectory: String,
        filename: String,
        pathRewriteRule: PathRewriteRule?,
        onProgress: (@Sendable (SFTPUploadProgress) -> Void)?
    ) async throws -> SFTPUploadResult
}

/// Asynchronous SSH PTY + SFTP transport abstraction.
public protocol TerminalTransportProtocol: SFTPUploadServiceProtocol, Sendable {
    /// Whether this transport injects `profile.startupCommand` internally when opening the PTY.
    var handlesStartupCommandInternally: Bool { get }

    var state: SessionState { get async }
    var stateStream: AsyncStream<SessionState> { get }
    var outputStream: AsyncStream<Data> { get }

    func connect(to profile: HostProfile, initialSize: TerminalSize) async throws
    func send(_ data: Data) async throws
    func resize(to size: TerminalSize) async throws
    func disconnect() async
    func isConnectionAlive() async -> Bool
}

public extension TerminalTransportProtocol {
    var handlesStartupCommandInternally: Bool { false }
}

/// Main-actor session coordinator driving connect, startup command injection,
/// disconnect state tracking, and foreground auto-reconnect checks.
@MainActor
@Observable
public final class TerminalSessionController {
    public private(set) var state: SessionState = .disconnected
    public private(set) var activeProfile: HostProfile?
    public private(set) var lastTerminalSize: TerminalSize = .defaultSize

    private let transport: any TerminalTransportProtocol
    private let observationTasks = OSAllocatedUnfairLock<
        (state: Task<Void, Never>?, output: Task<Void, Never>?)
    >(initialState: (nil, nil))
    private var outputHandler: (@MainActor (Data) -> Void)?

    public init(
        transport: any TerminalTransportProtocol,
        onOutput: (@MainActor (Data) -> Void)? = nil
    ) {
        self.transport = transport
        self.outputHandler = onOutput
        startObservingStreams()
    }

    deinit {
        observationTasks.withLock { tasks in
            tasks.state?.cancel()
            tasks.output?.cancel()
            tasks.state = nil
            tasks.output = nil
        }
    }

    public func setOutputHandler(_ handler: (@MainActor (Data) -> Void)?) {
        self.outputHandler = handler
    }

    public func connect(
        to profile: HostProfile,
        initialSize: TerminalSize = .defaultSize
    ) async throws {
        activeProfile = profile
        lastTerminalSize = initialSize
        state = .connecting

        do {
            try await transport.connect(to: profile, initialSize: initialSize)
            state = .connected
            try await injectStartupCommandIfNeeded(for: profile)
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    public func send(_ data: Data) async throws {
        try await transport.send(data)
    }

    public func sendText(_ text: String) async throws {
        guard !text.isEmpty else { return }
        try await transport.send(Data(text.utf8))
    }

    public func resize(to size: TerminalSize) async throws {
        lastTerminalSize = size
        guard state.isConnected else { return }
        try await transport.resize(to: size)
    }

    public func disconnect() async {
        await transport.disconnect()
        state = .disconnected
    }

    /// Invoked when the app returns to foreground (`scenePhase == .active`).
    /// Detects dropped connections and triggers auto-reconnect when enabled on the active profile.
    @discardableResult
    public func handleSceneDidBecomeActive() async -> Bool {
        guard let profile = activeProfile else {
            return false
        }

        let alive = await transport.isConnectionAlive()
        if alive && state.isConnected {
            return false
        }

        guard profile.autoReconnect else {
            state = .disconnected
            return false
        }

        state = .reconnecting
        do {
            try await transport.connect(to: profile, initialSize: lastTerminalSize)
            state = .connected
            try await injectStartupCommandIfNeeded(for: profile)
            return true
        } catch {
            state = .failed(error.localizedDescription)
            return false
        }
    }

    public func uploadFile(
        data: Data,
        filename: String,
        onProgress: (@Sendable (SFTPUploadProgress) -> Void)? = nil
    ) async throws -> SFTPUploadResult {
        guard let profile = activeProfile else {
            throw CitadelSSHError.notConnected
        }
        return try await transport.uploadFile(
            data: data,
            remoteDirectory: profile.remoteUploadDirectory,
            filename: filename,
            pathRewriteRule: profile.pathRewriteRule,
            onProgress: onProgress
        )
    }

    private func injectStartupCommandIfNeeded(for profile: HostProfile) async throws {
        guard !transport.handlesStartupCommandInternally else {
            return
        }
        guard let rawCommand = profile.startupCommand else {
            return
        }
        let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
            return
        }
        try await transport.send(Data((command + "\r").utf8))
    }

    private func startObservingStreams() {
        let stateStream = transport.stateStream
        let transportRef = self.transport
        let stateTask = Task { @MainActor [weak self] in
            for await newState in stateStream {
                if case .disconnected = newState, await transportRef.isConnectionAlive() {
                    continue
                }
                self?.state = newState
            }
        }

        let outputStream = transport.outputStream
        let outputTask = Task { @MainActor [weak self] in
            for await chunk in outputStream {
                self?.outputHandler?(chunk)
            }
        }

        observationTasks.withLock { tasks in
            tasks.state?.cancel()
            tasks.output?.cancel()
            tasks.state = stateTask
            tasks.output = outputTask
        }
    }
}
