@preconcurrency import Citadel
import CryptoKit
import Foundation
#if canImport(Network)
import Network
#endif
import NIOCore
@preconcurrency import NIOSSH
import os

/// Errors raised by `CitadelSSHClient` during SSH connection, PTY I/O, or SFTP uploads.
public enum CitadelSSHError: Error, Equatable, LocalizedError, Sendable {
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

/// Pure helper for validating and building SFTP remote paths and `mkdir -p` ancestor directory lists.
public enum RemotePathBuilder {
    /// Validates a single SFTP upload filename, rejecting path separators, `.`/`..`, NUL, and control characters.
    public static func validateFilename(_ filename: String) throws -> String {
        guard !containsControlCharacters(filename) else {
            throw CitadelSSHError.invalidRemotePath(filename)
        }
        let trimmed = filename.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\\") else {
            throw CitadelSSHError.invalidRemotePath(filename)
        }
        return trimmed
    }

    /// Validates an SFTP target directory path against control characters and emptiness.
    public static func validateDirectory(_ directory: String) throws -> String {
        guard !containsControlCharacters(directory) else {
            throw CitadelSSHError.invalidRemotePath(directory)
        }
        let trimmed = directory.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !trimmed.isEmpty else {
            throw CitadelSSHError.invalidRemotePath(directory)
        }
        return trimmed
    }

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

        var trimmedDir = normalizedDir
        while trimmedDir.count > 1 && trimmedDir.hasSuffix("/") {
            trimmedDir.removeLast()
        }

        if trimmedDir == "/" {
            return cleanFile.isEmpty ? "/" : "/\(cleanFile)"
        }
        if cleanFile.isEmpty {
            return trimmedDir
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
            let remainder = String(trimmed.dropFirst(2))
                .replacingOccurrences(of: "\\", with: "/")
                .drop(while: { $0 == "/" })
            if remainder.isEmpty {
                return trimmedHome
            }
            if trimmedHome == "/" {
                return "/\(remainder)"
            }
            return "\(trimmedHome)/\(remainder)"
        }
        return trimmed.replacingOccurrences(of: "\\", with: "/")
    }

    /// Computes ordered ancestor directories for `mkdir -p` behavior, supporting POSIX
    /// (`/home/user/.term-uploads`), Windows OpenSSH (`C:/Users/user/.term-uploads`), and
    /// leading-slash Windows OpenSSH (`/C:/Users/user/.term-uploads`) paths.
    public static func ancestorDirectories(for directory: String) -> [String] {
        let normalized = directory
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty else {
            return []
        }

        var trimmed = normalized
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        guard trimmed != "/" else {
            return []
        }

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

        if chars.count >= 3 && chars[0] == "/" && chars[1].isLetter && chars[1].isASCII && chars[2] == ":" {
            let drivePrefix = String(chars[0...2])
            let remainder = String(trimmed.dropFirst(3))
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

    /// Detects unedited v0.5.0 starter-preset upload paths (`/home/user/.term-uploads` or
    /// `C:/Users/user/.term-uploads`) when the active SSH username is not `"user"`, returning
    /// the placeholder home directory whose absence confirms the path is an unedited preset.
    public static func legacyPresetPlaceholderHome(
        for directory: String,
        activeUsername: String?
    ) -> String? {
        guard let rawUsername = activeUsername?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawUsername.isEmpty,
              rawUsername.caseInsensitiveCompare("user") != .orderedSame else {
            return nil
        }

        var normalized = directory
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }

        if normalized == "/home/user/.term-uploads" {
            return "/home/user"
        }
        if normalized.caseInsensitiveCompare("C:/Users/user/.term-uploads") == .orderedSame {
            return "C:/Users/user"
        }
        return nil
    }

    private static func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v <= 0x1F || (0x7F...0x9F).contains(v) || v == 0x2028 || v == 0x2029
        }
    }
}

/// Runs an asynchronous liveness probe with a strict timeout without waiting on a hung probe task.
public enum LivenessProbe {
    public static func run(
        timeout: Duration,
        operation: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        guard !Task.isCancelled else { return false }

        struct State: Sendable {
            var continuation: CheckedContinuation<Bool, Never>?
            var resolvedResult: Bool?
            var probeTask: Task<Void, Never>?
            var timeoutTask: Task<Void, Never>?
        }

        let state = OSAllocatedUnfairLock(initialState: State())

        let resolve: @Sendable (Bool) -> Void = { result in
            let actions = state.withLock { s -> (CheckedContinuation<Bool, Never>?, Task<Void, Never>?, Task<Void, Never>?) in
                guard s.resolvedResult == nil else {
                    return (nil, nil, nil)
                }
                s.resolvedResult = result
                let cont = s.continuation
                s.continuation = nil
                let probe = s.probeTask
                let timer = s.timeoutTask
                s.probeTask = nil
                s.timeoutTask = nil
                return (cont, probe, timer)
            }
            actions.1?.cancel()
            actions.2?.cancel()
            actions.0?.resume(returning: result)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let immediateResult = state.withLock { s -> Bool? in
                    if let resolved = s.resolvedResult {
                        return resolved
                    }
                    s.continuation = continuation
                    return nil
                }
                if let immediateResult {
                    continuation.resume(returning: immediateResult)
                    return
                }

                let probeTask = Task {
                    let alive = await operation()
                    resolve(alive)
                }
                let timeoutTask = Task {
                    do {
                        try await Task.sleep(for: timeout)
                        resolve(false)
                    } catch {
                    }
                }

                let shouldCancel = state.withLock { s -> Bool in
                    if s.resolvedResult != nil {
                        return true
                    }
                    s.probeTask = probeTask
                    s.timeoutTask = timeoutTask
                    return false
                }
                if shouldCancel {
                    probeTask.cancel()
                    timeoutTask.cancel()
                }
            }
        } onCancel: {
            resolve(false)
        }
    }

    public static func isServerRepliedAliveError(_ error: Error) -> Bool {
        switch error {
        case is SSHClient.CommandFailed,
             is TTYSTDError,
             CitadelError.commandOutputTooLarge,
             CitadelError.channelFailure:
            return true
        default:
            return false
        }
    }
}

/// Result of a `NetworkWakePreflight` TCP wake & Happy Eyeballs probe.
public struct NetworkWakePreflightResult: Equatable, Sendable {
    /// Resolved literal IPv4/IPv6 address returned by `NWConnection`, or `nil` if the probe
    /// timed out, failed, or could not extract a concrete IP literal.
    public let resolvedHost: String?
    /// Whether the TCP wake probe reached `.ready` before timing out.
    public let didReachReady: Bool

