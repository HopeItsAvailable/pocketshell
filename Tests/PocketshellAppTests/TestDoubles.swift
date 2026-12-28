import CoreGraphics
import Foundation
import ImageIO
import os
import PocketshellCore
import PocketshellVoiceMedia
import UniformTypeIdentifiers

enum MockUploadError: Error, LocalizedError, Sendable {
    case sftpFailed(String)

    var errorDescription: String? {
        switch self {
        case .sftpFailed(let reason):
            return reason
        }
    }
}

/// Thread-safe mock SSH/SFTP transport for cross-package app integration tests.
final class MockAppTerminalTransport: TerminalTransportProtocol {
    struct UploadRequest: Equatable, Sendable {
        let dataCount: Int
        let remoteDirectory: String
        let filename: String
    }

    private struct Storage: Sendable {
        var state: SessionState = .disconnected
        var alive: Bool = false
        var connectCount: Int = 0
        var disconnectCount: Int = 0
        var sentPayloads: [Data] = []
        var uploadRequests: [UploadRequest] = []
        var uploadRemotePathPrefix: String?
        var uploadFailure: (any Error)?
        var hostKeyChallengeOnConnect: HostKeyChallenge?
        var lastConnectedProfile: HostProfile?
    }

    let stateStream: AsyncStream<SessionState>
    let outputStream: AsyncStream<Data>

    private let stateContinuation: AsyncStream<SessionState>.Continuation
    private let outputContinuation: AsyncStream<Data>.Continuation
    private let storage = OSAllocatedUnfairLock(initialState: Storage())
    private let onHostKeyChallenge: HostKeyChallengeHandler?

    init(onHostKeyChallenge: HostKeyChallengeHandler? = nil) {
        self.onHostKeyChallenge = onHostKeyChallenge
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

    var connectCount: Int {
        storage.withLock { $0.connectCount }
    }

    var disconnectCount: Int {
        storage.withLock { $0.disconnectCount }
    }

    var lastConnectedProfile: HostProfile? {
        storage.withLock { $0.lastConnectedProfile }
    }

    var sentStrings: [String] {
        storage.withLock {
            $0.sentPayloads.compactMap { String(data: $0, encoding: .utf8) }
        }
    }

    var sentBytesConcatenated: String {
        storage.withLock {
            let combined = $0.sentPayloads.reduce(into: Data()) { $0.append($1) }
            return String(data: combined, encoding: .utf8) ?? ""
        }
    }

    var uploadRequests: [UploadRequest] {
        storage.withLock { $0.uploadRequests }
    }

    func configureUpload(remotePathPrefix: String? = nil, failure: (any Error)? = nil) {
        storage.withLock {
            $0.uploadRemotePathPrefix = remotePathPrefix
            $0.uploadFailure = failure
        }
    }

    func setAlive(_ alive: Bool) {
        storage.withLock { $0.alive = alive }
    }

    func setHostKeyChallengeOnConnect(_ challenge: HostKeyChallenge?) {
        storage.withLock { $0.hostKeyChallengeOnConnect = challenge }
    }

    func emitOutput(_ text: String) {
        outputContinuation.yield(Data(text.utf8))
    }

    func simulateDrop() {
        storage.withLock {
            $0.alive = false
            $0.state = .disconnected
        }
        stateContinuation.yield(.disconnected)
    }

    func clearSentPayloads() {
        storage.withLock { $0.sentPayloads.removeAll() }
    }

    func connect(to profile: HostProfile, initialSize: TerminalSize) async throws {
        let challenge = storage.withLock { s -> HostKeyChallenge? in
            s.state = .connecting
            return s.hostKeyChallengeOnConnect
        }
        stateContinuation.yield(.connecting)

        if let challenge, let onHostKeyChallenge {
            let decision = await onHostKeyChallenge(challenge)
            guard decision == .trustAndSave else {
                storage.withLock {
                    $0.alive = false
                    $0.state = .failed("Host key rejected")
                }
                stateContinuation.yield(.failed("Host key rejected"))
                throw HostKeyVerificationError.untrustedUnknownHost(
                    hostname: challenge.hostname,
                    port: challenge.port,
                    fingerprintSHA256: challenge.fingerprintSHA256
                )
            }
        }

        storage.withLock {
            $0.connectCount += 1
            $0.lastConnectedProfile = profile
            $0.alive = true
            $0.state = .connected
        }
        stateContinuation.yield(.connected)
    }

    func send(_ data: Data) async throws {
        let isConnected = storage.withLock { s -> Bool in
            guard s.state.isConnected else { return false }
            s.sentPayloads.append(data)
            return true
        }
        guard isConnected else {
            throw CitadelSSHError.notConnected
        }
    }

    func resize(to size: TerminalSize) async throws {}

    func disconnect() async {
        storage.withLock {
            $0.disconnectCount += 1
            $0.alive = false
            $0.state = .disconnected
        }
        stateContinuation.yield(.disconnected)
    }

    func isConnectionAlive() async -> Bool {
        storage.withLock { $0.alive && $0.state.isConnected }
    }

    func uploadFile(
        data: Data,
        remoteDirectory: String,
        filename: String,
        pathRewriteRule: PathRewriteRule?,
        onProgress: (@Sendable (SFTPUploadProgress) -> Void)?
    ) async throws -> SFTPUploadResult {
        let (prefix, failure) = storage.withLock { s -> (String?, (any Error)?) in
            s.uploadRequests.append(
                UploadRequest(
                    dataCount: data.count,
                    remoteDirectory: remoteDirectory,
                    filename: filename
                )
            )
            return (s.uploadRemotePathPrefix, s.uploadFailure)
        }

        let total = Int64(data.count)
        onProgress?(SFTPUploadProgress(bytesUploaded: total / 2, totalBytes: total))
        await Task.yield()

        if let failure {
            throw failure
        }

        onProgress?(SFTPUploadProgress(bytesUploaded: total, totalBytes: total))

        let effectiveDir = prefix ?? remoteDirectory
        let remotePath = RemotePathBuilder.join(directory: effectiveDir, filename: filename)
        let rewritten = pathRewriteRule?.rewrite(remotePath) ?? remotePath
        let escaped = POSIXShellEscaper.escape(rewritten, trailingSpace: true)
        return SFTPUploadResult(
            remoteSFTPPath: remotePath,
            terminalInsertPath: rewritten,
            escapedTerminalPath: escaped,
            bytesUploaded: total
        )
    }
}

/// Deterministic mock speech backend for voice integration tests.
final class MockAppSpeechBackend: SpeechRecognitionBackendProtocol {
    private struct Storage: Sendable {
        var permission: VoicePermissionStatus = .authorized
        var eventHandler: (@Sendable (SpeechBackendEvent) -> Void)?
        var startCount = 0
        var stopCount = 0
        var cancelCount = 0
    }

