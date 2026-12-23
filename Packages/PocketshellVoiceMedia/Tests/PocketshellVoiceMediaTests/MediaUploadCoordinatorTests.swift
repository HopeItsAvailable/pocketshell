import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PocketshellVoiceMedia

private enum MockSFTPError: LocalizedError, Sendable {
    case subsystemUnavailable(String)

    var errorDescription: String? {
        switch self {
        case let .subsystemUnavailable(reason):
            return reason
        }
    }
}

private actor RecordingMockTransport: MediaUploadTransport {
    struct Request: Sendable {
        let data: Data
        let remoteDirectory: String
        let filename: String
    }

    private(set) var requests: [Request] = []
    var progressSteps: [Double] = [0.25, 0.75, 1.0]
    var remotePathPrefix: String = "C:/Users/HaMik/.term-uploads"
    var failureError: (any Error)?

    func configure(
        remotePathPrefix: String = "C:/Users/HaMik/.term-uploads",
        progressSteps: [Double] = [0.25, 0.75, 1.0],
        failureError: (any Error)? = nil
    ) {
        self.remotePathPrefix = remotePathPrefix
        self.progressSteps = progressSteps
        self.failureError = failureError
    }

    func upload(
        data: Data,
        remoteDirectory: String,
        filename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        requests.append(Request(data: data, remoteDirectory: remoteDirectory, filename: filename))

        for step in progressSteps {
            onProgress(step)
            await Task.yield()
        }

        if let failureError {
            throw failureError
        }

        return "\(remotePathPrefix)/\(filename)"
    }
}

