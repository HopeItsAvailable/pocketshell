@preconcurrency import Citadel
import CryptoKit
import Foundation
import NIOCore
@preconcurrency import NIOSSH
import os

/// Errors raised by `CitadelSSHClient` during SSH connection, PTY I/O, or SFTP uploads.
public enum CitadelSSHError: Error, LocalizedError, Sendable {
    case notConnected
    case ptyNotReady
    case missingCredential(String)
    case unsupportedPrivateKey(String)
    case invalidRemotePath(String)
    case sftpUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "No active SSH connection."
        case .ptyNotReady:
            return "SSH PTY channel is not ready."
        case .missingCredential(let detail):
            return "Missing SSH credential: \(detail)"
        case .unsupportedPrivateKey(let detail):
            return "Unsupported SSH private key: \(detail)"
        case .invalidRemotePath(let path):
            return "Invalid remote SFTP path: \(path)"
        case .sftpUnavailable(let detail):
            return "SFTP upload failed: \(detail)"
        }
    }
}

/// Pure helper for building SFTP remote paths and `mkdir -p` ancestor directory lists.
public enum RemotePathBuilder {
    /// Joins a remote directory and filename using `/` while preserving Windows drive prefixes (`C:/...`).
    public static func join(directory: String, filename: String) -> String {
        let normalizedDir = directory
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFile = filename
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard !normalizedDir.isEmpty else {
            return cleanFile
        }
        if normalizedDir == "/" {
            return "/\(cleanFile)"
        }

        var trimmedDir = normalizedDir
        while trimmedDir.count > 1 && trimmedDir.hasSuffix("/") {
            trimmedDir.removeLast()
        }
        return "\(trimmedDir)/\(cleanFile)"
    }

    /// Expands a leading `~` or `~/` against the remote SFTP home directory resolved via `realpath(".")`.
    public static func expandTilde(_ directory: String, homeDirectory: String) -> String {
        let normalizedHome = homeDirectory.replacingOccurrences(of: "\\", with: "/")
        var trimmedHome = normalizedHome
        while trimmedHome.count > 1 && trimmedHome.hasSuffix("/") {
            trimmedHome.removeLast()
        }

        let trimmed = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" {
            return trimmedHome
        }
        if trimmed.hasPrefix("~/") {
            return "\(trimmedHome)/\(trimmed.dropFirst(2))"
        }
        return trimmed.replacingOccurrences(of: "\\", with: "/")
    }

    /// Computes ordered ancestor directories for `mkdir -p` behavior, supporting both POSIX
    /// (`/home/cisco/.term-uploads`) and Windows OpenSSH (`C:/Users/HaMik/.term-uploads`) paths.
    public static func ancestorDirectories(for directory: String) -> [String] {
        let normalized = directory
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty, normalized != "/" else {
            return []
        }

        var trimmed = normalized
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        // Check for Windows drive prefix such as "C:/Users/HaMik/.term-uploads"
        let chars = Array(trimmed)
        if chars.count >= 2 && chars[0].isLetter && chars[0].isASCII && chars[1] == ":" {
            let drivePrefix = String(chars[0...1])
            let remainder = String(trimmed.dropFirst(2))
            let components = remainder.split(separator: "/", omittingEmptySubsequences: true)
            var current = drivePrefix
            var ancestors: [String] = []
            for component in components {
                current += "/\(component)"
                ancestors.append(current)
            }
            return ancestors
        }

        let isAbsolute = trimmed.hasPrefix("/")
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        var current = ""
        var ancestors: [String] = []
        for component in components {
            if isAbsolute {
                current += "/\(component)"
            } else {
                current = current.isEmpty ? String(component) : "\(current)/\(component)"
            }
            ancestors.append(current)
        }
        return ancestors
    }
}

/// Sendable credential snapshot used to construct `Citadel.SSHAuthenticationMethod` inside `@Sendable` closures.
private enum ResolvedSSHCredential: Sendable {
    case password(username: String, password: String)
    case ed25519Raw(username: String, rawRepresentation: Data)
    case openSSHEd25519(username: String, keyString: String, decryptionKey: Data?)
    case openSSHRSA(username: String, keyString: String, decryptionKey: Data?)
    case pemP256(username: String, pem: String)
    case pemP384(username: String, pem: String)
    case pemP521(username: String, pem: String)

