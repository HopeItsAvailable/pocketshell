import CoreGraphics
import XCTest
@testable import PocketshellVoiceMedia

private actor MockSpeechBackend: SpeechRecognitionBackendProtocol {
    var permissionResult: VoicePermissionStatus = .authorized
    var startError: (any Error)?
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var cancelCallCount = 0
    private var eventHandler: (@Sendable (SpeechBackendEvent) -> Void)?

    func setPermissionResult(_ status: VoicePermissionStatus) {
        permissionResult = status
    }

    func setStartError(_ error: (any Error)?) {
        startError = error
    }

    func requestPermissions() async -> VoicePermissionStatus {
        permissionResult
    }

    func startRecognition(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) async throws {
        startCallCount += 1
        if let startError {
            throw startError
        }
        eventHandler = onEvent
    }

    func stopRecognition() async {
        stopCallCount += 1
        eventHandler = nil
    }

    func cancelRecognition() async {
        cancelCallCount += 1
        eventHandler = nil
    }

    func emit(_ event: SpeechBackendEvent) {
        eventHandler?(event)
    }
}

@MainActor
final class VoiceSessionStateMachineTests: XCTestCase {
    func testMicrophonePermissionDeniedSurfacesErrorWithoutStartingRecognition() async {
        let backend = MockSpeechBackend()
        await backend.setPermissionResult(.microphoneDenied)
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        await machine.startListening()

        XCTAssertEqual(machine.state, .error(.microphonePermissionDenied))
        let startCalls = await backend.startCallCount
        XCTAssertEqual(startCalls, 0)
        XCTAssertFalse(machine.isPushToTalkActive)
    }

    func testSpeechPermissionDeniedSurfacesErrorWithoutStartingRecognition() async {
        let backend = MockSpeechBackend()
        await backend.setPermissionResult(.speechDenied)
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        await machine.startListening()

        XCTAssertEqual(machine.state, .error(.speechPermissionDenied))
        let startCalls = await backend.startCallCount
        XCTAssertEqual(startCalls, 0)
    }

    func testOnDeviceUnavailableErrorSurfacesClearDiagnosticAndDismissesToIdle() async {
        let backend = MockSpeechBackend()
        let expectedError = VoiceError.onDeviceRecognitionUnavailable(localeIdentifier: "en_US")
        await backend.setStartError(expectedError)
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        await machine.startListening()

        XCTAssertEqual(machine.state, .error(expectedError))
        XCTAssertTrue(expectedError.localizedDescription.contains("en_US"))

        machine.dismissError()
        XCTAssertEqual(machine.state, .idle)
    }

    func testPartialAndFinalTranscriptCommitInsertOnlyHasNoCarriageReturn() async {
        let backend = MockSpeechBackend()
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            onCommit: { committed.append($0) }
        )

        await machine.startListening()
        XCTAssertEqual(machine.state, .listening)

        machine.updatePartial("git status")
        XCTAssertEqual(machine.transcript, "git status")
        machine.updateFinal("git status --short")
        XCTAssertEqual(machine.transcript, "git status --short")

        let event = machine.commitInsertOnly()

