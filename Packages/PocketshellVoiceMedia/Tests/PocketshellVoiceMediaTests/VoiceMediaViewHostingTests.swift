import AVFoundation
import CoreGraphics
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import PocketshellVoiceMedia

private struct AccessibilityNodeSnapshot {
    let element: NSObject
    let identifier: String?
    let label: String?
    let value: String?
    let traits: UIAccessibilityTraits
}

@MainActor
private final class HostedViewHarness<Content: View> {
    let window: UIWindow
    let controller: UIHostingController<Content>

    init(rootView: Content, size: CGSize = CGSize(width: 390, height: 844)) {
        self.window = UIWindow(frame: CGRect(origin: .zero, size: size))
        self.window.backgroundColor = UIColor(red: 0.043, green: 0.055, blue: 0.078, alpha: 1.0)
        self.controller = UIHostingController(rootView: rootView)
        self.controller.view.frame = self.window.bounds
        self.controller.view.backgroundColor = .clear
        self.window.rootViewController = self.controller
        self.window.makeKeyAndVisible()
        pumpLayout()
    }

    func pumpLayout(duration: TimeInterval = 0.08) {
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
    }

    func settleAnimations(duration: TimeInterval = 0.65, step: TimeInterval = 0.05) {
        let deadline = Date().addingTimeInterval(duration)
        repeat {
            let nextTick = min(deadline, Date().addingTimeInterval(step))
            pumpLayout(duration: max(0.01, nextTick.timeIntervalSinceNow))
        } while Date() < deadline
    }

    func waitUntilNode(
        identifier: String,
        timeout: TimeInterval = 1.5,
        matching predicate: (AccessibilityNodeSnapshot) -> Bool = { _ in true }
    ) -> AccessibilityNodeSnapshot? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            if let match = accessibilityNodes().first(where: { $0.identifier == identifier && predicate($0) }) {
                return match
            }
            if Date() >= deadline {
                return nil
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
    }

    func waitUntilNode(
        labelContaining substring: String,
        timeout: TimeInterval = 1.5
    ) -> AccessibilityNodeSnapshot? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            if let match = node(labelContaining: substring) {
                return match
            }
            if Date() >= deadline {
                return nil
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
    }

