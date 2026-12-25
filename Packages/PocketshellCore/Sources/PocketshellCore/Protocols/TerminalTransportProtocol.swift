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
/// disconnect state tracking, ordered outbound I/O, and foreground auto-reconnect checks.
@MainActor
@Observable
public final class TerminalSessionController {
    private enum OutboundOperation {
        case send(Data, CheckedContinuation<Void, Error>?)
        case resize(TerminalSize, CheckedContinuation<Void, Error>?)
    }

    public private(set) var state: SessionState = .disconnected
    public private(set) var activeProfile: HostProfile?
    public private(set) var lastTerminalSize: TerminalSize = .defaultSize

    private let transport: any TerminalTransportProtocol
    private let observationTasks = OSAllocatedUnfairLock<
        (state: Task<Void, Never>?, output: Task<Void, Never>?)
    >(initialState: (nil, nil))
    private var outputHandler: (@MainActor (Data) -> Void)?
    private var generation: UInt64 = 0
    private var outboundQueue: [OutboundOperation] = []
    private var outboundDrainTask: Task<Void, Never>?
    private var preConnectResizeTask: Task<Void, Never>?
    private var pendingDisconnectTask: Task<Void, Never>?
    private var pendingDisconnectID: UInt64 = 0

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
        generation &+= 1
        let operationGeneration = generation
        resetOutboundQueue()

        activeProfile = profile
        lastTerminalSize = initialSize
        state = .connecting

