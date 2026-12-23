import Foundation
import Observation

/// Injectable SFTP transport abstraction for uploading converted JPEG payloads.
public protocol MediaUploadTransport: Sendable {
    /// Uploads `data` to `remoteDirectory`/`filename`, invoking `onProgress` (`0...1`) during transfer,
    /// and returns the final remote path written on the host.
    func upload(
        data: Data,
        remoteDirectory: String,
        filename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String
}

/// Closure-backed `MediaUploadTransport` convenience wrapper for wiring Citadel SFTP callbacks directly.
public struct ClosureMediaUploadTransport: MediaUploadTransport {
    public typealias UploadHandler = @Sendable (
        Data,
        String,
        String,
        @escaping @Sendable (Double) -> Void
    ) async throws -> String

    private let handler: UploadHandler

    public init(_ handler: @escaping UploadHandler) {
        self.handler = handler
    }

    public func upload(
        data: Data,
        remoteDirectory: String,
        filename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        try await handler(data, remoteDirectory, filename, onProgress)
    }
}

/// Lifecycle state of a 1-tap image upload job.
public enum MediaUploadState: Equatable, Sendable {
    case idle
    case converting
    case uploading(progress: Double, filename: String)
    case succeeded(injectedPath: String)
    case failed(message: String)

    public var isBusy: Bool {
        switch self {
        case .converting, .uploading:
            return true
        case .idle, .succeeded, .failed:
            return false
        }
    }

    public var isUploading: Bool {
        if case .uploading = self {
            return true
        }
        return false
    }

    public var errorMessage: String? {
        if case let .failed(message) = self {
            return message
        }
        return nil
    }
}

/// Per-host upload settings controlling remote directory, JPEG options, and optional Windows-to-WSL2 path rewrite.
public struct MediaUploadConfiguration: Equatable, Sendable {
    public var remoteDirectory: String
    public var conversionOptions: JPEGConversionOptions
    public var pathRewrite: PathRewriteConfig?
    public var appendTrailingSpace: Bool

    public init(
        remoteDirectory: String = "~/.term-uploads",
        conversionOptions: JPEGConversionOptions = .init(),
        pathRewrite: PathRewriteConfig? = nil,
        appendTrailingSpace: Bool = true
    ) {
        self.remoteDirectory = remoteDirectory
        self.conversionOptions = conversionOptions
        self.pathRewrite = pathRewrite
        self.appendTrailingSpace = appendTrailingSpace
    }
}

/// Coordinates EXIF-preserving JPEG conversion, SFTP upload with live progress,
/// explicit error surfacing, and terminal path injection.
@MainActor
@Observable
public final class MediaUploadCoordinator {
    public private(set) var state: MediaUploadState = .idle
    public private(set) var lastConvertedPayload: ConvertedImagePayload?
    public var configuration: MediaUploadConfiguration

    /// Invoked upon successful SFTP upload with the rewritten, POSIX-escaped terminal path (+ trailing space if configured).
    public var onInjectTerminalPath: ((String) -> Void)?

    private let transport: any MediaUploadTransport
    private let converter: EXIFPreservingJPEGConverter
    private var uploadGeneration: UInt64 = 0

    public init(
        transport: any MediaUploadTransport,
        configuration: MediaUploadConfiguration = .init(),
        converter: EXIFPreservingJPEGConverter = EXIFPreservingJPEGConverter(),
        onInjectTerminalPath: ((String) -> Void)? = nil
    ) {
        self.transport = transport
        self.configuration = configuration
        self.converter = converter
        self.onInjectTerminalPath = onInjectTerminalPath
    }

    /// Converts raw image bytes to an EXIF-preserving JPEG, uploads via SFTP, and injects the formatted remote path.
    public func uploadImageData(
        _ imageData: Data,
        date: Date = .now,
        randomHex: (@Sendable () -> String)? = nil
    ) async {
        uploadGeneration &+= 1
        let generation = uploadGeneration
        let config = configuration
        let converter = self.converter

        state = .converting

        let payload: ConvertedImagePayload
        do {
            payload = try await Task.detached(priority: .userInitiated) {
                try converter.convert(
                    imageData: imageData,
                    options: config.conversionOptions,
                    date: date,
                    randomHex: randomHex ?? ImageFilenameGenerator.defaultRandomHex
                )
            }.value
        } catch {
            guard generation == uploadGeneration else { return }
            state = .failed(message: Self.formatErrorMessage(error))
            return
        }

        guard generation == uploadGeneration else { return }
        lastConvertedPayload = payload
        state = .uploading(progress: 0, filename: payload.filename)

        do {
            let remotePath = try await transport.upload(
                data: payload.jpegData,
                remoteDirectory: config.remoteDirectory,
                filename: payload.filename
            ) { [weak self] rawProgress in
                let clamped = Self.clampProgress(rawProgress)
                Task { @MainActor [weak self] in
                    guard let self,
                          self.uploadGeneration == generation,
                          self.state.isUploading else {
                        return
                    }
                    self.state = .uploading(progress: clamped, filename: payload.filename)
                }
            }

            guard generation == uploadGeneration else { return }
            let formattedPath = RemotePathFormatter.formatForTerminal(
                remotePath: remotePath,
                rewrite: config.pathRewrite,
                appendTrailingSpace: config.appendTrailingSpace
            )
            state = .succeeded(injectedPath: formattedPath)
            onInjectTerminalPath?(formattedPath)
        } catch {
            guard generation == uploadGeneration else { return }
            state = .failed(message: Self.formatErrorMessage(error))
        }
    }

    /// Surfaces an explicit intake error (e.g., PhotosPicker transfer failure or missing clipboard image).
    public func reportIntakeFailure(_ message: String) {
        uploadGeneration &+= 1
        state = .failed(message: message)
    }

    /// Dismisses the current progress, success, or error banner and returns to `.idle`.
    public func dismiss() {
        uploadGeneration &+= 1
        state = .idle
    }

    private nonisolated static func clampProgress(_ progress: Double) -> Double {
        guard progress.isFinite else {
            return 0
        }
        return min(max(progress, 0), 1)
    }

    private nonisolated static func formatErrorMessage(_ error: Error) -> String {
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? "Image upload failed with an unknown SFTP error." : description
    }
}