    private let storage = OSAllocatedUnfairLock(initialState: Storage())

    var startCount: Int { storage.withLock { $0.startCount } }
    var stopCount: Int { storage.withLock { $0.stopCount } }
    var cancelCount: Int { storage.withLock { $0.cancelCount } }

    func setPermission(_ status: VoicePermissionStatus) {
        storage.withLock { $0.permission = status }
    }

    func emit(_ event: SpeechBackendEvent) {
        let handler = storage.withLock { $0.eventHandler }
        handler?(event)
    }

    func requestPermissions() async -> VoicePermissionStatus {
        storage.withLock { $0.permission }
    }

    func startRecognition(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) async throws {
        storage.withLock {
            $0.startCount += 1
            $0.eventHandler = onEvent
        }
    }

    func stopRecognition() async {
        storage.withLock {
            $0.stopCount += 1
            $0.eventHandler = nil
        }
    }

    func cancelRecognition() async {
        storage.withLock {
            $0.cancelCount += 1
            $0.eventHandler = nil
        }
    }
}

/// Creates a small valid PNG image in memory for end-to-end EXIF/JPEG conversion + SFTP upload tests.
func makeTestPNGData(width: Int = 32, height: Int = 24) -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to create CGContext for test image")
    }

    context.setFillColor(red: 0.43, green: 0.95, blue: 0.65, alpha: 1.0)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    guard let cgImage = context.makeImage() else {
        fatalError("Failed to create CGImage for test image")
    }

    let mutableData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        mutableData,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        fatalError("Failed to create PNG CGImageDestination")
    }
    CGImageDestinationAddImage(destination, cgImage, nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("Failed to finalize PNG test data")
    }
    return mutableData as Data
}

/// Polls an async condition on `@MainActor` with a bounded timeout to avoid flaky sleeps.
@MainActor
func waitUntil(
    timeoutSeconds: TimeInterval = 2.0,
    condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