    func waitUntilNoNode(
        identifier: String,
        timeout: TimeInterval = 1.5
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            if node(identifier: identifier) == nil {
                return true
            }
            if Date() >= deadline {
                return false
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
    }

    func fittingSize(width: CGFloat = 390) -> CGSize {
        controller.sizeThatFits(
            in: CGSize(width: width, height: UIView.layoutFittingExpandedSize.height)
        )
    }

    func renderImage() -> UIImage {
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        return renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    func accessibilityNodes() -> [AccessibilityNodeSnapshot] {
        var collected: [AccessibilityNodeSnapshot] = []
        var visited = Set<ObjectIdentifier>()
        collectNodes(from: controller.view, into: &collected, visited: &visited)
        return collected
    }

    func node(identifier: String) -> AccessibilityNodeSnapshot? {
        accessibilityNodes().first { $0.identifier == identifier }
    }

    func node(labelContaining substring: String) -> AccessibilityNodeSnapshot? {
        accessibilityNodes().first { ($0.label ?? "").contains(substring) }
    }

    func tearDown() {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func collectNodes(
        from root: Any,
        into collected: inout [AccessibilityNodeSnapshot],
        visited: inout Set<ObjectIdentifier>
    ) {
        guard let object = root as? NSObject else {
            return
        }
        let id = ObjectIdentifier(object)
        guard visited.insert(id).inserted else {
            return
        }

        let identifier = (object as? any UIAccessibilityIdentification)?.accessibilityIdentifier
        let label = object.accessibilityLabel
        let value = object.accessibilityValue
        if object.isAccessibilityElement || identifier != nil || label != nil {
            collected.append(
                AccessibilityNodeSnapshot(
                    element: object,
                    identifier: identifier,
                    label: label,
                    value: value,
                    traits: object.accessibilityTraits
                )
            )
        }

        if let elements = object.accessibilityElements {
            for child in elements {
                collectNodes(from: child, into: &collected, visited: &visited)
            }
        }

        let count = object.accessibilityElementCount()
        if count > 0 && count != NSNotFound {
            for index in 0..<count {
                if let child = object.accessibilityElement(at: index) {
                    collectNodes(from: child, into: &collected, visited: &visited)
                }
            }
        }

        if let view = object as? UIView {
            for subview in view.subviews {
                collectNodes(from: subview, into: &collected, visited: &visited)
            }
        }
    }
}

@MainActor
private final class StubClipboardProvider: ClipboardImageProvider {
    let imagePresent: Bool
    let dataToReturn: Data?
    private(set) var readCallCount = 0

    init(hasImage: Bool, data: Data?) {
        self.imagePresent = hasImage
        self.dataToReturn = data
    }

    var hasImage: Bool {
        imagePresent
    }

    func readImageData() -> Data? {
        readCallCount += 1
        return dataToReturn
    }
}

private actor ImmediateMockTransport: MediaUploadTransport {
    private(set) var uploadedFilenames: [String] = []
    private(set) var uploadedByteCounts: [Int] = []

    func upload(
        data: Data,
        remoteDirectory: String,
        filename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        uploadedFilenames.append(filename)
        uploadedByteCounts.append(data.count)
        onProgress(0.5)
        onProgress(1.0)
        return "\(remoteDirectory)/\(filename)"
    }
}

private enum FailingHostingSFTPError: LocalizedError, Sendable {
    case refused(String)

    var errorDescription: String? {
        switch self {
        case let .refused(message):
            return message
        }
    }
}

private struct FailingMockTransport: MediaUploadTransport {
    let message: String

    func upload(
        data: Data,
        remoteDirectory: String,
        filename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        throw FailingHostingSFTPError.refused(message)
    }
}

@MainActor
final class VoiceMediaViewHostingTests: XCTestCase {
    // MARK: - VoiceCapsuleView

    func testVoiceCapsuleViewRendersTranscriptPillAccessibilityAndCommitActions() async throws {
        var committed: [VoiceCommitEvent] = []
        let stateMachine = VoiceSessionStateMachine(
            haptics: NoOpVoiceHaptics(),
            onCommit: { committed.append($0) }
        )

        let harness = HostedViewHarness(
            rootView: VoiceCapsuleView(stateMachine: stateMachine),
            size: CGSize(width: 390, height: 220)
        )
        defer { harness.tearDown() }

        // Start listening without transcript: commit buttons must be disabled, cancel enabled.
        await stateMachine.startListening()
        stateMachine.updateAudioLevel(0.65)

        XCTAssertNotNil(harness.waitUntilNode(identifier: "voice.capsule.cancel"))
        XCTAssertGreaterThan(harness.fittingSize().height, 50)
        let disabledInsertOnly = try XCTUnwrap(harness.waitUntilNode(identifier: "voice.capsule.insertOnly"))
        let disabledInsertEnter = try XCTUnwrap(harness.waitUntilNode(identifier: "voice.capsule.insertAndEnter"))
        XCTAssertEqual(disabledInsertOnly.label, "Insert transcript without Enter")
        XCTAssertEqual(disabledInsertEnter.label, "Insert transcript and press Enter")
        XCTAssertTrue(disabledInsertOnly.traits.contains(.notEnabled))
        XCTAssertTrue(disabledInsertEnter.traits.contains(.notEnabled))
        XCTAssertNil(harness.node(identifier: "voice.capsule.transcriptPill"))

        // Populate partial transcript -> floating preview pill appears and commit buttons enable.
        stateMachine.updatePartial("git status")

        let transcriptPill = try XCTUnwrap(
            harness.waitUntilNode(identifier: "voice.capsule.transcriptPill") { $0.value == "git status" }
        )
        XCTAssertEqual(transcriptPill.label, "Live voice transcript")
        XCTAssertEqual(transcriptPill.value, "git status")

        let enabledInsertOnly = try XCTUnwrap(
            harness.waitUntilNode(identifier: "voice.capsule.insertOnly") { !$0.traits.contains(.notEnabled) }
        )
        XCTAssertFalse(enabledInsertOnly.traits.contains(.notEnabled))

        // Activate ✓ insert-only button via accessibility action.
        XCTAssertTrue(enabledInsertOnly.element.accessibilityActivate())
        XCTAssertTrue(harness.waitUntilNoNode(identifier: "voice.capsule.cancel"))

        XCTAssertEqual(committed, [VoiceCommitEvent(text: "git status", sendEnter: false)])
        XCTAssertEqual(stateMachine.state, .idle)

        // Start again and activate mint ↵ insert+Enter button.
        await stateMachine.startListening()
        stateMachine.updatePartial("ls -la")

        let enabledInsertEnter = try XCTUnwrap(
            harness.waitUntilNode(identifier: "voice.capsule.insertAndEnter") { !$0.traits.contains(.notEnabled) }
        )
        XCTAssertFalse(enabledInsertEnter.traits.contains(.notEnabled))
        XCTAssertTrue(enabledInsertEnter.element.accessibilityActivate())
        XCTAssertTrue(harness.waitUntilNoNode(identifier: "voice.capsule.cancel"))

        XCTAssertEqual(committed.last, VoiceCommitEvent(text: "ls -la", sendEnter: true))
        XCTAssertEqual(committed.last?.terminalPayload, "ls -la\r")
        XCTAssertEqual(stateMachine.state, .idle)

        // Start again and activate ✕ cancel button: transcript discarded, nothing committed.
        let countBeforeCancel = committed.count
        await stateMachine.startListening()
        stateMachine.updatePartial("rm -rf /tmp/oops")

        let cancelNode = try XCTUnwrap(harness.waitUntilNode(identifier: "voice.capsule.cancel"))
        XCTAssertEqual(cancelNode.label, "Cancel voice input")
        XCTAssertTrue(cancelNode.element.accessibilityActivate())
        XCTAssertTrue(harness.waitUntilNoNode(identifier: "voice.capsule.cancel"))

        XCTAssertEqual(committed.count, countBeforeCancel)
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertEqual(stateMachine.transcript, "")
    }

    func testVoiceCapsuleViewSurfacesAndDismissesErrorBanner() async throws {
        let deniedBackend = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { false },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in nil },
                makeAudioSession: { DummyNoOpAudioSession() },
                makeAudioEngine: { DummyNoOpAudioEngine() }
            )
        )
        let stateMachine = VoiceSessionStateMachine(
            backend: deniedBackend,
            haptics: NoOpVoiceHaptics()
        )

        let harness = HostedViewHarness(
            rootView: VoiceCapsuleView(stateMachine: stateMachine),
            size: CGSize(width: 390, height: 200)
        )
        defer { harness.tearDown() }

        await stateMachine.startListening()

        XCTAssertEqual(stateMachine.state, .error(.microphonePermissionDenied))
        let errorNode = try XCTUnwrap(harness.waitUntilNode(identifier: "voice.capsule.errorMessage"))
        XCTAssertTrue((errorNode.label ?? "").contains("Microphone access is denied"))

        let dismissNode = try XCTUnwrap(harness.waitUntilNode(identifier: "voice.capsule.dismissError"))
        XCTAssertTrue(dismissNode.element.accessibilityActivate())
        XCTAssertTrue(harness.waitUntilNoNode(identifier: "voice.capsule.errorMessage"))

        XCTAssertEqual(stateMachine.state, .idle)
    }