        XCTAssertEqual(event, VoiceCommitEvent(text: "git status --short", sendEnter: false))
        XCTAssertEqual(event?.terminalPayload, "git status --short")
        XCTAssertEqual(event?.terminalPayload.hasSuffix("\r"), false)
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "git status --short", sendEnter: false)])
        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.transcript, "")

        await waitUntil { await backend.stopCallCount == 1 }
    }

    func testCommitInsertAndEnterAppendsCarriageReturn() async {
        let backend = MockSpeechBackend()
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            onCommit: { committed.append($0) }
        )

        await machine.startListening()
        machine.updatePartial("  ls -la  ")

        let event = machine.commitInsertAndEnter()

        XCTAssertEqual(event, VoiceCommitEvent(text: "ls -la", sendEnter: true))
        XCTAssertEqual(event?.terminalPayload, "ls -la\r")
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "ls -la", sendEnter: true)])
        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.transcript, "")

        await waitUntil { await backend.stopCallCount == 1 }
    }

    func testCancelClearsTranscriptAndEmitsNothing() async {
        let backend = MockSpeechBackend()
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            onCommit: { committed.append($0) }
        )

        await machine.startListening()
        machine.updatePartial("rm -rf something")

        await machine.cancelAndWait()

        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.transcript, "")
        XCTAssertTrue(committed.isEmpty)
        let cancelCalls = await backend.cancelCallCount
        XCTAssertEqual(cancelCalls, 1)
    }

    func testEmptyAndWhitespaceOnlyTranscriptGuardPreventsCommit() async {
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            haptics: NoOpVoiceHaptics(),
            onCommit: { committed.append($0) }
        )

        await machine.startListening()
        XCTAssertNil(machine.commitInsertOnly())
        XCTAssertNil(machine.commitInsertAndEnter())
        XCTAssertTrue(committed.isEmpty)

        machine.updatePartial("   \n\t  ")
        XCTAssertFalse(machine.hasCommittableTranscript)
        XCTAssertNil(machine.commitInsertOnly())
        XCTAssertNil(machine.commitInsertAndEnter())
        XCTAssertTrue(committed.isEmpty)
        XCTAssertEqual(machine.state, .listening)
    }

    func testPushToTalkWithAutoEnterEnabledCommitsWithEnterWhenNonEmpty() async {
        let backend = MockSpeechBackend()
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            autoEnterEnabled: true,
            onCommit: { committed.append($0) }
        )

        await machine.startListening(pushToTalk: true)
        XCTAssertTrue(machine.isPushToTalkActive)
        machine.updatePartial("pytest -q")

        let event = machine.endPushToTalk()

        XCTAssertEqual(event, VoiceCommitEvent(text: "pytest -q", sendEnter: true))
        XCTAssertEqual(event?.terminalPayload, "pytest -q\r")
        XCTAssertEqual(committed.count, 1)
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.isPushToTalkActive)
    }

    func testPushToTalkWithAutoEnterEnabledReturnsIdleWhenEmpty() async {
        let backend = MockSpeechBackend()
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            autoEnterEnabled: true,
            onCommit: { committed.append($0) }
        )

        await machine.startListening(pushToTalk: true)
        machine.updatePartial("   ")

        let event = machine.endPushToTalk()

        XCTAssertNil(event)
        XCTAssertTrue(committed.isEmpty)
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.isPushToTalkActive)
        await waitUntil { await backend.cancelCallCount == 1 }
    }

    func testPushToTalkWithAutoEnterDisabledStaysFinalizingWhenNonEmptyAndIdleWhenEmpty() async {
        let backend = MockSpeechBackend()
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            autoEnterEnabled: false,
            onCommit: { committed.append($0) }
        )

        // Non-empty transcript -> transitions to .finalizing for review without committing yet.
        await machine.startListening(pushToTalk: true)
        machine.updatePartial("git diff")

        let releaseEvent = machine.endPushToTalk()
        XCTAssertNil(releaseEvent)
        XCTAssertTrue(committed.isEmpty)
        XCTAssertEqual(machine.state, .finalizing)
        XCTAssertEqual(machine.transcript, "git diff")
        await waitUntil { await backend.stopCallCount == 1 }

        // User can then tap ✓ insert-only from .finalizing.
        let manualCommit = machine.commitInsertOnly()
        XCTAssertEqual(manualCommit, VoiceCommitEvent(text: "git diff", sendEnter: false))
        XCTAssertEqual(machine.state, .idle)

        // Empty transcript -> returns cleanly to .idle.
        await machine.startListening(pushToTalk: true)
        let emptyRelease = machine.endPushToTalk()
        XCTAssertNil(emptyRelease)
        XCTAssertEqual(machine.state, .idle)
    }

    func testAudioMeterBoundsClampingAndFixedHistoryLength() {
        let machine = VoiceSessionStateMachine(haptics: NoOpVoiceHaptics(), levelHistoryCount: 5)
        XCTAssertEqual(machine.audioLevels, [0, 0, 0, 0, 0])

        machine.updateAudioLevel(-0.5)
        machine.updateAudioLevel(0.4)
        machine.updateAudioLevel(1.8)
        machine.updateAudioLevel(.nan)
        machine.updateAudioLevel(.infinity)

        XCTAssertEqual(machine.audioLevels.count, 5)
        XCTAssertEqual(machine.audioLevels, [0, 0.4, 1.0, 0, 0])
    }

    func testBackendAsyncEventsAndStaleCancellationFiltering() async {
        let backend = MockSpeechBackend()
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        await machine.startListening()
        await backend.emit(.partialTranscript("hello world"))
        await backend.emit(.audioLevel(0.75))

        await waitUntil {
            machine.transcript == "hello world" && machine.audioLevels.last == 0.75
        }
        XCTAssertEqual(machine.transcript, "hello world")
        XCTAssertEqual(machine.audioLevels.last, 0.75)

        await machine.cancelAndWait()
        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.transcript, "")
    }

    func testNormalizedAudioLevelBounds() {
        XCTAssertEqual(AppleSpeechVoiceEngine.normalizedAudioLevel(rms: 0), 0)
        XCTAssertEqual(AppleSpeechVoiceEngine.normalizedAudioLevel(rms: -1), 0)
        XCTAssertEqual(AppleSpeechVoiceEngine.normalizedAudioLevel(rms: .nan), 0)
        let mid = AppleSpeechVoiceEngine.normalizedAudioLevel(rms: 0.05)
        XCTAssertGreaterThan(mid, 0.4)
        XCTAssertLessThan(mid, 0.9)
        XCTAssertEqual(AppleSpeechVoiceEngine.normalizedAudioLevel(rms: 1.0), 1.0)
    }

    private func waitUntil(
        maxAttempts: Int = 100,
        condition: () async -> Bool
    ) async {
        for _ in 0..<maxAttempts {
            if await condition() {
                return
            }
            await Task.yield()
        }
    }
}