    func makeAuthenticationMethod() throws -> SSHAuthenticationMethod {
        switch self {
        case .password(let username, let password):
            return .passwordBased(username: username, password: password)

        case .ed25519Raw(let username, let rawRepresentation):
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation)
            return .ed25519(username: username, privateKey: key)

        case .openSSHEd25519(let username, let keyString, let decryptionKey):
            let key = try Curve25519.Signing.PrivateKey(
                sshEd25519: keyString,
                decryptionKey: decryptionKey
            )
            return .ed25519(username: username, privateKey: key)

        case .openSSHRSA(let username, let keyString, let decryptionKey):
            let key = try Insecure.RSA.PrivateKey(
                sshRsa: keyString,
                decryptionKey: decryptionKey
            )
            return .rsa(username: username, privateKey: key)

        case .pemP256(let username, let pem):
            let key = try P256.Signing.PrivateKey(pemRepresentation: pem)
            return .p256(username: username, privateKey: key)

        case .pemP384(let username, let pem):
            let key = try P384.Signing.PrivateKey(pemRepresentation: pem)
            return .p384(username: username, privateKey: key)

        case .pemP521(let username, let pem):
            let key = try P521.Signing.PrivateKey(pemRepresentation: pem)
            return .p521(username: username, privateKey: key)
        }
    }
}

/// Box isolating Citadel's pre-Swift-6 `SSHClient` reference across async tasks.
private final class SSHClientBox: @unchecked Sendable {
    let client: SSHClient
    init(_ client: SSHClient) {
        self.client = client
    }
}

/// Box isolating Citadel's `TTYStdinWriter` value across async tasks.
private struct TTYStdinWriterBox: @unchecked Sendable {
    let writer: TTYStdinWriter
    init(_ writer: TTYStdinWriter) {
        self.writer = writer
    }
}

/// Pure-Swift SwiftNIO SSH2 PTY + SFTP transport backed by `Citadel`.
public final class CitadelSSHClient: TerminalTransportProtocol {
    public static let defaultKeepaliveInterval: Duration = .seconds(15)
    fileprivate static let sftpUploadChunkSize = 32_000

    public var handlesStartupCommandInternally: Bool { true }

    public let stateStream: AsyncStream<SessionState>
    public let outputStream: AsyncStream<Data>

    private let stateContinuation: AsyncStream<SessionState>.Continuation
    private let outputContinuation: AsyncStream<Data>.Continuation

    private let hostStore: any HostStoreProtocol
    private let hostKeyValidator: SSHHostKeyValidator
    private let keepaliveInterval: Duration
    private let internalState: InternalState

    public init(
        hostStore: any HostStoreProtocol = KeychainHostStore(),
        hostKeyValidator: SSHHostKeyValidator = .acceptAnything(),
        keepaliveInterval: Duration = CitadelSSHClient.defaultKeepaliveInterval
    ) {
        self.hostStore = hostStore
        self.hostKeyValidator = hostKeyValidator
        self.keepaliveInterval = keepaliveInterval

        let statePair = AsyncStream.makeStream(
            of: SessionState.self,
            bufferingPolicy: .bufferingNewest(16)
        )
        self.stateStream = statePair.stream
        self.stateContinuation = statePair.continuation

        let outputPair = AsyncStream.makeStream(
            of: Data.self,
            bufferingPolicy: .unbounded
        )
        self.outputStream = outputPair.stream
        self.outputContinuation = outputPair.continuation

        self.internalState = InternalState(
            stateContinuation: statePair.continuation,
            outputContinuation: outputPair.continuation
        )
    }

    deinit {
        stateContinuation.finish()
        outputContinuation.finish()
    }

    public var state: SessionState {
        get async {
            await internalState.currentState
        }
    }

    public func isConnectionAlive() async -> Bool {
        await internalState.isConnectionAlive()
    }

    public func connect(to profile: HostProfile, initialSize: TerminalSize) async throws {
        let credential = try resolveCredential(for: profile)
        // Validate credential parsing up front before opening TCP socket
        _ = try credential.makeAuthenticationMethod()

        try await internalState.connect(
            profile: profile,
            credential: credential,
            hostKeyValidator: hostKeyValidator,
            initialSize: initialSize,
            keepaliveInterval: keepaliveInterval
        )
    }

    public func send(_ data: Data) async throws {
        try await internalState.send(data)
    }

    public func resize(to size: TerminalSize) async throws {
        try await internalState.resize(to: size)
    }

    public func disconnect() async {
        await internalState.disconnect()
    }