        do {
            try await establishSession(
                for: profile,
                requestedSize: initialSize,
                operationGeneration: operationGeneration
            )
        } catch {
            await handleSessionFailure(error, expectedGeneration: operationGeneration)
            throw error
        }
    }

    /// Synchronously enqueues PTY bytes in strict FIFO order for interactive terminal input callbacks.
    public func enqueueSend(_ data: Data) {
        guard !data.isEmpty, state.isConnected else { return }
        outboundQueue.append(.send(data, nil))
        startOutboundDrainIfNeeded()
    }

    /// Synchronously records and enqueues a terminal resize, coalescing consecutive pending resizes.
    public func enqueueResize(to size: TerminalSize) {
        lastTerminalSize = size
        if state == .connecting || state == .reconnecting {
            schedulePreConnectResizeIfNeeded()
            return
        }
        guard state.isConnected else { return }

        if case .resize(_, nil) = outboundQueue.last {
            outboundQueue[outboundQueue.count - 1] = .resize(size, nil)
        } else {
            outboundQueue.append(.resize(size, nil))
        }
        startOutboundDrainIfNeeded()
    }

    public func send(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        try await withCheckedThrowingContinuation { continuation in
            outboundQueue.append(.send(data, continuation))
            startOutboundDrainIfNeeded()
        }
    }

    public func sendText(_ text: String) async throws {
        guard !text.isEmpty else { return }
        try await send(Data(text.utf8))
    }

    public func resize(to size: TerminalSize) async throws {
        lastTerminalSize = size
        if state == .connecting || state == .reconnecting {
            if transport.handlesStartupCommandInternally {
                try? await transport.resize(to: size)
            }
            return
        }
        guard state.isConnected else { return }
        try await withCheckedThrowingContinuation { continuation in
            outboundQueue.append(.resize(size, continuation))
            startOutboundDrainIfNeeded()
        }
    }

    public func disconnect() async {
        generation &+= 1
        resetOutboundQueue()
        activeProfile = nil
        state = .disconnected
        await performTransportDisconnect()
    }

    /// Invoked when the app returns to foreground (`scenePhase == .active`).
    /// Detects dropped or half-open connections and triggers auto-reconnect when enabled on the active profile.
    @discardableResult
    public func handleSceneDidBecomeActive() async -> Bool {
        guard let profile = activeProfile else {
            return false
        }
        guard state != .connecting && state != .reconnecting else {
            return false
        }

        let checkGeneration = generation
        let alive = await transport.isConnectionAlive()
        guard generation == checkGeneration,
              activeProfile?.id == profile.id,
              state != .connecting,
              state != .reconnecting else {
            return false
        }

        if alive && state.isConnected {
            return false
        }

        guard profile.autoReconnect else {
            state = .disconnected
            return false
        }

        generation &+= 1
        let reconnectGeneration = generation
        resetOutboundQueue()
        state = .reconnecting

        let requestedSize = lastTerminalSize
        do {
            try await establishSession(
                for: profile,
                requestedSize: requestedSize,
                operationGeneration: reconnectGeneration
            )
            return state.isConnected
        } catch {
            await handleSessionFailure(error, expectedGeneration: reconnectGeneration)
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
        let validatedFilename = try RemotePathBuilder.validateFilename(filename)
        return try await transport.uploadFile(
            data: data,
            remoteDirectory: profile.remoteUploadDirectory,
            filename: validatedFilename,
            pathRewriteRule: profile.pathRewriteRule,
            onProgress: onProgress
        )
    }

    private func establishSession(
        for profile: HostProfile,
        requestedSize: TerminalSize,
        operationGeneration: UInt64
    ) async throws {
        await waitForPendingDisconnect()
        guard generation == operationGeneration else {
            throw CancellationError()
        }
        try Task.checkCancellation()

        try await transport.connect(to: profile, initialSize: requestedSize)

        guard generation == operationGeneration else {
            if activeProfile == nil {
                await performTransportDisconnect()
            }
            throw CancellationError()
        }

        preConnectResizeTask?.cancel()
        preConnectResizeTask = nil

        if lastTerminalSize != requestedSize {
            try await transport.resize(to: lastTerminalSize)
            guard generation == operationGeneration else {
                if activeProfile == nil {
                    await performTransportDisconnect()
                }
                throw CancellationError()
            }
        }

        try await injectStartupCommandIfNeeded(for: profile)
        guard generation == operationGeneration else {
            if activeProfile == nil {
                await performTransportDisconnect()
            }
            throw CancellationError()
        }

        state = .connected
        await syncDisconnectedOrFailedStateFromTransport(expectedGeneration: operationGeneration)
    }

    private func handleSessionFailure(
        _ error: Error,
        expectedGeneration: UInt64
    ) async {
        guard generation == expectedGeneration else { return }
        await performTransportDisconnect()
        guard generation == expectedGeneration else { return }
        if error is CancellationError {
            state = .disconnected
        } else {
            state = .failed(error.localizedDescription)
        }
    }

    private func performTransportDisconnect() async {
        let previous = pendingDisconnectTask
        pendingDisconnectID &+= 1
        let disconnectID = pendingDisconnectID
        let transport = self.transport
        let task = Task<Void, Never> { @MainActor [weak self] in
            await previous?.value
            await transport.disconnect()
            if let self, self.pendingDisconnectID == disconnectID {
                self.pendingDisconnectTask = nil
            }
        }
        pendingDisconnectTask = task
        await task.value
    }

    private func waitForPendingDisconnect() async {
        while let pending = pendingDisconnectTask {
            await pending.value
        }
    }

    private func syncDisconnectedOrFailedStateFromTransport(expectedGeneration: UInt64) async {
        guard generation == expectedGeneration, state.isConnected else {
            return
        }
        let liveState = await transport.state
        guard generation == expectedGeneration, state.isConnected else {
            return
        }
        switch liveState {
        case .disconnected:
            state = .disconnected
        case .failed(let reason):
            state = .failed(reason)
        case .connecting, .connected, .reconnecting:
            break
        }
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

    private func schedulePreConnectResizeIfNeeded() {
        guard transport.handlesStartupCommandInternally, preConnectResizeTask == nil else {
            return
        }
        let opGeneration = generation
        preConnectResizeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == opGeneration {
                    self.preConnectResizeTask = nil
                }
            }
            var lastForwarded: TerminalSize?
            while self.generation == opGeneration &&
                    (self.state == .connecting || self.state == .reconnecting) {
                let target = self.lastTerminalSize
                if lastForwarded == target {
                    break
                }
                lastForwarded = target
                try? await self.transport.resize(to: target)
            }
        }
    }

    private func startOutboundDrainIfNeeded() {
        guard outboundDrainTask == nil else { return }
        let drainGeneration = generation
        outboundDrainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == drainGeneration {
                    self.outboundDrainTask = nil
                }
            }

            while !self.outboundQueue.isEmpty && self.generation == drainGeneration {
                let operation = self.outboundQueue.removeFirst()
                switch operation {
                case .send(let data, let continuation):
                    do {
                        try await self.transport.send(data)
                        continuation?.resume()
                    } catch {
                        continuation?.resume(throwing: error)
                    }
                case .resize(let size, let continuation):
                    do {
                        try await self.transport.resize(to: size)
                        continuation?.resume()
                    } catch {
                        continuation?.resume(throwing: error)
                    }
                }
            }
        }
    }

    private func resetOutboundQueue() {
        preConnectResizeTask?.cancel()
        preConnectResizeTask = nil
        outboundDrainTask?.cancel()
        outboundDrainTask = nil
        let pending = outboundQueue
        outboundQueue.removeAll()
        for operation in pending {
            switch operation {
            case .send(_, let continuation), .resize(_, let continuation):
                continuation?.resume(throwing: CitadelSSHError.notConnected)
            }
        }
    }

    private func startObservingStreams() {
        let stateStream = transport.stateStream
        let stateTask = Task { @MainActor [weak self] in
            for await _ in stateStream {
                guard let self, self.state.isConnected else {
                    continue
                }
                await self.syncDisconnectedOrFailedStateFromTransport(expectedGeneration: self.generation)
            }
        }

        let outputStream = transport.outputStream
        let outputTask = Task { @MainActor [weak self] in
            for await chunk in outputStream {
                guard let self, self.activeProfile != nil else {
                    continue
                }
                self.outputHandler?(chunk)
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
