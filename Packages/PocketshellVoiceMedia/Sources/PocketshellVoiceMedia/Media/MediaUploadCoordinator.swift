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

/// Progress metadata for multi-photo SFTP upload batches.
public struct MediaUploadBatchProgress: Equatable, Sendable {
    public let currentIndex: Int
    public let totalCount: Int
    public let completedCount: Int
    public let failedCount: Int

    public init(
        currentIndex: Int,
        totalCount: Int,
        completedCount: Int = 0,
        failedCount: Int = 0
    ) {
        self.currentIndex = currentIndex
        self.totalCount = totalCount
        self.completedCount = completedCount
        self.failedCount = failedCount
    }

    public var isMultiItem: Bool {
        totalCount > 1
    }
}

/// Coordinates EXIF-preserving JPEG conversion, SFTP upload with live progress (single or multi-photo),
/// explicit error surfacing, and terminal path injection.
@MainActor
@Observable
public final class MediaUploadCoordinator {
    public private(set) var state: MediaUploadState = .idle
    public private(set) var batchProgress: MediaUploadBatchProgress?
    public private(set) var lastConvertedPayload: ConvertedImagePayload?
    public var configuration: MediaUploadConfiguration

    /// Invoked upon successful SFTP upload with the rewritten, POSIX-escaped terminal path(s)
    /// (space-separated for multi-photo batches, plus a trailing space if configured).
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

        batchProgress = nil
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

    /// Converts and uploads a batch of images sequentially over SFTP, updating `batchProgress`
    /// (`1 of N`, `2 of N`, ...) and injecting all succeeded POSIX-escaped remote paths separated
    /// by spaces (with optional trailing space) into the active terminal PTY.
    ///
    /// If any image fails conversion or upload, continues uploading the remaining images, injects
    /// all succeeded paths, and surfaces an explicit coral error describing the failure(s).
    public func uploadImageBatch(
        _ items: [Data],
        preFailedCount: Int = 0,
        preFailureReasons: [String] = [],
        date: Date = .now,
        randomHex: (@Sendable () -> String)? = nil
    ) async {
        let initialFailureCount = max(preFailedCount, preFailureReasons.count)
        if items.count == 1 && initialFailureCount == 0 {
            await uploadImageData(items[0], date: date, randomHex: randomHex)
            return
        }

        let totalCount = items.count + initialFailureCount
        guard totalCount > 0 else { return }

        uploadGeneration &+= 1
        let generation = uploadGeneration
        let config = configuration
        let converter = self.converter

        if items.isEmpty {
            batchProgress = MediaUploadBatchProgress(
                currentIndex: totalCount,
                totalCount: totalCount,
                completedCount: 0,
                failedCount: initialFailureCount
            )
            let reason = preFailureReasons.first ?? "Could not load selected images."
            state = .failed(
                message: totalCount == 1
                    ? reason
                    : "Failed to load \(initialFailureCount) of \(totalCount) images: \(reason)"
            )
            return
        }

        var uploadedPaths: [String] = []
        uploadedPaths.reserveCapacity(items.count)
        var failureMessages: [String] = preFailureReasons
        if failureMessages.count < initialFailureCount {
            failureMessages.append(
                contentsOf: Array(
                    repeating: "Could not load image from Photo Library.",
                    count: initialFailureCount - failureMessages.count
                )
            )
        }

        for (index, imageData) in items.enumerated() {
            guard generation == uploadGeneration else { return }

            let displayIndex = index + 1
            batchProgress = MediaUploadBatchProgress(
                currentIndex: displayIndex,
                totalCount: totalCount,
                completedCount: uploadedPaths.count,
                failedCount: failureMessages.count
            )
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
                failureMessages.append(Self.formatErrorMessage(error))
                continue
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
                              self.state.isUploading,
                              self.batchProgress?.currentIndex == displayIndex else {
                            return
                        }
                        self.state = .uploading(progress: clamped, filename: payload.filename)
                    }
                }

                guard generation == uploadGeneration else { return }
                let formatted = RemotePathFormatter.formatForTerminal(
                    remotePath: remotePath,
                    rewrite: config.pathRewrite,
                    appendTrailingSpace: false
                )
                uploadedPaths.append(formatted)
            } catch {
                guard generation == uploadGeneration else { return }
                failureMessages.append(Self.formatErrorMessage(error))
            }
        }

        guard generation == uploadGeneration else { return }
        batchProgress = MediaUploadBatchProgress(
            currentIndex: totalCount,
            totalCount: totalCount,
            completedCount: uploadedPaths.count,
            failedCount: failureMessages.count
        )

        let combinedPayload: String? = uploadedPaths.isEmpty
            ? nil
            : uploadedPaths.joined(separator: " ") + (config.appendTrailingSpace ? " " : "")

        if let combinedPayload {
            onInjectTerminalPath?(combinedPayload)
            if failureMessages.isEmpty {
                state = .succeeded(injectedPath: combinedPayload)
            } else {
                let reason = failureMessages.first ?? "Unknown upload error."
                state = .failed(
                    message: "Uploaded \(uploadedPaths.count) of \(totalCount) images (paths inserted). \(failureMessages.count) failed: \(reason)"
                )
            }
        } else {
            let reason = failureMessages.first ?? "Image upload failed with an unknown SFTP error."
            state = .failed(
                message: totalCount == 1
                    ? reason
                    : "Failed to upload \(failureMessages.count) of \(totalCount) images: \(reason)"
            )
        }
    }

    /// Surfaces an explicit intake error (e.g., PhotosPicker transfer failure or missing clipboard image).
    public func reportIntakeFailure(_ message: String) {
        uploadGeneration &+= 1
        batchProgress = nil
        state = .failed(message: message)
    }

    /// Dismisses the current progress, success, or error banner and returns to `.idle`.
    public func dismiss() {
        uploadGeneration &+= 1
        batchProgress = nil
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