    public func uploadFile(
        data: Data,
        remoteDirectory: String,
        filename: String,
        pathRewriteRule: PathRewriteRule?,
        onProgress: (@Sendable (SFTPUploadProgress) -> Void)?
    ) async throws -> SFTPUploadResult {
        try await internalState.uploadFile(
            data: data,
            remoteDirectory: remoteDirectory,
            filename: filename,
            pathRewriteRule: pathRewriteRule,
            onProgress: onProgress
        )
    }

    // MARK: - Credential Resolution

    private func resolveCredential(for profile: HostProfile) throws -> ResolvedSSHCredential {
        switch profile.authMethod {
        case .password(let secretID):
            guard let password = try hostStore.loadPassword(secretID: secretID) else {
                throw CitadelSSHError.missingCredential("No password stored for '\(secretID)'.")
            }
            return .password(username: profile.username, password: password)

        case .generatedEd25519(let keyID):
            guard let material = try hostStore.loadPrivateKeyMaterial(keyID: keyID) else {
                throw CitadelSSHError.missingCredential("No generated Ed25519 key stored for '\(keyID)'.")
            }
            if material.count == 32 {
                return .ed25519Raw(username: profile.username, rawRepresentation: material)
            }
            if let keyString = String(data: material, encoding: .utf8) {
                return .openSSHEd25519(
                    username: profile.username,
                    keyString: keyString,
                    decryptionKey: nil
                )
            }
            throw CitadelSSHError.unsupportedPrivateKey("Unrecognized generated key material for '\(keyID)'.")

        case .importedPrivateKey(let keyID):
            guard let material = try hostStore.loadPrivateKeyMaterial(keyID: keyID),
                  let keyString = String(data: material, encoding: .utf8) else {
                throw CitadelSSHError.missingCredential("No imported private key stored for '\(keyID)'.")
            }
            let passphrase = try hostStore.loadPrivateKeyPassphrase(keyID: keyID)
            let decryptionData = passphrase.flatMap { $0.isEmpty ? nil : Data($0.utf8) }
            let validated = try PrivateKeyParser.validate(keyString, passphrase: passphrase)

            switch validated.format {
            case .openSSHEd25519:
                return .openSSHEd25519(
                    username: profile.username,
                    keyString: validated.normalized,
                    decryptionKey: decryptionData
                )
            case .openSSHRSA:
                return .openSSHRSA(
                    username: profile.username,
                    keyString: validated.normalized,
                    decryptionKey: decryptionData
                )
            case .pemPKCS8Ed25519:
                let key = try PrivateKeyParser.extractPKCS8Ed25519Key(fromPEM: validated.normalized)
                return .ed25519Raw(
                    username: profile.username,
                    rawRepresentation: key.rawRepresentation
                )
            case .pemECDSA:
                if (try? P256.Signing.PrivateKey(pemRepresentation: validated.normalized)) != nil {
                    return .pemP256(username: profile.username, pem: validated.normalized)
                }
                if (try? P384.Signing.PrivateKey(pemRepresentation: validated.normalized)) != nil {
                    return .pemP384(username: profile.username, pem: validated.normalized)
                }
                if (try? P521.Signing.PrivateKey(pemRepresentation: validated.normalized)) != nil {
                    return .pemP521(username: profile.username, pem: validated.normalized)
                }
                throw CitadelSSHError.unsupportedPrivateKey("Unsupported ECDSA curve.")
            case .openSSHECDSA, .pemRSA:
                throw CitadelSSHError.unsupportedPrivateKey(
                    "Key format '\(validated.format.rawValue)' requires conversion to OpenSSH Ed25519/RSA or PEM ECDSA for Citadel authentication."
                )
            }
        }
    }
}

// MARK: - Internal Concurrency-Isolated Session Actor

