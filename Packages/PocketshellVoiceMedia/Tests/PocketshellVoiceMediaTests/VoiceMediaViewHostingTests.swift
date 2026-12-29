import AVFoundation
import CoreGraphics
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import PocketshellVoiceMedia

private struct NonAnimatedHost<Content: View>: View {
    let content: Content

    var body: some View {
        content
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
    }
}

@MainActor
private final class HostedViewHarness<Content: View> {
    let rootView: Content
    let size: CGSize
    let window: UIWindow
    let controller: UIHostingController<NonAnimatedHost<Content>>

    init(rootView: Content, size: CGSize = CGSize(width: 390, height: 844)) {
        self.rootView = rootView
        self.size = size
        self.window = UIWindow(frame: CGRect(origin: .zero, size: size))
        self.window.backgroundColor = UIColor(red: 0.043, green: 0.055, blue: 0.078, alpha: 1.0)
        self.controller = UIHostingController(rootView: NonAnimatedHost(content: rootView))
        self.controller.safeAreaRegions = []
        self.controller.view.frame = self.window.bounds
        self.controller.view.backgroundColor = .clear
        self.window.rootViewController = self.controller
        self.window.makeKeyAndVisible()
        pumpLayout()
    }

    func pumpLayout(duration: TimeInterval = 0.04) {
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
    }

    func fittingSize(width: CGFloat? = nil) -> CGSize {
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        return controller.sizeThatFits(
            in: CGSize(width: width ?? size.width, height: UIView.layoutFittingExpandedSize.height)
        )
    }