private actor AsyncUploadGate {
    private var isReleased = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitForRelease() async {
        if isReleased {
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        isReleased = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

@MainActor
final class MediaUploadCoordinatorTests: XCTestCase {
    func testFullPipelineConvertsUploadsRewritesAndInjectsEscapedPath() async throws {
        let transport = RecordingMockTransport()
        await transport.configure(
            remotePathPrefix: #"C:\Users\HaMik\.term-uploads"#,
            progressSteps: [0.25, 0.75, 1.0],
            failureError: nil
        )

        var injectedPaths: [String] = []
        let config = MediaUploadConfiguration(
            remoteDirectory: "C:/Users/HaMik/.term-uploads",
            conversionOptions: JPEGConversionOptions(quality: 0.85, maxDimension: 1024),
            pathRewrite: PathRewriteConfig(
                sftpPrefix: "C:/Users/HaMik",
                ptyPrefix: "/mnt/c/Users/HaMik"
            ),
            appendTrailingSpace: true
        )

        let coordinator = MediaUploadCoordinator(
            transport: transport,
            configuration: config,
            onInjectTerminalPath: { injectedPaths.append($0) }
        )

        let sourceBytes = try makePNGWithEXIF(
            width: 2048,
            height: 1024,
            dateTimeOriginal: "2026:12:22 20:15:00"
        )
        let fixedDate = makeUTCDate(year: 2026, month: 12, day: 23, hour: 1, minute: 2, second: 3)

        await coordinator.uploadImageData(sourceBytes, date: fixedDate, randomHex: { "beef" })

        let expectedFilename = "img-20261223-010203-beef.jpg"
        let expectedInjected = "/mnt/c/Users/HaMik/.term-uploads/\(expectedFilename) "

        XCTAssertEqual(coordinator.state, .succeeded(injectedPath: expectedInjected))
        XCTAssertEqual(injectedPaths, [expectedInjected])
        XCTAssertEqual(coordinator.lastConvertedPayload?.width, 1024)
        XCTAssertEqual(coordinator.lastConvertedPayload?.height, 512)
        XCTAssertEqual(coordinator.lastConvertedPayload?.preservedDateTimeOriginal, "2026:12:22 20:15:00")

        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].remoteDirectory, "C:/Users/HaMik/.term-uploads")
        XCTAssertEqual(requests[0].filename, expectedFilename)

        // Verify uploaded bytes are valid EXIF-preserving JPEG.
        let uploadedSource = try XCTUnwrap(CGImageSourceCreateWithData(requests[0].data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(uploadedSource) as String?, UTType.jpeg.identifier)
        let props = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(uploadedSource, 0, nil) as? [String: Any]
        )
        let exif = try XCTUnwrap(props[kCGImagePropertyExifDictionary as String] as? [String: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String, "2026:12:22 20:15:00")
    }

    func testExplicitSFTPErrorPropagationNeverSwallowsFailure() async throws {
        let transport = RecordingMockTransport()
        let exactReason = "SFTP subsystem refused on Windows OpenSSH port 22"
        await transport.configure(
            progressSteps: [0.2],
            failureError: MockSFTPError.subsystemUnavailable(exactReason)
        )

        var injectedPaths: [String] = []
        let coordinator = MediaUploadCoordinator(
            transport: transport,
            onInjectTerminalPath: { injectedPaths.append($0) }
        )

        let sourceBytes = try makePNGWithEXIF(
            width: 400,
            height: 300,
            dateTimeOriginal: "2026:12:22 10:00:00"
        )

        await coordinator.uploadImageData(sourceBytes)

        XCTAssertEqual(coordinator.state, .failed(message: exactReason))
        XCTAssertTrue(injectedPaths.isEmpty)

        coordinator.dismiss()
        XCTAssertEqual(coordinator.state, .idle)
    }

    func testInvalidImageDataFailsConversionWithoutCallingTransport() async {
        let transport = RecordingMockTransport()
        var injectedPaths: [String] = []
        let coordinator = MediaUploadCoordinator(
            transport: transport,
            onInjectTerminalPath: { injectedPaths.append($0) }
        )

        await coordinator.uploadImageData(Data("corrupt bytes".utf8))

        XCTAssertNotNil(coordinator.state.errorMessage)
        XCTAssertTrue(injectedPaths.isEmpty)
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testLiveProgressUpdatesReflectDuringInFlightUpload() async throws {
        let gate = AsyncUploadGate()
        let transport = ClosureMediaUploadTransport { _, remoteDir, filename, onProgress in
            onProgress(0.42)
            await gate.waitForRelease()
            onProgress(1.0)
            return "\(remoteDir)/\(filename)"
        }

        let coordinator = MediaUploadCoordinator(
            transport: transport,
            configuration: MediaUploadConfiguration(remoteDirectory: "/home/cisco/.term-uploads")
        )

        let sourceBytes = try makePNGWithEXIF(
            width: 320,
            height: 240,
            dateTimeOriginal: "2026:12:22 11:11:11"
        )
        let fixedDate = makeUTCDate(year: 2026, month: 12, day: 23, hour: 1, minute: 2, second: 3)

        let uploadTask = Task {
            await coordinator.uploadImageData(sourceBytes, date: fixedDate, randomHex: { "cafe" })
        }

        for _ in 0..<200 {
            if case let .uploading(progress, filename) = coordinator.state, progress >= 0.42 {
                XCTAssertEqual(progress, 0.42, accuracy: 0.001)
                XCTAssertEqual(filename, "img-20261223-010203-cafe.jpg")
                break
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        guard case let .uploading(observedProgress, observedFilename) = coordinator.state else {
            await gate.release()
            await uploadTask.value
            XCTFail("Expected .uploading state with progress 0.42, got \(coordinator.state)")
            return
        }
        XCTAssertEqual(observedProgress, 0.42, accuracy: 0.001)
        XCTAssertEqual(observedFilename, "img-20261223-010203-cafe.jpg")

        await gate.release()
        await uploadTask.value

        XCTAssertEqual(
            coordinator.state,
            .succeeded(injectedPath: "/home/cisco/.term-uploads/img-20261223-010203-cafe.jpg ")
        )
    }

    func testDefaultTildeDirectoryAndControlCharPathsAreSafelyInjected() async throws {
        let fixedDate = makeUTCDate(year: 2026, month: 12, day: 23, hour: 1, minute: 2, second: 3)
        let sourceBytes = try makePNGWithEXIF(
            width: 320,
            height: 240,
            dateTimeOriginal: "2026:12:22 12:00:00"
        )

        let tildeTransport = ClosureMediaUploadTransport { _, remoteDir, filename, _ in
            "\(remoteDir)/\(filename)"
        }
        var tildeInjected: [String] = []
        let tildeCoordinator = MediaUploadCoordinator(
            transport: tildeTransport,
            onInjectTerminalPath: { tildeInjected.append($0) }
        )

        await tildeCoordinator.uploadImageData(sourceBytes, date: fixedDate, randomHex: { "a4f1" })

        XCTAssertEqual(
            tildeInjected,
            ["~/.term-uploads/img-20261223-010203-a4f1.jpg "]
        )

        let hostileTransport = ClosureMediaUploadTransport { _, _, filename, _ in
            "/tmp/\u{03}id\r/\(filename)"
        }
        var hostileInjected: [String] = []
        let hostileCoordinator = MediaUploadCoordinator(
            transport: hostileTransport,
            onInjectTerminalPath: { hostileInjected.append($0) }
        )

        await hostileCoordinator.uploadImageData(sourceBytes, date: fixedDate, randomHex: { "cafe" })

        XCTAssertEqual(
            hostileInjected,
            ["$'/tmp/\\x03id\\x0d/img-20261223-010203-cafe.jpg' "]
        )
        XCTAssertFalse(
            hostileInjected[0].unicodeScalars.contains { scalar in
                switch scalar.value {
                case 0x00...0x1F, 0x7F, 0x80...0x9F:
                    return true
                default:
                    return false
                }
            }
        )
    }

    // MARK: - Helpers

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return calendar.date(from: components)!
    }

    private func makePNGWithEXIF(width: Int, height: Int, dateTimeOriginal: String) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let image = try XCTUnwrap(context.makeImage())
        let mutableData = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil)
        )
        let properties: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: dateTimeOriginal
            ]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return mutableData as Data
    }
}