private actor InternalState {
    private(set) var currentState: SessionState = .disconnected
    private var clientBox: SSHClientBox?
    private var stdinWriterBox: TTYStdinWriterBox?
    private var activeProfile: HostProfile?
    private var currentSize: TerminalSize = .defaultSize
    private var ptyTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var isUserInitiatedDisconnect = false

    private let stateContinuation: AsyncStream<SessionState>.Continuation
    private let outputContinuation: AsyncStream<Data>.Continuation

    init(
        stateContinuation: AsyncStream<SessionState>.Continuation,
        outputContinuation: AsyncStream<Data>.Continuation
    ) {
        self.stateContinuation = stateContinuation
        self.outputContinuation = outputContinuation
    }

    func setState(_ newState: SessionState) {
        currentState = newState
        stateContinuation.yield(newState)
    }

    func isConnectionAlive() -> Bool {
        guard let clientBox else { return false }
        return clientBox.client.isConnected && stdinWriterBox != nil && currentState.isConnected
    }

    func connect(
        profile: HostProfile,
        credential: ResolvedSSHCredential,
        hostKeyValidator: SSHHostKeyValidator,
        initialSize: TerminalSize,
        keepaliveInterval: Duration
    ) async throws {
        await disconnect()
        isUserInitiatedDisconnect = false
        setState(.connecting)

        var settings = SSHClientSettings(
            host: profile.hostname,
            port: profile.port,
            authenticationMethod: {
                (try? credential.makeAuthenticationMethod())
                    ?? .passwordBased(username: profile.username, password: "")
            },
            hostKeyValidator: hostKeyValidator
        )
        settings.algorithms = .all
        settings.connectTimeout = .seconds(20)

        let connectedBox: SSHClientBox
        do {
            let sshClient = try await SSHClient.connect(to: settings)
            connectedBox = SSHClientBox(sshClient)
        } catch {
            setState(.failed(error.localizedDescription))
            throw error
        }

        connectedBox.client.onDisconnect { [weak self] in
            Task {
                await self?.handleTransportDisconnect()
            }
        }

        self.clientBox = connectedBox
        self.activeProfile = profile
        self.currentSize = initialSize

        do {
            try await startPTYAndWaitUntilReady(
                clientBox: connectedBox,
                profile: profile,
                initialSize: initialSize,
                keepaliveInterval: keepaliveInterval
            )
        } catch {
            await disconnect()
            setState(.failed(error.localizedDescription))
            throw error
        }
    }

    private func startPTYAndWaitUntilReady(
        clientBox: SSHClientBox,
        profile: HostProfile,
        initialSize: TerminalSize,
        keepaliveInterval: Duration
    ) async throws {
        let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: "xterm-256color",
            terminalCharacterWidth: initialSize.cols,
            terminalRowHeight: initialSize.rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])
        )

        let startupCommand = profile.startupCommand?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        try await withCheckedThrowingContinuation { (readyContinuation: CheckedContinuation<Void, Error>) in
            let resumedFlag = OSAllocatedUnfairLock(initialState: false)
            let completeReady: @Sendable (Result<Void, Error>) -> Void = { result in
                let shouldResume = resumedFlag.withLock { alreadyResumed -> Bool in
                    if alreadyResumed { return false }
                    alreadyResumed = true
                    return true
                }
                guard shouldResume else { return }
                readyContinuation.resume(with: result)
            }

            self.ptyTask = Task { [weak self] in
                guard let self else {
                    completeReady(.failure(CitadelSSHError.notConnected))
                    return
                }
                do {
                    try await clientBox.client.withPTY(ptyRequest) { inbound, outbound in
                        await self.markPTYReady(
                            outboundBox: TTYStdinWriterBox(outbound),
                            keepaliveInterval: keepaliveInterval
                        )
                        completeReady(.success(()))

                        if let startupCommand, !startupCommand.isEmpty {
                            try await outbound.write(ByteBuffer(string: startupCommand + "\r"))
                        }

                        for try await output in inbound {
                            switch output {
                            case .stdout(let buffer), .stderr(let buffer):
                                let bytes = Data(buffer.readableBytesView)
                                if !bytes.isEmpty {
                                    self.outputContinuation.yield(bytes)
                                }
                            }
                        }
                    }

                    completeReady(.success(()))
                    await self.handlePTYEnded(error: nil)
                } catch {
                    completeReady(.failure(error))
                    await self.handlePTYEnded(error: error)
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        guard let writerBox = stdinWriterBox else {
            throw CitadelSSHError.ptyNotReady
        }
        try await writerBox.writer.write(ByteBuffer(bytes: data))
    }

    func resize(to size: TerminalSize) async throws {
        currentSize = size
        guard let writerBox = stdinWriterBox else { return }
        try await writerBox.writer.changeSize(
            cols: size.cols,
            rows: size.rows,
            pixelWidth: 0,
            pixelHeight: 0
        )
    }

    func disconnect() async {
        isUserInitiatedDisconnect = true
        keepaliveTask?.cancel()
        keepaliveTask = nil
        ptyTask?.cancel()
        ptyTask = nil
        stdinWriterBox = nil

        if let existingBox = clientBox {
            clientBox = nil
            try? await existingBox.client.close()
        }

        if currentState != .disconnected {
            setState(.disconnected)
        }
    }

    func uploadFile(
        data: Data,
        remoteDirectory: String,
        filename: String,
        pathRewriteRule: PathRewriteRule?,
        onProgress: (@Sendable (SFTPUploadProgress) -> Void)?
    ) async throws -> SFTPUploadResult {
        guard let clientBox, clientBox.client.isConnected else {
            throw CitadelSSHError.notConnected
        }

        let sanitizedFilename = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitizedFilename.isEmpty else {
            throw CitadelSSHError.invalidRemotePath(filename)
        }

        let totalBytes = Int64(data.count)
        let chunkSize = CitadelSSHClient.sftpUploadChunkSize

        do {
            let remoteFilePath: String = try await clientBox.client.withSFTP { sftp in
                let resolvedDirectory: String
                if remoteDirectory.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("~") {
                    let home = try await sftp.getRealPath(atPath: ".")
                    resolvedDirectory = RemotePathBuilder.expandTilde(remoteDirectory, homeDirectory: home)
                } else {
                    resolvedDirectory = remoteDirectory.replacingOccurrences(of: "\\", with: "/")
                }

                // Ensure all parent directories exist (`mkdir -p` equivalent)
                let ancestors = RemotePathBuilder.ancestorDirectories(for: resolvedDirectory)
                for dir in ancestors {
                    let exists = (try? await sftp.getAttributes(at: dir)) != nil
                    if !exists {
                        try? await sftp.createDirectory(atPath: dir)
                    }
                }

                let targetPath = RemotePathBuilder.join(
                    directory: resolvedDirectory,
                    filename: sanitizedFilename
                )

                let file = try await sftp.openFile(
                    filePath: targetPath,
                    flags: [.write, .create, .truncate]
                )

                do {
                    if data.isEmpty {
                        onProgress?(SFTPUploadProgress(bytesUploaded: 0, totalBytes: 0))
                    } else {
                        var offset = 0
                        while offset < data.count {
                            let end = min(offset + chunkSize, data.count)
                            let slice = data[offset..<end]
                            try await file.write(ByteBuffer(bytes: slice), at: UInt64(offset))
                            offset = end
                            onProgress?(
                                SFTPUploadProgress(
                                    bytesUploaded: Int64(offset),
                                    totalBytes: totalBytes
                                )
                            )
                        }
                    }
                    try await file.close()
                } catch {
                    try? await file.close()
                    throw error
                }

                return targetPath
            }

            let terminalInsertPath = pathRewriteRule?.rewrite(remoteFilePath) ?? remoteFilePath
            let escapedTerminalPath = POSIXShellEscaper.escape(terminalInsertPath, trailingSpace: true)

            return SFTPUploadResult(
                remoteSFTPPath: remoteFilePath,
                terminalInsertPath: terminalInsertPath,
                escapedTerminalPath: escapedTerminalPath,
                bytesUploaded: totalBytes
            )
        } catch let error as CitadelSSHError {
            throw error
        } catch {
            throw CitadelSSHError.sftpUnavailable(error.localizedDescription)
        }
    }

    func handleTransportDisconnect() {
        guard !isUserInitiatedDisconnect else { return }
        keepaliveTask?.cancel()
        keepaliveTask = nil
        stdinWriterBox = nil
        if currentState != .disconnected {
            setState(.disconnected)
        }
    }

    private func markPTYReady(outboundBox: TTYStdinWriterBox, keepaliveInterval: Duration) {
        self.stdinWriterBox = outboundBox
        self.setState(.connected)
        startKeepaliveLoop(interval: keepaliveInterval)
    }

    private func startKeepaliveLoop(interval: Duration) {
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard let self else { return }
                let stillAlive = await self.sendKeepalivePulse()
                if !stillAlive {
                    return
                }
            }
        }
    }

    private func sendKeepalivePulse() async -> Bool {
        guard let clientBox, clientBox.client.isConnected, let writerBox = stdinWriterBox else {
            handleTransportDisconnect()
            return false
        }
        do {
            try await writerBox.writer.write(ByteBuffer())
            return true
        } catch {
            handleTransportDisconnect()
            return false
        }
    }

    private func handlePTYEnded(error: Error?) {
        keepaliveTask?.cancel()
        keepaliveTask = nil
        stdinWriterBox = nil

        if isUserInitiatedDisconnect {
            if currentState != .disconnected {
                setState(.disconnected)
            }
            return
        }

        if let error, !(error is CancellationError) {
            setState(.failed(error.localizedDescription))
        } else if currentState != .disconnected {
            setState(.disconnected)
        }
    }
}