    func waitUntilHeight(
        width: CGFloat? = nil,
        timeout: TimeInterval = 1.5,
        matching predicate: (CGFloat) -> Bool
    ) -> CGFloat? {
        let targetWidth = width ?? size.width
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let height = fittingSize(width: targetWidth).height
            if predicate(height) {
                return height
            }
            if Date() >= deadline {
                return nil
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    func renderCGImage(width: CGFloat? = nil) -> CGImage? {
        let targetWidth = width ?? size.width
        let renderer = ImageRenderer(
            content: NonAnimatedHost(content: rootView)
                .frame(width: targetWidth)
                .background(VoiceMediaTheme.obsidianBackground)
        )
        renderer.scale = 2.0
        return renderer.cgImage
    }

    func tearDown() {
        window.isHidden = true
        window.rootViewController = nil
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

        let capsuleView = VoiceCapsuleView(stateMachine: stateMachine)
        let harness = HostedViewHarness(
            rootView: capsuleView,
            size: CGSize(width: 390, height: 220)
        )
        defer { harness.tearDown() }

        // Idle state collapses cleanly with no active accessibility controls.
        let idleHeight = try XCTUnwrap(harness.waitUntilHeight { $0 <= 1 })
        XCTAssertLessThanOrEqual(idleHeight, 1)
        XCTAssertTrue(capsuleView.accessibilityDescriptors.isEmpty)

        // Start listening without transcript: compact mini-bar mounts (<= 56pt), commit buttons disabled.
        await stateMachine.startListening()
        stateMachine.updateAudioLevel(0.65)

        let listeningHeight = try XCTUnwrap(harness.waitUntilHeight { $0 >= 36 && $0 <= 56 })
        XCTAssertGreaterThanOrEqual(listeningHeight, 36)
        XCTAssertLessThanOrEqual(listeningHeight, 56)
        XCTAssertEqual(capsuleView.statusText, "Speak now")
        XCTAssertNil(capsuleView.transcriptPillText)

        let listeningDescriptors = capsuleView.accessibilityDescriptors
        let cancelDescriptor = try XCTUnwrap(listeningDescriptors.first { $0.identifier == "voice.capsule.cancel" })
        let pauseDescriptor = try XCTUnwrap(listeningDescriptors.first { $0.identifier == "voice.capsule.pauseResume" })
        let disabledInsertOnly = try XCTUnwrap(listeningDescriptors.first { $0.identifier == "voice.capsule.insertOnly" })
        let disabledInsertEnter = try XCTUnwrap(listeningDescriptors.first { $0.identifier == "voice.capsule.insertAndEnter" })
        XCTAssertEqual(cancelDescriptor.label, "Cancel voice input")
        XCTAssertTrue(cancelDescriptor.isEnabled)
        XCTAssertEqual(pauseDescriptor.label, "Pause voice input")
        XCTAssertTrue(pauseDescriptor.isEnabled)
        XCTAssertEqual(disabledInsertOnly.label, "Insert transcript without Enter")
        XCTAssertFalse(disabledInsertOnly.isEnabled)
        XCTAssertEqual(disabledInsertEnter.label, "Insert transcript and press Enter")
        XCTAssertFalse(disabledInsertEnter.isEnabled)
        XCTAssertNil(listeningDescriptors.first { $0.identifier == "voice.capsule.transcriptPill" })
        XCTAssertNil(listeningDescriptors.first { $0.identifier == "voice.capsule.toggleExpand" })

        let listeningImage = try XCTUnwrap(harness.renderCGImage())
        XCTAssertTrue(imageContainsAccent(listeningImage, match: Self.isCoralAccent))

        // Populate partial transcript -> compact preview strip appears inside the unified mini-card.
        stateMachine.updatePartial("git status")

        let withPillHeight = try XCTUnwrap(harness.waitUntilHeight { $0 > listeningHeight + 16 })
        XCTAssertGreaterThan(withPillHeight, listeningHeight + 16)
        XCTAssertLessThanOrEqual(withPillHeight, 95)

        let activeDescriptors = capsuleView.accessibilityDescriptors
        let transcriptPill = try XCTUnwrap(activeDescriptors.first { $0.identifier == "voice.capsule.transcriptPill" })
        XCTAssertEqual(transcriptPill.label, "Live voice transcript")
        XCTAssertEqual(transcriptPill.value, "git status")
        let expandDescriptor = try XCTUnwrap(activeDescriptors.first { $0.identifier == "voice.capsule.toggleExpand" })
        XCTAssertEqual(expandDescriptor.label, "Expand live transcript")
        XCTAssertTrue(expandDescriptor.isEnabled)

        let enabledInsertOnly = try XCTUnwrap(activeDescriptors.first { $0.identifier == "voice.capsule.insertOnly" })
        let enabledInsertEnter = try XCTUnwrap(activeDescriptors.first { $0.identifier == "voice.capsule.insertAndEnter" })
        XCTAssertTrue(enabledInsertOnly.isEnabled)
        XCTAssertTrue(enabledInsertEnter.isEnabled)

        let activeImage = try XCTUnwrap(harness.renderCGImage())
        XCTAssertTrue(imageContainsAccent(activeImage, match: Self.isCoralAccent))
        XCTAssertTrue(imageContainsAccent(activeImage, match: Self.isMintAccent))

        // Trigger ✓ insert-only action -> commits without Enter and collapses capsule to idle.
        XCTAssertEqual(capsuleView.performInsertOnly(), VoiceCommitEvent(text: "git status", sendEnter: false))
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= 1 })
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "git status", sendEnter: false)])
        XCTAssertEqual(stateMachine.state, .idle)

        // Start again and trigger mint ↵ insert+Enter action.
        await stateMachine.startListening()
        stateMachine.updatePartial("ls -la")
        XCTAssertNotNil(harness.waitUntilHeight { $0 >= 60 })

        XCTAssertEqual(capsuleView.performInsertAndEnter(), VoiceCommitEvent(text: "ls -la", sendEnter: true))
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= 1 })
        XCTAssertEqual(committed.last, VoiceCommitEvent(text: "ls -la", sendEnter: true))
        XCTAssertEqual(committed.last?.terminalPayload, "ls -la\r")
        XCTAssertEqual(stateMachine.state, .idle)

        // Start again and trigger ✕ cancel action -> transcript discarded, nothing committed.
        let countBeforeCancel = committed.count
        await stateMachine.startListening()
        stateMachine.updatePartial("rm -rf /tmp/oops")
        XCTAssertNotNil(harness.waitUntilHeight { $0 >= 60 })

        capsuleView.performCancel()
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= 1 })
        XCTAssertEqual(committed.count, countBeforeCancel)
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertEqual(stateMachine.transcript, "")
    }

    func testVoiceCapsuleMiniPopupStaysCompactForLongTranscriptAndSupportsExpandCollapse() async throws {
        let stateMachine = VoiceSessionStateMachine(haptics: NoOpVoiceHaptics())
        let capsuleView = VoiceCapsuleView(stateMachine: stateMachine)
        let harness = HostedViewHarness(
            rootView: capsuleView,
            size: CGSize(width: 390, height: 320)
        )
        defer { harness.tearDown() }

        await stateMachine.startListening()

        let longTranscript = Array(
            repeating: "Inspect the server error logs and verify that the background worker restarted cleanly.",
            count: 6
        ).joined(separator: " ")
        stateMachine.updatePartial(longTranscript)

        // Default compact mini pop-up caps transcript height (~2 lines) so total height stays <= 110pt
        // even for a 6-sentence dictation, leaving the terminal underneath easy to read and scroll.
        let compactHeight = try XCTUnwrap(harness.waitUntilHeight { $0 >= 68 && $0 <= 110 })
        XCTAssertLessThanOrEqual(compactHeight, 110)
        XCTAssertFalse(capsuleView.isExpanded)
        XCTAssertEqual(capsuleView.toggleExpandAccessibilityLabel, "Expand live transcript")

        // Tapping the expand chevron opens the full scrollable transcript inspector.
        capsuleView.performToggleExpanded()
        XCTAssertTrue(capsuleView.isExpanded)
        XCTAssertEqual(capsuleView.toggleExpandAccessibilityLabel, "Collapse live transcript")
        let expandedHeight = try XCTUnwrap(harness.waitUntilHeight { $0 > compactHeight + 40 })
        XCTAssertGreaterThan(expandedHeight, compactHeight + 40)

        // Tapping again collapses smoothly back to the compact mini footprint.
        capsuleView.performToggleExpanded()
        XCTAssertFalse(capsuleView.isExpanded)
        let recollapsedHeight = try XCTUnwrap(harness.waitUntilHeight { $0 <= 110 })
        XCTAssertLessThanOrEqual(recollapsedHeight, 110)

        // Expanding and committing resets expansion state for the next session.
        capsuleView.performToggleExpanded()
        XCTAssertTrue(stateMachine.isTranscriptExpanded)
        _ = capsuleView.performInsertOnly()
        XCTAssertFalse(stateMachine.isTranscriptExpanded)
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= 1 })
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

        let capsuleView = VoiceCapsuleView(stateMachine: stateMachine)
        let harness = HostedViewHarness(
            rootView: capsuleView,
            size: CGSize(width: 390, height: 200)
        )
        defer { harness.tearDown() }

        await stateMachine.startListening()

        XCTAssertEqual(stateMachine.state, .error(.microphonePermissionDenied))
        let errorHeight = try XCTUnwrap(harness.waitUntilHeight { $0 > 30 })
        XCTAssertGreaterThan(errorHeight, 30)

        let descriptors = capsuleView.accessibilityDescriptors
        let errorDescriptor = try XCTUnwrap(descriptors.first { $0.identifier == "voice.capsule.errorMessage" })
        XCTAssertTrue(errorDescriptor.label.contains("Microphone access is denied"))
        let dismissDescriptor = try XCTUnwrap(descriptors.first { $0.identifier == "voice.capsule.dismissError" })
        XCTAssertEqual(dismissDescriptor.label, "Dismiss voice error")
        XCTAssertNil(descriptors.first { $0.identifier == "voice.capsule.cancel" })

        let errorImage = try XCTUnwrap(harness.renderCGImage())
        XCTAssertTrue(imageContainsAccent(errorImage, match: Self.isCoralAccent))

        capsuleView.performDismissError()
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= 1 })
        XCTAssertTrue(capsuleView.accessibilityDescriptors.isEmpty)
    }

    // MARK: - VoicePushToTalkButton (Tap-to-Speak)

    func testVoiceTapToSpeakButtonStartsHandsFreeCapsuleAndSupportsCommitOrToggleCancel() async throws {
        var committed: [VoiceCommitEvent] = []
        var beforeStartCount = 0
        let stateMachine = VoiceSessionStateMachine(
            haptics: NoOpVoiceHaptics(),
            autoEnterEnabled: false,
            onCommit: { committed.append($0) }
        )

        let capsuleView = VoiceCapsuleView(stateMachine: stateMachine)
        let micButton = VoicePushToTalkButton(
            stateMachine: stateMachine,
            onBeforeStart: { beforeStartCount += 1 }
        )
        let combinedView = VStack(spacing: 16) {
            capsuleView
            micButton
        }
        let harness = HostedViewHarness(
            rootView: combinedView,
            size: CGSize(width: 390, height: 280)
        )
        defer { harness.tearDown() }

        XCTAssertEqual(VoicePushToTalkButton.Accessibility.identifier, "voice.tapToSpeak.button")
        XCTAssertEqual(micButton.accessibilityLabelText, "Tap to speak")

        let idleHeight = try XCTUnwrap(harness.waitUntilHeight { $0 >= 44 })
        XCTAssertGreaterThanOrEqual(idleHeight, 44)

        let idleButtonImage = try XCTUnwrap(renderCGImage(of: micButton, width: 64))
        XCTAssertFalse(imageContainsAccent(idleButtonImage, match: Self.isCoralAccent))

        // Flow 1: single tap starts non-push-to-talk listening -> capsule opens -> speak -> tap ✓ insert.
        await micButton.performTap()
        XCTAssertEqual(beforeStartCount, 1)
        XCTAssertEqual(stateMachine.state, .listening)
        XCTAssertFalse(stateMachine.isPushToTalkActive)
        XCTAssertEqual(micButton.accessibilityLabelText, "Stop voice input")

        let listeningButtonImage = try XCTUnwrap(renderCGImage(of: micButton, width: 64))
        XCTAssertTrue(imageContainsAccent(listeningButtonImage, match: Self.isCoralAccent))

        stateMachine.updatePartial("git diff")
        let expandedHeight = try XCTUnwrap(harness.waitUntilHeight { $0 > idleHeight + 50 })
        XCTAssertGreaterThan(expandedHeight, idleHeight + 50)
        XCTAssertEqual(capsuleView.statusText, "Speak now")
        XCTAssertEqual(capsuleView.transcriptPillText, "git diff")

        // Tap ✓ to insert without Enter and dismiss capsule.
        XCTAssertEqual(capsuleView.performInsertOnly(), VoiceCommitEvent(text: "git diff", sendEnter: false))
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= idleHeight + 1 })
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "git diff", sendEnter: false)])
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertEqual(micButton.accessibilityLabelText, "Tap to speak")

        // Flow 2: single tap -> speak -> tap ↵ inserts with Enter (\r) and dismisses capsule.
        await micButton.performTap()
        XCTAssertEqual(beforeStartCount, 2)
        XCTAssertEqual(stateMachine.state, .listening)
        XCTAssertFalse(stateMachine.isPushToTalkActive)

        stateMachine.updatePartial("pytest -q")
        XCTAssertNotNil(harness.waitUntilHeight { $0 > idleHeight + 50 })
        XCTAssertEqual(capsuleView.performInsertAndEnter(), VoiceCommitEvent(text: "pytest -q", sendEnter: true))
        XCTAssertEqual(committed.last?.terminalPayload, "pytest -q\r")
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= idleHeight + 1 })

        // Flow 3: single tap -> speak -> tap ✕ cancels and dismisses capsule without committing.
        await micButton.performTap()
        XCTAssertEqual(beforeStartCount, 3)
        stateMachine.updatePartial("rm -rf /tmp/nope")
        XCTAssertNotNil(harness.waitUntilHeight { $0 > idleHeight + 50 })

        capsuleView.performCancel()
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertEqual(committed.count, 2)
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= idleHeight + 1 })

        // Flow 4: tapping mic button again while listening cancels and dismisses cleanly.
        await micButton.performTap()
        XCTAssertEqual(beforeStartCount, 4)
        XCTAssertEqual(stateMachine.state, .listening)
        stateMachine.updatePartial("partial draft")
        XCTAssertNotNil(harness.waitUntilHeight { $0 > idleHeight + 50 })

        await micButton.performTap()
        XCTAssertEqual(beforeStartCount, 4)
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertEqual(stateMachine.transcript, "")
        XCTAssertEqual(committed.count, 2)
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= idleHeight + 1 })
    }

    // MARK: - MediaIntakeSheet

    func testMediaIntakeSheetVisibilityAndClipboardRouting() async throws {
        let transport = ImmediateMockTransport()
        var injectedPaths: [String] = []
        let coordinator = MediaUploadCoordinator(
            transport: transport,
            configuration: MediaUploadConfiguration(remoteDirectory: "/home/devuser/.term-uploads"),
            onInjectTerminalPath: { injectedPaths.append($0) }
        )

        // 1. Clipboard empty & camera unavailable -> only Photo Library row visible.
        let emptyClipboard = StubClipboardProvider(hasImage: false, data: nil)
        let minimalSheet = MediaIntakeSheet(
            coordinator: coordinator,
            clipboardProvider: emptyClipboard,
            isCameraAvailable: false
        )
        let minimalHarness = HostedViewHarness(
            rootView: minimalSheet,
            size: CGSize(width: 390, height: 420)
        )
        let minimalHeight = try XCTUnwrap(minimalHarness.waitUntilHeight { $0 > 100 })
        XCTAssertEqual(minimalSheet.visibleRowIdentifiers, ["media.intake.photoLibrary"])

        var dismissedOnEmptyClipboard = false
        minimalSheet.performClipboardPaste(onDismiss: { dismissedOnEmptyClipboard = true })
        XCTAssertTrue(dismissedOnEmptyClipboard)
        XCTAssertEqual(coordinator.state, .failed(message: "Clipboard no longer contains readable image data."))
        coordinator.dismiss()
        minimalHarness.tearDown()

        // 2. Clipboard has image & camera available -> all three rows visible and clipboard upload routes end-to-end.
        let samplePNG = try makeTinyPNGData()
        let populatedClipboard = StubClipboardProvider(hasImage: true, data: samplePNG)
        let fullSheet = MediaIntakeSheet(
            coordinator: coordinator,
            clipboardProvider: populatedClipboard,
            isCameraAvailable: true
        )
        let fullHarness = HostedViewHarness(
            rootView: fullSheet,
            size: CGSize(width: 390, height: 480)
        )
        defer { fullHarness.tearDown() }

        let fullHeight = try XCTUnwrap(fullHarness.waitUntilHeight { $0 > minimalHeight + 80 })
        XCTAssertGreaterThan(fullHeight, minimalHeight + 80)
        XCTAssertEqual(
            fullSheet.visibleRowIdentifiers,
            ["media.intake.clipboard", "media.intake.photoLibrary", "media.intake.camera"]
        )

        let fullSheetImage = try XCTUnwrap(fullHarness.renderCGImage())
        XCTAssertTrue(imageContainsAccent(fullSheetImage, match: Self.isMintAccent))

        // Trigger clipboard paste action -> converts JPEG, uploads via SFTP transport, injects terminal path.
        var dismissedOnClipboardPaste = false
        fullSheet.performClipboardPaste(onDismiss: { dismissedOnClipboardPaste = true })
        XCTAssertTrue(dismissedOnClipboardPaste)
        await waitUntil {
            if case .succeeded = coordinator.state { return true }
            return false
        }

        XCTAssertEqual(populatedClipboard.readCallCount, 1)
        let uploadedCount = await transport.uploadedFilenames.count
        XCTAssertEqual(uploadedCount, 1)
        XCTAssertEqual(injectedPaths.count, 1)
        XCTAssertTrue(injectedPaths[0].hasPrefix("/home/devuser/.term-uploads/img-"))
        XCTAssertTrue(injectedPaths[0].hasSuffix(".jpg "))

        // Selecting camera on a device without hardware camera (e.g. iOS Simulator) surfaces explicit failure without crashing.
        coordinator.dismiss()
        var presentedCamera = false
        var dismissedCamera = false
        fullSheet.performCameraSelection(
            isHardwareCameraAvailable: false,
            onPresentCamera: { presentedCamera = true },
            onDismiss: { dismissedCamera = true }
        )
        XCTAssertFalse(presentedCamera)
        XCTAssertTrue(dismissedCamera)
        XCTAssertEqual(coordinator.state, .failed(message: "Camera is not available on this device."))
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
            configuration: MediaUploadConfiguration(remoteDirectory: "/home/devuser/.term-uploads")
        )

        let banner = UploadProgressBanner(coordinator: coordinator)
        let harness = HostedViewHarness(
            rootView: banner,
            size: CGSize(width: 390, height: 140)
        )
        defer { harness.tearDown() }

        // Idle state collapses cleanly with no active accessibility summary.
        XCTAssertNotNil(harness.waitUntilHeight { $0 <= 1 })
        XCTAssertNil(banner.activeAccessibilityIdentifier)
        XCTAssertNil(banner.accessibilitySummary)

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

        let uploadingHeight = try XCTUnwrap(harness.waitUntilHeight { $0 > 35 })
        XCTAssertGreaterThan(uploadingHeight, 35)
        XCTAssertEqual(banner.activeAccessibilityIdentifier, "media.upload.uploading")
        let uploadingSummary = try XCTUnwrap(banner.accessibilitySummary)
        XCTAssertTrue(uploadingSummary.contains("a4f1.jpg"))
        XCTAssertTrue(uploadingSummary.contains("65 percent"))

        let uploadingImage = try XCTUnwrap(harness.renderCGImage())
        XCTAssertTrue(imageContainsAccent(uploadingImage, match: Self.isMintAccent))

        await gate.release()
        await uploadTask.value
        XCTAssertEqual(banner.activeAccessibilityIdentifier, "media.upload.succeeded")
        XCTAssertNotNil(harness.waitUntilHeight { $0 > 30 })

        // Explicit non-silent SFTP failure renders coral-red error banner with full reason & dismiss action.
        let failingCoordinator = MediaUploadCoordinator(
            transport: FailingMockTransport(message: "SFTP subsystem refused on port 22")
        )
        let errorBanner = UploadProgressBanner(coordinator: failingCoordinator)
        let errorHarness = HostedViewHarness(
            rootView: errorBanner,
            size: CGSize(width: 390, height: 160)
        )
        defer { errorHarness.tearDown() }

        await failingCoordinator.uploadImageData(samplePNG)

        let errorHeight = try XCTUnwrap(errorHarness.waitUntilHeight { $0 > 30 })
        XCTAssertGreaterThan(errorHeight, 30)
        XCTAssertEqual(errorBanner.activeAccessibilityIdentifier, "media.upload.failed")
        XCTAssertEqual(errorBanner.accessibilitySummary, "SFTP upload failed: SFTP subsystem refused on port 22")
        XCTAssertEqual(UploadProgressBanner.AccessibilityID.dismiss, "media.upload.dismiss")
        XCTAssertEqual(UploadProgressBanner.dismissAccessibilityLabel, "Dismiss upload banner")

        let errorImage = try XCTUnwrap(errorHarness.renderCGImage())
        XCTAssertTrue(imageContainsAccent(errorImage, match: Self.isCoralAccent))

        errorBanner.performDismiss()
        XCTAssertEqual(failingCoordinator.state, .idle)
        XCTAssertNil(errorBanner.activeAccessibilityIdentifier)
        XCTAssertNotNil(errorHarness.waitUntilHeight { $0 <= 1 })
    }

    func testMultiPhotoIntakeAndBatchProgressBannerHostingWithPartialFailure() async throws {
        XCTAssertEqual(MediaIntakeSheet.maxPhotoSelectionCount, 10)

        let secondImageGate = BannerUploadGate()
        let attemptCounter = HostingAttemptCounter()
        let batchTransport = ClosureMediaUploadTransport { _, remoteDir, filename, onProgress in
            let index = await attemptCounter.next()
            onProgress(0.6)
            if index == 2 {
                await secondImageGate.wait()
            }
            onProgress(1.0)
            return "\(remoteDir)/\(filename)"
        }

        var injectedPaths: [String] = []
        let coordinator = MediaUploadCoordinator(
            transport: batchTransport,
            configuration: MediaUploadConfiguration(remoteDirectory: "/home/devuser/.term-uploads"),
            onInjectTerminalPath: { injectedPaths.append($0) }
        )

        let intakeSheet = MediaIntakeSheet(
            coordinator: coordinator,
            clipboardProvider: StubClipboardProvider(hasImage: false, data: nil),
            isCameraAvailable: false
        )
        let banner = UploadProgressBanner(coordinator: coordinator)
        let bannerHarness = HostedViewHarness(
            rootView: banner,
            size: CGSize(width: 390, height: 160)
        )
        defer { bannerHarness.tearDown() }

        let samplePNG = try makeTinyPNGData()
        var dismissed = false
        let batchTask = Task {
            await intakeSheet.performPhotoBatchUpload(
                [samplePNG, samplePNG, samplePNG],
                onDismiss: { dismissed = true }
            )
        }

        await waitUntil {
            coordinator.batchProgress?.currentIndex == 2
                && coordinator.batchProgress?.totalCount == 3
                && coordinator.state.isUploading
        }
        XCTAssertTrue(dismissed)

        let uploadingSummary = try XCTUnwrap(banner.accessibilitySummary)
        XCTAssertTrue(uploadingSummary.contains("Uploading 2 of 3"))
        let batchUploadingHeight = try XCTUnwrap(bannerHarness.waitUntilHeight { $0 > 35 })
        XCTAssertGreaterThan(batchUploadingHeight, 35)

        await secondImageGate.release()
        await batchTask.value

        XCTAssertEqual(banner.activeAccessibilityIdentifier, "media.upload.succeeded")
        XCTAssertEqual(banner.accessibilitySummary, "3 images uploaded & paths inserted")
        XCTAssertEqual(injectedPaths.count, 1)
        let pathTokens = injectedPaths[0].split(separator: " ")
        XCTAssertEqual(pathTokens.count, 3)
        XCTAssertTrue(injectedPaths[0].hasSuffix(" "))

        // Partial failure renders coral error banner while still injecting succeeded paths.
        let partialCounter = HostingAttemptCounter()
        let partialTransport = ClosureMediaUploadTransport { _, remoteDir, filename, onProgress in
            let index = await partialCounter.next()
            onProgress(0.5)
            if index == 2 {
                throw FailingHostingSFTPError.refused("Remote write denied")
            }
            onProgress(1.0)
            return "\(remoteDir)/\(filename)"
        }
        var partialInjected: [String] = []
        let partialCoordinator = MediaUploadCoordinator(
            transport: partialTransport,
            configuration: MediaUploadConfiguration(remoteDirectory: "/home/devuser/.term-uploads"),
            onInjectTerminalPath: { partialInjected.append($0) }
        )
        let partialBanner = UploadProgressBanner(coordinator: partialCoordinator)
        let partialHarness = HostedViewHarness(
            rootView: partialBanner,
            size: CGSize(width: 390, height: 160)
        )
        defer { partialHarness.tearDown() }

        await partialCoordinator.uploadImageBatch([samplePNG, samplePNG])
        XCTAssertEqual(partialInjected.count, 1)
        XCTAssertEqual(partialBanner.activeAccessibilityIdentifier, "media.upload.failed")
        let partialSummary = try XCTUnwrap(partialBanner.accessibilitySummary)
        XCTAssertTrue(partialSummary.contains("1 of 2"))
        XCTAssertTrue(partialSummary.contains("Remote write denied"))
        let partialImage = try XCTUnwrap(partialHarness.renderCGImage())
        XCTAssertTrue(imageContainsAccent(partialImage, match: Self.isCoralAccent))

        var dismissedAllLoadFailed = false
        await intakeSheet.performPhotoBatchUpload(
            [],
            preFailureReasons: [
                "Photo Library error: iCloud download timed out",
                "Could not load raw image data from Photo Library."
            ],
            onDismiss: { dismissedAllLoadFailed = true }
        )
        XCTAssertTrue(dismissedAllLoadFailed)
        XCTAssertEqual(
            coordinator.batchProgress,
            MediaUploadBatchProgress(currentIndex: 2, totalCount: 2, completedCount: 0, failedCount: 2)
        )
        XCTAssertEqual(
            coordinator.state,
            .failed(message: "Failed to load 2 of 2 images: Photo Library error: iCloud download timed out")
        )

        var dismissedEmptySelection = false
        await intakeSheet.performPhotoBatchUpload(
            [],
            preFailureReasons: [],
            onDismiss: { dismissedEmptySelection = true }
        )
        XCTAssertTrue(dismissedEmptySelection)
        XCTAssertNil(coordinator.batchProgress)
        XCTAssertEqual(
            coordinator.state,
            .failed(message: "Could not load raw image data from Photo Library.")
        )
    }

    // MARK: - Helpers

    private static func isMintAccent(r: Int, g: Int, b: Int) -> Bool {
        g > r + 40 && g > b + 20
    }

    private static func isCoralAccent(r: Int, g: Int, b: Int) -> Bool {
        r > g + 40 && r > b + 40
    }

    private func renderCGImage<V: View>(of view: V, width: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(
            content: NonAnimatedHost(content: view)
                .frame(width: width)
                .background(VoiceMediaTheme.obsidianBackground)
        )
        renderer.scale = 2.0
        return renderer.cgImage
    }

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
        _ cgImage: CGImage,
        match: (Int, Int, Int) -> Bool
    ) -> Bool {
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

private actor HostingAttemptCounter {
    private var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}