    // MARK: - VoicePushToTalkButton

    func testVoicePushToTalkButtonHostedWithAutoEnterFalseVsTrue() async throws {
        var committed: [VoiceCommitEvent] = []
        let stateMachine = VoiceSessionStateMachine(
            haptics: NoOpVoiceHaptics(),
            autoEnterEnabled: false,
            onCommit: { committed.append($0) }
        )

        let combinedView = VStack(spacing: 16) {
            VoiceCapsuleView(stateMachine: stateMachine)
            VoicePushToTalkButton(stateMachine: stateMachine)
        }
        let harness = HostedViewHarness(
            rootView: combinedView,
            size: CGSize(width: 390, height: 280)
        )
        defer { harness.tearDown() }

        let pttNode = try XCTUnwrap(harness.waitUntilNode(identifier: "voice.pushToTalk.button"))
        XCTAssertEqual(pttNode.label, "Hold to speak")

        // Case 1: autoEnterEnabled == false -> release keeps capsule in .finalizing for manual review.
        await stateMachine.startListening(pushToTalk: true)
        stateMachine.updatePartial("git diff")
        XCTAssertNotNil(harness.waitUntilNode(identifier: "voice.capsule.transcriptPill") { $0.value == "git diff" })

        XCTAssertNil(stateMachine.endPushToTalk())

        XCTAssertEqual(stateMachine.state, .finalizing)
        XCTAssertTrue(committed.isEmpty)
        XCTAssertNotNil(harness.waitUntilNode(labelContaining: "Review"))
        XCTAssertEqual(harness.waitUntilNode(identifier: "voice.capsule.transcriptPill")?.value, "git diff")

        // Manual ✓ commit from review state inserts without Enter.
        let insertOnly = try XCTUnwrap(
            harness.waitUntilNode(identifier: "voice.capsule.insertOnly") { !$0.traits.contains(.notEnabled) }
        )
        XCTAssertTrue(insertOnly.element.accessibilityActivate())
        XCTAssertTrue(harness.waitUntilNoNode(identifier: "voice.capsule.cancel"))
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "git diff", sendEnter: false)])

        // Case 2: autoEnterEnabled == true -> release auto-commits with Enter (\r) and dismisses capsule.
        stateMachine.autoEnterEnabled = true
        await stateMachine.startListening(pushToTalk: true)
        XCTAssertNotNil(harness.waitUntilNode(labelContaining: "Release to send with Enter"))

        stateMachine.updatePartial("pytest -q")
        XCTAssertNotNil(harness.waitUntilNode(identifier: "voice.capsule.transcriptPill") { $0.value == "pytest -q" })

        let autoCommit = stateMachine.endPushToTalk()

        XCTAssertEqual(autoCommit, VoiceCommitEvent(text: "pytest -q", sendEnter: true))
        XCTAssertEqual(committed.last?.terminalPayload, "pytest -q\r")
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertTrue(harness.waitUntilNoNode(identifier: "voice.capsule.cancel"))
    }

    // MARK: - MediaIntakeSheet

    func testMediaIntakeSheetVisibilityAndClipboardRouting() async throws {
        let transport = ImmediateMockTransport()
        var injectedPaths: [String] = []
        let coordinator = MediaUploadCoordinator(
            transport: transport,
            configuration: MediaUploadConfiguration(remoteDirectory: "/home/cisco/.term-uploads"),
            onInjectTerminalPath: { injectedPaths.append($0) }
        )

        // 1. Clipboard empty & camera unavailable -> only Photo Library row visible.
        let emptyClipboard = StubClipboardProvider(hasImage: false, data: nil)
        let minimalHarness = HostedViewHarness(
            rootView: MediaIntakeSheet(
                coordinator: coordinator,
                clipboardProvider: emptyClipboard,
                isCameraAvailable: false
            ),
            size: CGSize(width: 390, height: 420)
        )
        XCTAssertNotNil(minimalHarness.waitUntilNode(identifier: "media.intake.photoLibrary"))
        let minimalHeight = minimalHarness.fittingSize().height
        XCTAssertNil(minimalHarness.node(identifier: "media.intake.clipboard"))
        XCTAssertNil(minimalHarness.node(identifier: "media.intake.camera"))
        minimalHarness.tearDown()

        // 2. Clipboard has image & camera available -> all three rows visible and clipboard upload routes end-to-end.
        let samplePNG = try makeTinyPNGData()
        let populatedClipboard = StubClipboardProvider(hasImage: true, data: samplePNG)
        let fullHarness = HostedViewHarness(
            rootView: MediaIntakeSheet(
                coordinator: coordinator,
                clipboardProvider: populatedClipboard,
                isCameraAvailable: true
            ),
            size: CGSize(width: 390, height: 480)
        )
        defer { fullHarness.tearDown() }

        let clipboardNode = try XCTUnwrap(fullHarness.waitUntilNode(identifier: "media.intake.clipboard"))
        XCTAssertNotNil(fullHarness.waitUntilNode(identifier: "media.intake.photoLibrary"))
        let initialCameraNode = try XCTUnwrap(fullHarness.waitUntilNode(identifier: "media.intake.camera"))
        XCTAssertGreaterThan(fullHarness.fittingSize().height, minimalHeight)
        XCTAssertTrue((clipboardNode.label ?? "").contains("Paste Image from Clipboard"))
        XCTAssertTrue((initialCameraNode.label ?? "").contains("Take Photo"))

        // Activate clipboard paste button -> converts JPEG, uploads via SFTP transport, injects terminal path.
        XCTAssertTrue(clipboardNode.element.accessibilityActivate())
        await waitUntil {
            if case .succeeded = coordinator.state { return true }
            return false
        }

        XCTAssertEqual(populatedClipboard.readCallCount, 1)
        let uploadedCount = await transport.uploadedFilenames.count
        XCTAssertEqual(uploadedCount, 1)
        XCTAssertEqual(injectedPaths.count, 1)
        XCTAssertTrue(injectedPaths[0].hasPrefix("/home/cisco/.term-uploads/img-"))
        XCTAssertTrue(injectedPaths[0].hasSuffix(".jpg "))

        // Activating camera row on iOS Simulator (no hardware camera) surfaces explicit failure without crashing.
        if !UIImagePickerController.isSourceTypeAvailable(.camera) {
            coordinator.dismiss()
            fullHarness.pumpLayout()
            let cameraNode = try XCTUnwrap(fullHarness.waitUntilNode(identifier: "media.intake.camera"))
            XCTAssertTrue(cameraNode.element.accessibilityActivate())
            fullHarness.pumpLayout()
            XCTAssertEqual(coordinator.state, .failed(message: "Camera is not available on this device."))
        }
    }

    // MARK: - UploadProgressBanner

    func testUploadProgressBannerRendersProgressAndNonSilentCoralErrorWithDismiss() async throws {
        let gate = BannerUploadGate()
        let progressTransport = ClosureMediaUploadTransport { _, remoteDir, filename, onProgress in
            onProgress(0.65)
            await gate.wait()
            onProgress(1.0)
            return "\(remoteDir)/\(filename)"
        }
        let coordinator = MediaUploadCoordinator(
            transport: progressTransport,
            configuration: MediaUploadConfiguration(remoteDirectory: "/home/cisco/.term-uploads")
        )

        let harness = HostedViewHarness(
            rootView: UploadProgressBanner(coordinator: coordinator),
            size: CGSize(width: 390, height: 140)
        )
        defer { harness.tearDown() }

        // Idle state shows no banner elements.
        XCTAssertNil(harness.node(identifier: "media.upload.uploading"))
        XCTAssertNil(harness.node(identifier: "media.upload.failed"))

        // Uploading state exposes live filename + percentage and renders mint-green accent pixels.
        let samplePNG = try makeTinyPNGData()
        let fixedDate = Date(timeIntervalSince1970: 1_798_000_000)
        let uploadTask = Task {
            await coordinator.uploadImageData(samplePNG, date: fixedDate, randomHex: { "a4f1" })
        }

        await waitUntil {
            if case let .uploading(progress, _) = coordinator.state, progress >= 0.65 {
                return true
            }
            return false
        }

        let uploadingNode = try XCTUnwrap(
            harness.waitUntilNode(identifier: "media.upload.uploading") {
                ($0.label ?? "").contains("65 percent")
            }
        )
        XCTAssertTrue((uploadingNode.label ?? "").contains("a4f1.jpg"))
        XCTAssertTrue((uploadingNode.label ?? "").contains("65 percent"))
        harness.settleAnimations()
        let uploadingImage = harness.renderImage()
        XCTAssertTrue(imageContainsAccent(uploadingImage, match: { r, g, b in g > r + 40 && g > b + 20 }))

        await gate.release()
        await uploadTask.value
        XCTAssertNotNil(harness.waitUntilNode(identifier: "media.upload.succeeded"))
        XCTAssertTrue(harness.waitUntilNoNode(identifier: "media.upload.uploading"))

        // Explicit non-silent SFTP failure renders coral-red error banner with full reason & dismiss button.
        let failingCoordinator = MediaUploadCoordinator(
            transport: FailingMockTransport(message: "SFTP subsystem refused on port 22")
        )
        let errorHarness = HostedViewHarness(
            rootView: UploadProgressBanner(coordinator: failingCoordinator),
            size: CGSize(width: 390, height: 160)
        )
        defer { errorHarness.tearDown() }

        await failingCoordinator.uploadImageData(samplePNG)

        let failedNode = try XCTUnwrap(errorHarness.waitUntilNode(identifier: "media.upload.failed"))
        XCTAssertEqual(failedNode.label, "SFTP upload failed: SFTP subsystem refused on port 22")

        errorHarness.settleAnimations()
        let errorImage = errorHarness.renderImage()
        XCTAssertTrue(imageContainsAccent(errorImage, match: { r, g, b in r > g + 40 && r > b + 40 }))

        let dismissNode = try XCTUnwrap(errorHarness.waitUntilNode(identifier: "media.upload.dismiss"))
        XCTAssertEqual(dismissNode.label, "Dismiss upload banner")
        XCTAssertTrue(dismissNode.element.accessibilityActivate())
        XCTAssertTrue(errorHarness.waitUntilNoNode(identifier: "media.upload.failed"))
        XCTAssertEqual(failingCoordinator.state, .idle)
    }

    // MARK: - Helpers

    private func makeTinyPNGData() throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 64,
                height: 64,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(red: 0.43, green: 0.95, blue: 0.65, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let cgImage = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func imageContainsAccent(
        _ image: UIImage,
        match: (Int, Int, Int) -> Bool
    ) -> Bool {
        guard let cgImage = image.cgImage else {
            return false
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            return false
        }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[offset])
            let g = Int(pixels[offset + 1])
            let b = Int(pixels[offset + 2])
            if match(r, g, b) {
                return true
            }
        }
        return false
    }

    private func waitUntil(
        maxAttempts: Int = 200,
        file: StaticString = #filePath,
        line: UInt = #line,
        condition: () async -> Bool
    ) async {
        for _ in 0..<maxAttempts {
            if await condition() {
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Timed out waiting for condition", file: file, line: line)
    }
}

private final class DummyNoOpAudioSession: SpeechAudioSessionProtocol, Sendable {
    func configureAndActivate() throws {}
    func deactivate() throws {}
}

private final class DummyNoOpAudioEngine: SpeechAudioEngineProtocol, Sendable {
    var isRunning: Bool { false }
    var inputFormat: AVAudioFormat? { nil }
    func installInputTap(bufferSize: AVAudioFrameCount, format: AVAudioFormat, block: @escaping (AVAudioPCMBuffer) -> Void) {}
    func removeInputTap() {}
    func prepare() {}
    func start() throws {}
    func stop() {}
}

private actor BannerUploadGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if released { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}