    public init(resolvedHost: String?, didReachReady: Bool) {
        self.resolvedHost = resolvedHost
        self.didReachReady = didReachReady
    }

    /// Returns the preferred socket connect host: the resolved literal IP if non-empty,
    /// otherwise the logical `fallbackHostname`.
    public func effectiveConnectHost(fallbackHostname: String) -> String {
        if let resolvedHost {
            let trimmed = resolvedHost.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return fallbackHostname
    }
}

/// Classifies initial SSH connect errors to decide whether a single wake-probe retry is safe.
public enum SSHConnectRetryPolicy {
    /// Returns `true` for transient network/socket/VPN-wake failures and `false` for explicit
    /// cancellations, host-key rejections, missing credentials, and authentication/crypto errors.
    public static func isRetryableConnectError(_ error: Error) -> Bool {
        if error is CancellationError {
            return false
        }
        if error is HostKeyVerificationError || error is CitadelSSHError || error is AuthenticationFailed {
            return false
        }
        if let clientError = error as? SSHClientError {
            switch clientError {
            case .unsupportedPasswordAuthentication,
                 .unsupportedPrivateKeyAuthentication,
                 .unsupportedHostBasedAuthentication,
                 .allAuthenticationOptionsFailed:
                return false
            case .channelCreationFailed:
                return true
            }
        }
        if let citadelError = error as? CitadelError {
            switch citadelError {
            case .unsupported,
                 .unauthorized,
                 .cryptographicError,
                 .invalidSignature,
                 .signingError,
                 .invalidKeySize:
                return false
            default:
                return true
            }
        }
        return true
    }
}

#if canImport(Network)
private final class NWConnectionBox: @unchecked Sendable {
    let connection: NWConnection

    init(_ connection: NWConnection) {
        self.connection = connection
    }
}
#endif

/// Lightweight `Network.framework` (`NWConnection`) TCP pre-flight probe that wakes iOS
/// VPN-on-Demand tunnels (such as Tailscale on 5G/Wi-Fi) and resolves the fastest reachable
/// IPv4/IPv6 endpoint via Happy Eyeballs before opening a SwiftNIO/Citadel SSH socket.
public enum NetworkWakePreflight {
    public typealias ProbeHandler = @Sendable (
        _ hostname: String,
        _ port: Int,
        _ timeout: Duration
    ) async -> NetworkWakePreflightResult

    public static let defaultTimeout: Duration = .milliseconds(2_800)
    public static let defaultRetryDelay: Duration = .milliseconds(350)

    /// Executes the TCP wake pre-flight probe + SSH socket connect with at most 1 clean retry
    /// (re-running the wake probe) on transient initial connection failures.
    ///
    /// Passes the resolved IP literal (or `hostname` fallback) to `connect`, while callers keep
    /// the logical `hostname` as the TOFU known-hosts key.
    public static func connectWithWakeAndRetry<Connection: Sendable>(
        hostname: String,
        port: Int,
        timeout: Duration = defaultTimeout,
        retryDelay: Duration = defaultRetryDelay,
        probe: ProbeHandler = liveProbe,
        connect: @Sendable (_ connectHost: String, _ port: Int) async throws -> Connection
    ) async throws -> Connection {
        try Task.checkCancellation()

        let firstProbe = await probe(hostname, port, timeout)
        try Task.checkCancellation()
        let firstConnectHost = firstProbe.effectiveConnectHost(fallbackHostname: hostname)

        do {
            return try await connect(firstConnectHost, port)
        } catch {
            guard !Task.isCancelled, SSHConnectRetryPolicy.isRetryableConnectError(error) else {
                throw error
            }

            if retryDelay > .zero {
                try await Task.sleep(for: retryDelay)
            }
            try Task.checkCancellation()

            let retryProbe = await probe(hostname, port, timeout)
            try Task.checkCancellation()
            let retryConnectHost = retryProbe.effectiveConnectHost(fallbackHostname: hostname)
            return try await connect(retryConnectHost, port)
        }
    }

    /// Runs a short-lived `NWConnection` TCP probe on Apple platforms to trigger iOS VPN-on-Demand
    /// wake and extract the winning Happy Eyeballs remote IP literal.
    public static func liveProbe(
        hostname: String,
        port: Int,
        timeout: Duration = defaultTimeout
    ) async -> NetworkWakePreflightResult {
        #if canImport(Network)
        let trimmedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled,
              !trimmedHost.isEmpty,
              let rawPort = UInt16(exactly: port),
              rawPort > 0,
              let nwPort = NWEndpoint.Port(rawValue: rawPort) else {
            return NetworkWakePreflightResult(resolvedHost: nil, didReachReady: false)
        }

        let connectionBox = NWConnectionBox(
            NWConnection(
                host: NWEndpoint.Host(trimmedHost),
                port: nwPort,
                using: .tcp
            )
        )

        struct State: Sendable {
            var continuation: CheckedContinuation<NetworkWakePreflightResult, Never>?
            var resolvedResult: NetworkWakePreflightResult?
            var timeoutTask: Task<Void, Never>?
        }

        let state = OSAllocatedUnfairLock(initialState: State())

        let finish: @Sendable (NetworkWakePreflightResult) -> Void = { result in
            let actions = state.withLock { s -> (CheckedContinuation<NetworkWakePreflightResult, Never>?, Task<Void, Never>?, Bool) in
                guard s.resolvedResult == nil else {
                    return (nil, nil, false)
                }
                s.resolvedResult = result
                let cont = s.continuation
                s.continuation = nil
                let timer = s.timeoutTask
                s.timeoutTask = nil
                return (cont, timer, true)
            }
            guard actions.2 else { return }
            actions.1?.cancel()
            connectionBox.connection.stateUpdateHandler = nil
            connectionBox.connection.cancel()
            actions.0?.resume(returning: result)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let immediateResult = state.withLock { s -> NetworkWakePreflightResult? in
                    if let resolved = s.resolvedResult {
                        return resolved
                    }
                    s.continuation = continuation
                    return nil
                }
                if let immediateResult {
                    connectionBox.connection.stateUpdateHandler = nil
                    connectionBox.connection.cancel()
                    continuation.resume(returning: immediateResult)
                    return
                }

                let timeoutTask = Task {
                    do {
                        try await Task.sleep(for: timeout)
                        finish(NetworkWakePreflightResult(resolvedHost: nil, didReachReady: false))
                    } catch {
                    }
                }

                let shouldCancel = state.withLock { s -> Bool in
                    if s.resolvedResult != nil {
                        return true
                    }
                    s.timeoutTask = timeoutTask
                    return false
                }
                if shouldCancel {
                    timeoutTask.cancel()
                    connectionBox.connection.stateUpdateHandler = nil
                    connectionBox.connection.cancel()
                    return
                }

                let queue = DispatchQueue(label: "com.pocketshell.network-wake-preflight", qos: .userInitiated)
                connectionBox.connection.stateUpdateHandler = { nwState in
                    switch nwState {
                    case .ready:
                        let ip = Self.extractIPAddress(from: connectionBox.connection.currentPath?.remoteEndpoint)
                        finish(NetworkWakePreflightResult(resolvedHost: ip, didReachReady: true))
                    case .failed, .cancelled:
                        finish(NetworkWakePreflightResult(resolvedHost: nil, didReachReady: false))
                    case .setup, .waiting, .preparing:
                        // Stay alive during `.waiting` so iOS VPN-on-Demand (Tailscale) can wake
                        // the tunnel before `timeout` elapses.
                        break
                    @unknown default:
                        break
                    }
                }
                connectionBox.connection.start(queue: queue)
            }
        } onCancel: {
            finish(NetworkWakePreflightResult(resolvedHost: nil, didReachReady: false))
        }
        #else
        return NetworkWakePreflightResult(resolvedHost: nil, didReachReady: false)
        #endif
    }

    #if canImport(Network)
    internal static func extractIPAddress(from endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, _) = endpoint else {
            return nil
        }
        switch host {
        case .ipv4(let address):
            return formatIPv4(bytes: address.rawValue)
        case .ipv6(let address):
            if let mappedIPv4 = address.asIPv4 {
                return formatIPv4(bytes: mappedIPv4.rawValue)
            }
            if address.isLinkLocal {
                return nil
            }
            return formatIPv6(bytes: address.rawValue)
        case .name:
            return nil
        @unknown default:
            return nil
        }
    }
    #endif

    /// Formats a 4-byte IPv4 address into dotted-decimal form without interface suffixes.
    public static func formatIPv4(bytes: Data) -> String? {
        let octets = Array(bytes)
        guard octets.count == 4 else { return nil }
        return "\(octets[0]).\(octets[1]).\(octets[2]).\(octets[3])"
    }

    /// Formats a 16-byte IPv6 address into canonical RFC 5952 compressed form.
    public static func formatIPv6(bytes: Data) -> String? {
        let raw = Array(bytes)
        guard raw.count == 16 else { return nil }

        var groups: [UInt16] = []
        groups.reserveCapacity(8)
        for idx in stride(from: 0, to: 16, by: 2) {
            let value = (UInt16(raw[idx]) << 8) | UInt16(raw[idx + 1])
            groups.append(value)
        }

        // Find longest consecutive zero run of length >= 2 for `::` compression.
        var bestStart = -1
        var bestLength = 0
        var runStart = -1
        var runLength = 0
        for (idx, group) in groups.enumerated() {
            if group == 0 {
                if runStart == -1 {
                    runStart = idx
                    runLength = 1
                } else {
                    runLength += 1
                }
                if runLength > bestLength {
                    bestStart = runStart
                    bestLength = runLength
                }
            } else {
                runStart = -1
                runLength = 0
            }
        }

        if bestLength < 2 {
            return groups.map { String($0, radix: 16) }.joined(separator: ":")
        }

        let left = groups[0..<bestStart].map { String($0, radix: 16) }.joined(separator: ":")
        let right = groups[(bestStart + bestLength)..<8].map { String($0, radix: 16) }.joined(separator: ":")
        return "\(left)::\(right)"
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

internal final class HostKeyValidationCancellationToken: Sendable {
    private struct State: Sendable {
        var cancelled = false
        var nextInvocationID: UInt64 = 0
        var activeInvocationID: UInt64?
        var task: Task<Void, Never>?
        var onCancel: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func begin(onCancel: @escaping @Sendable () -> Void) -> UInt64? {
        let result = state.withLock { s -> (id: UInt64?, previousTask: Task<Void, Never>?, previousCancel: (@Sendable () -> Void)?) in
            guard !s.cancelled else {
                return (nil, nil, nil)
            }
            let prevTask = s.task
            let prevCancel = s.onCancel
            s.nextInvocationID &+= 1
            let id = s.nextInvocationID
            s.activeInvocationID = id
            s.task = nil
            s.onCancel = onCancel
            return (id, prevTask, prevCancel)
        }
        result.previousTask?.cancel()
        result.previousCancel?()
        return result.id
    }

    func attach(task: Task<Void, Never>, for invocationID: UInt64) {
        let shouldCancel = state.withLock { s -> Bool in
            guard !s.cancelled, s.activeInvocationID == invocationID else {
                return true
            }
            s.task = task
            return false
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func clear(invocationID: UInt64) {
        state.withLock { s in
            guard s.activeInvocationID == invocationID else { return }
            s.activeInvocationID = nil
            s.task = nil
            s.onCancel = nil
        }
    }

    func cancel() {
        let (task, onCancel) = state.withLock { s -> (Task<Void, Never>?, (@Sendable () -> Void)?) in
            s.cancelled = true
            let existingTask = s.task
            let existingCancel = s.onCancel
            s.activeInvocationID = nil
            s.task = nil
            s.onCancel = nil
            return (existingTask, existingCancel)
        }
        task?.cancel()
        onCancel?()
    }
}

private struct TOFUHostKeyValidatorDelegate: NIOSSHClientServerAuthenticationDelegate, Sendable {
    let hostname: String
    let port: Int
    let verifier: TOFUHostKeyVerifier
    let cancellationToken: HostKeyValidationCancellationToken

    func validateHostKey(
        hostKey: NIOSSHPublicKey,
        validationCompletePromise: EventLoopPromise<Void>
    ) {
        guard let invocationID = cancellationToken.begin(onCancel: {
            validationCompletePromise.fail(CancellationError())
        }) else {
            validationCompletePromise.fail(CancellationError())
            return
        }

        var buffer = ByteBuffer()
        hostKey.write(to: &buffer)
        let wireData = Data(buffer.readableBytesView)
        let openSSHString = String(openSSHPublicKey: hostKey)
        let algorithm = openSSHString
            .split(separator: " ", maxSplits: 1)
            .first
            .map(String.init) ?? "unknown"

        let task = Task {
            defer { cancellationToken.clear(invocationID: invocationID) }
            do {
                try Task.checkCancellation()
                try await verifier.verify(
                    hostname: hostname,
                    port: port,
                    algorithm: algorithm,
                    publicKeyWireData: wireData
                )
                try Task.checkCancellation()
                validationCompletePromise.succeed(())
            } catch {
                validationCompletePromise.fail(error)
            }
        }
        cancellationToken.attach(task: task, for: invocationID)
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

/// Abstract open SFTP file handle used by `SFTPUploadPipeline` (backed by `Citadel.SFTPFile` in production).
internal protocol SFTPFileHandleProtocol: Sendable {
    func write(_ data: Data, at offset: UInt64) async throws
    func close() async throws
}

/// Abstract SFTP session used by `SFTPUploadPipeline` (backed by `Citadel.SFTPClient` in production).
internal protocol SFTPSessionProtocol: Sendable {
    func getRealPath(atPath path: String) async throws -> String
    func getAttributes(at path: String) async throws -> SFTPFileAttributes
    func createDirectory(atPath path: String) async throws
    func openFile(filePath: String, flags: SFTPOpenFileFlags) async throws -> any SFTPFileHandleProtocol
    func close() async throws
}

private final class CitadelSFTPFileHandle: SFTPFileHandleProtocol, @unchecked Sendable {
    private let file: SFTPFile

    init(_ file: SFTPFile) {
        self.file = file
    }

    func write(_ data: Data, at offset: UInt64) async throws {
        try await file.write(ByteBuffer(bytes: data), at: offset)
    }

    func close() async throws {
        try await file.close()
    }
}

private struct CitadelSFTPSession: SFTPSessionProtocol {
    let client: SFTPClient

    func getRealPath(atPath path: String) async throws -> String {
        try await client.getRealPath(atPath: path)
    }

    func getAttributes(at path: String) async throws -> SFTPFileAttributes {
        try await client.getAttributes(at: path)
    }

    func createDirectory(atPath path: String) async throws {
        try await client.createDirectory(atPath: path)
    }

    func openFile(filePath: String, flags: SFTPOpenFileFlags) async throws -> any SFTPFileHandleProtocol {
        let file = try await client.openFile(filePath: filePath, flags: flags)
        return CitadelSFTPFileHandle(file)
    }

    func close() async throws {
        try await client.close()
    }
}

/// Formats Citadel SFTP protocol errors with the failing step, path, SFTP status code, and server message
/// (avoiding Foundation's opaque `Citadel.SFTPMessage.Status error 1` NSError bridge string).
internal enum SFTPErrorFormatter {
    static func describe(_ error: Error, step: String, path: String? = nil) -> String {
        let detail = describeUnderlying(error)
        if let path, !path.isEmpty {
            return "[\(step)] '\(path)': \(detail)"
        }
        return "[\(step)] \(detail)"
    }

    static func describeUnderlying(_ error: Error) -> String {
        if let status = error as? SFTPMessage.Status {
            return formatStatus(status)
        }
        if let sftpError = error as? SFTPError {
            switch sftpError {
            case .errorStatus(let status):
                return formatStatus(status)
            case .unknownMessage:
                return "Unknown SFTP message from server."
            case .invalidPayload(let type):
                return "Invalid SFTP payload for \(type.description)."
            case .invalidResponse:
                return "Unexpected SFTP response from server."
            case .noResponseTarget:
                return "SFTP response did not match an active request."
            case .connectionClosed:
                return "SFTP channel closed unexpectedly."
            case .missingResponse:
                return "SFTP server did not respond before timeout."
            case .fileHandleInvalid:
                return "SFTP file handle is invalid or already closed."
            case .unsupportedVersion(let version):
                return "Unsupported SFTP protocol version \(version.rawValue)."
            }
        }
        if let sshError = error as? CitadelSSHError {
            return sshError.errorDescription ?? String(describing: sshError)
        }
        let localized = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return localized.isEmpty ? String(describing: error) : localized
    }

    internal static func formatStatus(code: SFTPStatusCode, message: String) -> String {
        let codeName = code.debugDescription
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedMessage.isEmpty {
            return codeName
        }
        return "\(codeName) (\(trimmedMessage))"
    }

    private static func formatStatus(_ status: SFTPMessage.Status) -> String {
        formatStatus(code: status.errorCode, message: status.message)
    }
}

/// Deterministic, testable SFTP upload pipeline shared by `CitadelSSHClient` and unit tests.
internal enum SFTPUploadPipeline {
    static let defaultChunkSize = 16_384

    static func upload(
        using sftp: any SFTPSessionProtocol,
        data: Data,
        remoteDirectory: String,
        filename: String,
        activeUsername: String?,
        chunkSize: Int = defaultChunkSize,
        pathRewriteRule: PathRewriteRule?,
        onProgress: (@Sendable (SFTPUploadProgress) -> Void)?
    ) async throws -> SFTPUploadResult {
        let validatedDirectory = try RemotePathBuilder.validateDirectory(remoteDirectory)
        let validatedFilename = try RemotePathBuilder.validateFilename(filename)
        let effectiveChunkSize = max(1, chunkSize)
        let totalBytes = Int64(data.count)

        let resolvedDirectory = try await resolveTargetDirectory(
            validatedDirectory,
            activeUsername: activeUsername,
            using: sftp
        )

        try await ensureDirectoryExists(resolvedDirectory, using: sftp)

        let targetPath = RemotePathBuilder.join(
            directory: resolvedDirectory,
            filename: validatedFilename
        )

        let file: any SFTPFileHandleProtocol
        do {
            file = try await sftp.openFile(
                filePath: targetPath,
                flags: [.write, .create, .truncate]
            )
        } catch {
            throw CitadelSSHError.sftpUnavailable(
                SFTPErrorFormatter.describe(error, step: "open", path: targetPath)
            )
        }

        do {
            if data.isEmpty {
                onProgress?(SFTPUploadProgress(bytesUploaded: 0, totalBytes: 0))
            } else {
                var offset = 0
                while offset < data.count {
                    let end = min(offset + effectiveChunkSize, data.count)
                    let chunk = Data(data[offset..<end])
                    do {
                        try await file.write(chunk, at: UInt64(offset))
                    } catch {
                        throw CitadelSSHError.sftpUnavailable(
                            SFTPErrorFormatter.describe(error, step: "write", path: targetPath)
                        )
                    }
                    offset = end
                    onProgress?(
                        SFTPUploadProgress(
                            bytesUploaded: Int64(offset),
                            totalBytes: totalBytes
                        )
                    )
                }
            }
            do {
                try await file.close()
            } catch {
                throw CitadelSSHError.sftpUnavailable(
                    SFTPErrorFormatter.describe(error, step: "close", path: targetPath)
                )
            }
        } catch {
            try? await file.close()
            throw error
        }

        let terminalInsertPath = pathRewriteRule?.rewrite(targetPath) ?? targetPath
        let escapedTerminalPath = POSIXShellEscaper.escape(terminalInsertPath, trailingSpace: true)

        return SFTPUploadResult(
            remoteSFTPPath: targetPath,
            terminalInsertPath: terminalInsertPath,
            escapedTerminalPath: escapedTerminalPath,
            bytesUploaded: totalBytes
        )
    }

    private static func resolveTargetDirectory(
        _ validatedDirectory: String,
        activeUsername: String?,
        using sftp: any SFTPSessionProtocol
    ) async throws -> String {
        if validatedDirectory.hasPrefix("~/") || validatedDirectory == "~" {
            let home = try await resolveHomeDirectory(using: sftp)
            return RemotePathBuilder.expandTilde(validatedDirectory, homeDirectory: home)
        }

        // Seamless recovery for legacy v0.5.0 `workstation (WSL2)` / `Windows SSH` presets saved
        // with the unedited placeholder `/home/user/.term-uploads` or `C:/Users/user/.term-uploads`
        // when the connected SSH account is not `user` and that placeholder home does not exist.
        if let placeholderHome = RemotePathBuilder.legacyPresetPlaceholderHome(
            for: validatedDirectory,
            activeUsername: activeUsername
        ) {
            let targetExists = (try? await sftp.getAttributes(at: validatedDirectory)) != nil
            let placeholderHomeExists: Bool
            if targetExists {
                placeholderHomeExists = true
            } else {
                placeholderHomeExists = (try? await sftp.getAttributes(at: placeholderHome)) != nil
            }
            if !placeholderHomeExists {
                let home = try await resolveHomeDirectory(using: sftp)
                return RemotePathBuilder.expandTilde("~/.term-uploads", homeDirectory: home)
            }
        }

        return validatedDirectory.replacingOccurrences(of: "\\", with: "/")
    }

    private static func resolveHomeDirectory(using sftp: any SFTPSessionProtocol) async throws -> String {
        var lastError: Error?
        for candidate in [".", ""] {
            do {
                let realPath = try await sftp.getRealPath(atPath: candidate)
                let trimmed = realPath.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            } catch {
                lastError = error
            }
        }

        if let lastError {
            throw CitadelSSHError.sftpUnavailable(
                SFTPErrorFormatter.describe(lastError, step: "realpath", path: ".")
            )
        }
        throw CitadelSSHError.sftpUnavailable(
            "[realpath] Failed to determine remote home directory."
        )
    }

    private static func ensureDirectoryExists(
        _ directory: String,
        using sftp: any SFTPSessionProtocol
    ) async throws {
        if let existingAttrs = try? await sftp.getAttributes(at: directory) {
            try validateIsDirectoryIfKnown(existingAttrs, path: directory)
            return
        }

        let ancestors = RemotePathBuilder.ancestorDirectories(for: directory)
        var lastMkdirError: (dir: String, error: Error)?

        for dir in ancestors {
            if let existingAttrs = try? await sftp.getAttributes(at: dir) {
                try validateIsDirectoryIfKnown(existingAttrs, path: dir)
                continue
            }

            do {
                try await sftp.createDirectory(atPath: dir)
            } catch {
                // Re-stat to handle already-exists / concurrent-creation races where OpenSSH
                // returns SSH_FX_FAILURE for an existing directory.
                if let existingAttrs = try? await sftp.getAttributes(at: dir) {
                    try validateIsDirectoryIfKnown(existingAttrs, path: dir)
                    continue
                }
                lastMkdirError = (dir, error)
            }
        }

        if let finalAttrs = try? await sftp.getAttributes(at: directory) {
            try validateIsDirectoryIfKnown(finalAttrs, path: directory)
            return
        }

        if let lastMkdirError {
            throw CitadelSSHError.sftpUnavailable(
                SFTPErrorFormatter.describe(lastMkdirError.error, step: "mkdir", path: lastMkdirError.dir)
            )
        }
        throw CitadelSSHError.sftpUnavailable(
            "[mkdir] '\(directory)': Remote directory does not exist and could not be created."
        )
    }

    private static func validateIsDirectoryIfKnown(
        _ attributes: SFTPFileAttributes,
        path: String
    ) throws {
        guard let permissions = attributes.permissions else { return }
        let fileTypeBits = permissions & 0o170000
        // Only reject when POSIX file type bits are populated and indicate a non-directory/non-symlink.
        if fileTypeBits != 0 && fileTypeBits != 0o040000 && fileTypeBits != 0o120000 {
            throw CitadelSSHError.sftpUnavailable(
                "[mkdir] '\(path)': Remote path exists and is not a directory."
            )
        }
    }
}

/// Pure-Swift SwiftNIO SSH2 PTY + SFTP transport backed by `Citadel`.
public final class CitadelSSHClient: TerminalTransportProtocol {
    public static let defaultKeepaliveInterval: Duration = .seconds(15)
    public static let defaultLivenessProbeTimeout: Duration = .seconds(3)
    fileprivate static let sftpUploadChunkSize = SFTPUploadPipeline.defaultChunkSize

    public var handlesStartupCommandInternally: Bool { true }

    public let stateStream: AsyncStream<SessionState>
    public let outputStream: AsyncStream<Data>

    private let stateContinuation: AsyncStream<SessionState>.Continuation
    private let outputContinuation: AsyncStream<Data>.Continuation

    private let hostStore: any HostStoreProtocol
    private let knownHostsStore: any KnownHostsStoreProtocol
    private let hostKeyValidator: SSHHostKeyValidator?
    private let onHostKeyChallenge: HostKeyChallengeHandler?
    private let keepaliveInterval: Duration
    private let internalState: InternalState

    public init(
        hostStore: any HostStoreProtocol = KeychainHostStore(),
        knownHostsStore: any KnownHostsStoreProtocol = KeychainKnownHostsStore(),
        hostKeyValidator: SSHHostKeyValidator? = nil,
        onHostKeyChallenge: HostKeyChallengeHandler? = nil,
        keepaliveInterval: Duration = CitadelSSHClient.defaultKeepaliveInterval,
        livenessProbeTimeout: Duration = CitadelSSHClient.defaultLivenessProbeTimeout,
        preflightProbe: @escaping NetworkWakePreflight.ProbeHandler = NetworkWakePreflight.liveProbe,
        preflightTimeout: Duration = NetworkWakePreflight.defaultTimeout,
        connectRetryDelay: Duration = NetworkWakePreflight.defaultRetryDelay
    ) {
        self.hostStore = hostStore
        self.knownHostsStore = knownHostsStore
        self.hostKeyValidator = hostKeyValidator
        self.onHostKeyChallenge = onHostKeyChallenge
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
            outputContinuation: outputPair.continuation,
            livenessProbeTimeout: livenessProbeTimeout,
            preflightProbe: preflightProbe,
            preflightTimeout: preflightTimeout,
            connectRetryDelay: connectRetryDelay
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
        let credential: ResolvedSSHCredential
        do {
            credential = try resolveCredential(for: profile)
            _ = try credential.makeAuthenticationMethod()
        } catch {
            await internalState.disconnectAndFail(error.localizedDescription)
            throw error
        }

        let effectiveValidator: SSHHostKeyValidator
        let hostKeyValidationToken: HostKeyValidationCancellationToken?
        if let hostKeyValidator {
            effectiveValidator = hostKeyValidator
            hostKeyValidationToken = nil
        } else {
            let token = HostKeyValidationCancellationToken()
            let verifier = TOFUHostKeyVerifier(
                store: knownHostsStore,
                challengeHandler: onHostKeyChallenge
            )
            effectiveValidator = .custom(
                TOFUHostKeyValidatorDelegate(
                    hostname: profile.hostname,
                    port: profile.port,
                    verifier: verifier,
                    cancellationToken: token
                )
            )
            hostKeyValidationToken = token
        }

        try await internalState.connect(
            profile: profile,
            credential: credential,
            hostKeyValidator: effectiveValidator,
            hostKeyValidationToken: hostKeyValidationToken,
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
            guard material.count == 32 else {
                throw CitadelSSHError.unsupportedPrivateKey("Unrecognized generated key material for '\(keyID)'.")
            }
            return .ed25519Raw(username: profile.username, rawRepresentation: material)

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
            }
        }
    }
}

// MARK: - Internal Concurrency-Isolated Session Actor

private actor InternalState {
    private(set) var currentState: SessionState = .disconnected
    private var sessionID: UInt64 = 0
    private let activeSessionIDBox = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private var clientBox: SSHClientBox?
    private var stdinWriterBox: TTYStdinWriterBox?
    private var activeProfile: HostProfile?
    private var currentSize: TerminalSize = .defaultSize
    private var appliedPTYSize: TerminalSize?
    private var ptyTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var inFlightProbe: (sessionID: UInt64, task: Task<Bool, Never>)?
    private var outboundTailTask: Task<Void, Never>?
    private var hostKeyValidationToken: HostKeyValidationCancellationToken?

    private let stateContinuation: AsyncStream<SessionState>.Continuation
    private let outputContinuation: AsyncStream<Data>.Continuation
    private let livenessProbeTimeout: Duration
    private let preflightProbe: NetworkWakePreflight.ProbeHandler
    private let preflightTimeout: Duration
    private let connectRetryDelay: Duration

    init(
        stateContinuation: AsyncStream<SessionState>.Continuation,
        outputContinuation: AsyncStream<Data>.Continuation,
        livenessProbeTimeout: Duration,
        preflightProbe: @escaping NetworkWakePreflight.ProbeHandler,
        preflightTimeout: Duration,
        connectRetryDelay: Duration
    ) {
        self.stateContinuation = stateContinuation
        self.outputContinuation = outputContinuation
        self.livenessProbeTimeout = livenessProbeTimeout
        self.preflightProbe = preflightProbe
        self.preflightTimeout = preflightTimeout
        self.connectRetryDelay = connectRetryDelay
    }

    private func bumpSessionID() -> UInt64 {
        sessionID &+= 1
        let updatedSessionID = sessionID
        activeSessionIDBox.withLock { $0 = updatedSessionID }
        return updatedSessionID
    }

    private func tearDownCurrentSessionSync() -> SSHClientBox? {
        keepaliveTask?.cancel()
        keepaliveTask = nil
        ptyTask?.cancel()
        ptyTask = nil
        inFlightProbe?.task.cancel()
        inFlightProbe = nil
        hostKeyValidationToken?.cancel()
        hostKeyValidationToken = nil
        outboundTailTask = nil
        stdinWriterBox = nil
        appliedPTYSize = nil
        let existingBox = clientBox
        clientBox = nil
        return existingBox
    }

    func setState(_ newState: SessionState) {
        currentState = newState
        stateContinuation.yield(newState)
    }

    func isConnectionAlive() async -> Bool {
        guard let clientBox,
              clientBox.client.isConnected,
              stdinWriterBox != nil,
              currentState.isConnected else {
            return false
        }
        return await performLivenessProbe(for: sessionID)
    }

    func connect(
        profile: HostProfile,
        credential: ResolvedSSHCredential,
        hostKeyValidator: SSHHostKeyValidator,
        hostKeyValidationToken: HostKeyValidationCancellationToken?,
        initialSize: TerminalSize,
        keepaliveInterval: Duration
    ) async throws {
        guard !Task.isCancelled else {
            hostKeyValidationToken?.cancel()
            throw CancellationError()
        }

        let mySessionID = bumpSessionID()
        let previousBox = tearDownCurrentSessionSync()
        activeProfile = profile
        currentSize = initialSize
        self.hostKeyValidationToken = hostKeyValidationToken
        setState(.connecting)

        if let previousBox {
            try? await previousBox.client.close()
        }

        guard self.sessionID == mySessionID, !Task.isCancelled else {
            hostKeyValidationToken?.cancel()
            if self.hostKeyValidationToken === hostKeyValidationToken {
                self.hostKeyValidationToken = nil
            }
            if self.sessionID == mySessionID {
                _ = bumpSessionID()
                if currentState != .disconnected {
                    setState(.disconnected)
                }
            }
            throw CancellationError()
        }

        let probe = self.preflightProbe
        let probeTimeout = self.preflightTimeout
        let retryDelay = self.connectRetryDelay

        let connectedBox: SSHClientBox
        do {
            connectedBox = try await withTaskCancellationHandler {
                try await NetworkWakePreflight.connectWithWakeAndRetry(
                    hostname: profile.hostname,
                    port: profile.port,
                    timeout: probeTimeout,
                    retryDelay: retryDelay,
                    probe: probe
                ) { connectHost, connectPort in
                    var settings = SSHClientSettings(
                        host: connectHost,
                        port: connectPort,
                        authenticationMethod: {
                            (try? credential.makeAuthenticationMethod())
                                ?? .passwordBased(username: profile.username, password: "")
                        },
                        hostKeyValidator: hostKeyValidator
                    )
                    settings.algorithms = .all
                    settings.connectTimeout = .seconds(20)
                    let sshClient = try await SSHClient.connect(to: settings)
                    return SSHClientBox(sshClient)
                }
            } onCancel: {
                hostKeyValidationToken?.cancel()
            }
        } catch {
            hostKeyValidationToken?.cancel()
            if self.hostKeyValidationToken === hostKeyValidationToken {
                self.hostKeyValidationToken = nil
            }
            if self.sessionID == mySessionID {
                _ = bumpSessionID()
                if error is CancellationError {
                    if currentState != .disconnected {
                        setState(.disconnected)
                    }
                } else {
                    setState(.failed(error.localizedDescription))
                }
            }
            throw error
        }

        guard self.sessionID == mySessionID, !Task.isCancelled else {
            hostKeyValidationToken?.cancel()
            if self.hostKeyValidationToken === hostKeyValidationToken {
                self.hostKeyValidationToken = nil
            }
            if self.sessionID == mySessionID {
                _ = bumpSessionID()
                if currentState != .disconnected {
                    setState(.disconnected)
                }
            }
            try? await connectedBox.client.close()
            throw CancellationError()
        }

        connectedBox.client.onDisconnect { [weak self] in
            Task {
                await self?.handleTransportDisconnect(for: mySessionID)
            }
        }

        self.clientBox = connectedBox

        do {
            try await startPTYAndWaitUntilReady(
                sessionID: mySessionID,
                clientBox: connectedBox,
                profile: profile,
                keepaliveInterval: keepaliveInterval
            )
            try Task.checkCancellation()
        } catch {
            if self.sessionID == mySessionID {
                _ = bumpSessionID()
                let staleBox = tearDownCurrentSessionSync()
                if error is CancellationError {
                    if currentState != .disconnected {
                        setState(.disconnected)
                    }
                } else {
                    setState(.failed(error.localizedDescription))
                }
                if let staleBox {
                    try? await staleBox.client.close()
                }
            } else {
                hostKeyValidationToken?.cancel()
                try? await connectedBox.client.close()
            }
            throw error
        }
    }

    private func startPTYAndWaitUntilReady(
        sessionID mySessionID: UInt64,
        clientBox: SSHClientBox,
        profile: HostProfile,
        keepaliveInterval: Duration
    ) async throws {
        try Task.checkCancellation()

        let requestedSize = currentSize
        let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: "xterm-256color",
            terminalCharacterWidth: requestedSize.cols,
            terminalRowHeight: requestedSize.rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])
        )

        let startupCommand = profile.startupCommand?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        struct ReadyState: Sendable {
            var continuation: CheckedContinuation<Void, Error>?
            var resolved = false
            var cancelled = false
            var ptyTask: Task<Void, Never>?
        }

        let readyState = OSAllocatedUnfairLock(initialState: ReadyState())

        let completeReady: @Sendable (Result<Void, Error>) -> Void = { result in
            let continuation = readyState.withLock { state -> CheckedContinuation<Void, Error>? in
                guard !state.resolved else { return nil }
                state.resolved = true
                let cont = state.continuation
                state.continuation = nil
                state.ptyTask = nil
                return cont
            }
            continuation?.resume(with: result)
        }

        let cancelReady: @Sendable () -> Void = {
            let (continuation, task) = readyState.withLock { state -> (CheckedContinuation<Void, Error>?, Task<Void, Never>?) in
                state.cancelled = true
                guard !state.resolved else { return (nil, nil) }
                state.resolved = true
                let cont = state.continuation
                state.continuation = nil
                let existingTask = state.ptyTask
                state.ptyTask = nil
                return (cont, existingTask)
            }
            task?.cancel()
            continuation?.resume(throwing: CancellationError())
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (readyContinuation: CheckedContinuation<Void, Error>) in
                let shouldAbort = readyState.withLock { state -> Bool in
                    if state.cancelled || state.resolved {
                        return true
                    }
                    state.continuation = readyContinuation
                    return false
                }
                if shouldAbort {
                    readyContinuation.resume(throwing: CancellationError())
                    return
                }

                let sessionBox = self.activeSessionIDBox
                let outputStreamContinuation = self.outputContinuation

                let task = Task { [weak self] in
                    guard let self else {
                        completeReady(.failure(CitadelSSHError.notConnected))
                        return
                    }
                    do {
                        try await clientBox.client.withPTY(ptyRequest) { inbound, outbound in
                            var appliedSize = requestedSize
                            var ptyReady = false
                            while !ptyReady {
                                try Task.checkCancellation()
                                switch await self.tryMarkPTYReady(
                                    sessionID: mySessionID,
                                    outboundBox: TTYStdinWriterBox(outbound),
                                    appliedSize: appliedSize,
                                    keepaliveInterval: keepaliveInterval
                                ) {
                                case .ready:
                                    ptyReady = true
                                case .needsResize(let targetSize):
                                    try await outbound.changeSize(
                                        cols: targetSize.cols,
                                        rows: targetSize.rows,
                                        pixelWidth: 0,
                                        pixelHeight: 0
                                    )
                                    appliedSize = targetSize
                                case .superseded:
                                    completeReady(.failure(CancellationError()))
                                    return
                                }
                            }

                            if let startupCommand, !startupCommand.isEmpty {
                                try Task.checkCancellation()
                                try await outbound.write(ByteBuffer(string: startupCommand + "\r"))
                            }

                            completeReady(.success(()))

                            for try await output in inbound {
                                guard sessionBox.withLock({ $0 }) == mySessionID else {
                                    break
                                }
                                switch output {
                                case .stdout(let buffer), .stderr(let buffer):
                                    let bytes = Data(buffer.readableBytesView)
                                    if !bytes.isEmpty {
                                        outputStreamContinuation.yield(bytes)
                                    }
                                }
                            }
                        }

                        completeReady(.failure(CitadelSSHError.ptyNotReady))
                        await self.handlePTYEnded(for: mySessionID, error: nil)
                    } catch {
                        completeReady(.failure(error))
                        await self.handlePTYEnded(for: mySessionID, error: error)
                    }
                }

                let shouldCancelTask = readyState.withLock { state -> Bool in
                    if state.cancelled {
                        return true
                    }
                    if !state.resolved {
                        state.ptyTask = task
                    }
                    return false
                }
                if shouldCancelTask {
                    task.cancel()
                } else {
                    self.ptyTask = task
                }
            }
        } onCancel: {
            cancelReady()
        }
    }

    func send(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        guard let writerBox = stdinWriterBox else {
            throw CitadelSSHError.ptyNotReady
        }
        let previous = outboundTailTask
        let operationTask = Task<Void, Error> {
            _ = await previous?.result
            try await writerBox.writer.write(ByteBuffer(bytes: data))
        }
        outboundTailTask = Task { _ = await operationTask.result }
        try await operationTask.value
    }

    func resize(to size: TerminalSize) async throws {
        currentSize = size
        guard let writerBox = stdinWriterBox else { return }
        guard appliedPTYSize != size else { return }
        let mySessionID = sessionID
        appliedPTYSize = size
        let previous = outboundTailTask
        let operationTask = Task<Void, Error> {
            _ = await previous?.result
            try await writerBox.writer.changeSize(
                cols: size.cols,
                rows: size.rows,
                pixelWidth: 0,
                pixelHeight: 0
            )
        }
        outboundTailTask = Task { _ = await operationTask.result }
        do {
            try await operationTask.value
        } catch {
            if self.sessionID == mySessionID && self.appliedPTYSize == size {
                self.appliedPTYSize = nil
            }
            throw error
        }
    }

    func disconnect() async {
        _ = bumpSessionID()
        let existingBox = tearDownCurrentSessionSync()
        activeProfile = nil

        if currentState != .disconnected {
            setState(.disconnected)
        }

        if let existingBox {
            try? await existingBox.client.close()
        }
    }

    func disconnectAndFail(_ reason: String) async {
        _ = bumpSessionID()
        let existingBox = tearDownCurrentSessionSync()
        activeProfile = nil
        setState(.failed(reason))

        if let existingBox {
            try? await existingBox.client.close()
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

        _ = try RemotePathBuilder.validateDirectory(remoteDirectory)
        _ = try RemotePathBuilder.validateFilename(filename)

        let username = activeProfile?.username
        let sftpClient: SFTPClient
        do {
            sftpClient = try await clientBox.client.openSFTP()
        } catch {
            throw CitadelSSHError.sftpUnavailable(
                SFTPErrorFormatter.describe(error, step: "openSFTP")
            )
        }

        let session = CitadelSFTPSession(client: sftpClient)
        do {
            let result = try await SFTPUploadPipeline.upload(
                using: session,
                data: data,
                remoteDirectory: remoteDirectory,
                filename: filename,
                activeUsername: username,
                chunkSize: CitadelSSHClient.sftpUploadChunkSize,
                pathRewriteRule: pathRewriteRule,
                onProgress: onProgress
            )
            try? await session.close()
            return result
        } catch let error as CitadelSSHError {
            try? await session.close()
            throw error
        } catch {
            try? await session.close()
            throw CitadelSSHError.sftpUnavailable(
                SFTPErrorFormatter.describe(error, step: "upload")
            )
        }
    }

    private enum PTYReadyResult: Sendable {
        case ready
        case needsResize(TerminalSize)
        case superseded
    }

    private func tryMarkPTYReady(
        sessionID targetSessionID: UInt64,
        outboundBox: TTYStdinWriterBox,
        appliedSize: TerminalSize,
        keepaliveInterval: Duration
    ) -> PTYReadyResult {
        guard self.sessionID == targetSessionID else { return .superseded }
        if self.currentSize != appliedSize {
            return .needsResize(self.currentSize)
        }
        self.stdinWriterBox = outboundBox
        self.appliedPTYSize = appliedSize
        self.setState(.connected)
        startKeepaliveLoop(sessionID: targetSessionID, interval: keepaliveInterval)
        return .ready
    }

    private func startKeepaliveLoop(sessionID targetSessionID: UInt64, interval: Duration) {
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard let self else { return }
                let stillAlive = await self.performLivenessProbe(for: targetSessionID)
                if !stillAlive {
                    return
                }
            }
        }
    }

    private func performLivenessProbe(for targetSessionID: UInt64) async -> Bool {
        guard self.sessionID == targetSessionID,
              let clientBox,
              clientBox.client.isConnected,
              stdinWriterBox != nil,
              currentState.isConnected else {
            return false
        }

        if let existing = inFlightProbe, existing.sessionID == targetSessionID {
            return await existing.task.value
        }

        let timeout = livenessProbeTimeout
        let box = clientBox
        let probeTask = Task<Bool, Never> {
            await LivenessProbe.run(timeout: timeout) {
                do {
                    _ = try await box.client.executeCommand(
                        "exit 0",
                        maxResponseSize: 1024,
                        mergeStreams: false,
                        inShell: false
                    )
                    return true
                } catch {
                    return LivenessProbe.isServerRepliedAliveError(error)
                }
            }
        }
        inFlightProbe = (targetSessionID, probeTask)

        let alive = await probeTask.value
        if inFlightProbe?.sessionID == targetSessionID {
            inFlightProbe = nil
        }

        guard self.sessionID == targetSessionID else {
            return false
        }

        if !alive {
            await handleDeadConnection(for: targetSessionID)
        }
        return alive
    }

    private func handleDeadConnection(for targetSessionID: UInt64) async {
        guard self.sessionID == targetSessionID else { return }
        _ = bumpSessionID()
        let deadBox = tearDownCurrentSessionSync()
        if currentState != .disconnected {
            setState(.disconnected)
        }
        if let deadBox {
            try? await deadBox.client.close()
        }
    }

    func handleTransportDisconnect(for targetSessionID: UInt64) {
        guard self.sessionID == targetSessionID else { return }
        _ = bumpSessionID()
        let oldBox = tearDownCurrentSessionSync()
        if currentState != .disconnected {
            setState(.disconnected)
        }
        if let oldBox {
            Task {
                try? await oldBox.client.close()
            }
        }
    }

    private func handlePTYEnded(for targetSessionID: UInt64, error: Error?) async {
        guard self.sessionID == targetSessionID else { return }
        _ = bumpSessionID()
        let oldBox = tearDownCurrentSessionSync()

        if let error, !(error is CancellationError) {
            setState(.failed(error.localizedDescription))
        } else if currentState != .disconnected {
            setState(.disconnected)
        }

        if let oldBox {
            try? await oldBox.client.close()
        }
    }
}
