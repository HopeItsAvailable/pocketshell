import CoreGraphics
import Foundation
import XCTest
@testable import PocketshellVoiceMedia

private actor TestAsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen {
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

private actor MockSpeechBackend: SpeechRecognitionBackendProtocol {
    enum Operation: Equatable, Sendable {
        case start(Int)
        case stop
        case cancel
    }

    var permissionResult: VoicePermissionStatus = .authorized
    var startError: (any Error)?
    private(set) var permissionRequestCount = 0
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var cancelCallCount = 0
    private(set) var operations: [Operation] = []
    private var permissionGate: TestAsyncGate?
    private var startGate: TestAsyncGate?
    private var stopGate: TestAsyncGate?
    private var cancelGate: TestAsyncGate?
    private var keepEventHandlerOnStop = false
    private var emitOnStart: [SpeechBackendEvent] = []
    private var eventHandler: (@Sendable (SpeechBackendEvent) -> Void)?
    private var handlersBySession: [Int: @Sendable (SpeechBackendEvent) -> Void] = [:]

    func setPermissionResult(_ status: VoicePermissionStatus) {
        permissionResult = status
    }

    func setStartError(_ error: (any Error)?) {
        startError = error
    }

    func setPermissionGate(_ gate: TestAsyncGate?) {
        permissionGate = gate
    }

    func setStartGate(_ gate: TestAsyncGate?) {
        startGate = gate
    }

    func setStopGate(_ gate: TestAsyncGate?) {
        stopGate = gate
    }

    func setCancelGate(_ gate: TestAsyncGate?) {
        cancelGate = gate
    }

    func setKeepEventHandlerOnStop(_ keep: Bool) {
        keepEventHandlerOnStop = keep
    }

    func setEmitOnStart(_ events: [SpeechBackendEvent]) {
        emitOnStart = events
    }

    func requestPermissions() async -> VoicePermissionStatus {
        permissionRequestCount += 1
        if let gate = permissionGate {
            permissionGate = nil
            await gate.wait()
        }
        return permissionResult
    }

    func startRecognition(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) async throws {
        startCallCount += 1
        let sessionId = startCallCount
        operations.append(.start(sessionId))
        if let gate = startGate {
            startGate = nil
            await gate.wait()
        }
        if let startError {
            throw startError
        }
        eventHandler = onEvent
        handlersBySession[sessionId] = onEvent
        for event in emitOnStart {
            onEvent(event)
        }
    }

    func stopRecognition() async {
        if let gate = stopGate {
            stopGate = nil
            await gate.wait()
        }
        stopCallCount += 1
        operations.append(.stop)
        if !keepEventHandlerOnStop {
            eventHandler = nil
        }
    }

    func cancelRecognition() async {
        if let gate = cancelGate {
            cancelGate = nil
            await gate.wait()
        }
        cancelCallCount += 1
        operations.append(.cancel)
        eventHandler = nil
    }

    func emit(_ event: SpeechBackendEvent) {
        eventHandler?(event)
    }

    func emit(_ event: SpeechBackendEvent, forSession session: Int) {
        handlersBySession[session]?(event)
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

    func testCancelFollowedImmediatelyByStartSerializesCancelBeforeNewStart() async {
        let backend = MockSpeechBackend()
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        await machine.startListening()
        XCTAssertEqual(machine.state, .listening)

        let cancelGate = TestAsyncGate()
        await backend.setCancelGate(cancelGate)

        machine.cancel()
        XCTAssertEqual(machine.state, .idle)

        let restartTask = Task {
            await machine.startListening()
        }

        await waitUntil { await backend.permissionRequestCount == 2 }
        let startsBeforeCancelCompletes = await backend.startCallCount
        XCTAssertEqual(startsBeforeCancelCompletes, 1)

        await cancelGate.open()
        await restartTask.value

        XCTAssertEqual(machine.state, .listening)
        let operations = await backend.operations
        XCTAssertEqual(operations, [.start(1), .cancel, .start(2)])

        await backend.emit(.partialTranscript("stale session"), forSession: 1)
        await backend.emit(.partialTranscript("fresh session"), forSession: 2)
        await waitUntil { machine.transcript == "fresh session" }
        XCTAssertEqual(machine.transcript, "fresh session")
    }

    func testStaleStartCancelledDuringPermissionsDoesNotCancelNewSession() async {
        let backend = MockSpeechBackend()
        let permissionGate = TestAsyncGate()
        await backend.setPermissionGate(permissionGate)
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        let staleStart = Task {
            await machine.startListening()
        }
        await waitUntil {
            let requested = await backend.permissionRequestCount
            return requested == 1 && machine.state == .requestingPermission
        }

        machine.cancel()
        XCTAssertEqual(machine.state, .idle)

        await machine.startListening()
        XCTAssertEqual(machine.state, .listening)

        await permissionGate.open()
        await staleStart.value

        XCTAssertEqual(machine.state, .listening)
        let operations = await backend.operations
        XCTAssertEqual(operations, [.cancel, .start(1)])
    }

    func testPushToTalkCancelledBeforeStartTaskRunsNeverStartsListening() async {
        let backend = MockSpeechBackend()
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        let startTask = Task {
            await machine.startListening(pushToTalk: true)
        }
        startTask.cancel()
        await startTask.value

        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.isPushToTalkActive)
        let startCalls = await backend.startCallCount
        XCTAssertEqual(startCalls, 0)
    }

    func testPushToTalkReleaseDuringInFlightStartCancelsAndReleasesBackend() async {
        let backend = MockSpeechBackend()
        let startGate = TestAsyncGate()
        await backend.setStartGate(startGate)
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            autoEnterEnabled: true
        )

        let startTask = Task {
            await machine.startListening(pushToTalk: true)
        }
        await waitUntil { await backend.startCallCount == 1 }
        XCTAssertEqual(machine.state, .requestingPermission)
        XCTAssertTrue(machine.isPushToTalkActive)

        startTask.cancel()
        let releaseEvent = machine.endPushToTalk()
        XCTAssertNil(releaseEvent)
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.isPushToTalkActive)

        await startGate.open()
        await startTask.value

        await waitUntil { await backend.cancelCallCount == 1 }
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.isPushToTalkActive)
        let operations = await backend.operations
        XCTAssertEqual(operations, [.start(1), .cancel])
    }

    func testPushToTalkFinalizingReceivesLateFinalTranscriptAfterStopRecognition() async {
        let backend = MockSpeechBackend()
        await backend.setKeepEventHandlerOnStop(true)
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            autoEnterEnabled: false,
            onCommit: { committed.append($0) }
        )

        await machine.startListening(pushToTalk: true)
        await backend.emit(.partialTranscript("git"))
        await waitUntil { machine.transcript == "git" }

        let releaseEvent = machine.endPushToTalk()
        XCTAssertNil(releaseEvent)
        XCTAssertEqual(machine.state, .finalizing)
        await waitUntil { await backend.stopCallCount == 1 }

        await backend.emit(.finalTranscript("git status --short"))
        await backend.emit(.ended)
        await waitUntil { machine.transcript == "git status --short" }

        XCTAssertEqual(machine.state, .finalizing)
        let manualCommit = machine.commitInsertOnly()
        XCTAssertEqual(manualCommit, VoiceCommitEvent(text: "git status --short", sendEnter: false))
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "git status --short", sendEnter: false)])
        XCTAssertEqual(machine.state, .idle)
    }

    func testImmediateFinalTranscriptAndEndedDuringStartTransitionsToFinalizing() async {
        let backend = MockSpeechBackend()
        await backend.setEmitOnStart([.finalTranscript("whoami"), .ended])
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        await machine.startListening()
        await waitUntil { machine.state == .finalizing }

        XCTAssertEqual(machine.state, .finalizing)
        XCTAssertEqual(machine.transcript, "whoami")
        XCTAssertEqual(
            machine.commitInsertAndEnter(),
            VoiceCommitEvent(text: "whoami", sendEnter: true)
        )
    }

    func testEmptyFinalAndPartialTranscriptsDoNotWipeCommittableReviewTranscript() async {
        let backend = MockSpeechBackend()
        await backend.setKeepEventHandlerOnStop(true)
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            autoEnterEnabled: false
        )

        await machine.startListening()
        await backend.emit(.partialTranscript("git status"))
        await waitUntil { machine.transcript == "git status" }

        await backend.emit(.finalTranscript(""))
        await backend.emit(.ended)
        await waitUntil { machine.state == .finalizing }

        XCTAssertEqual(machine.transcript, "git status")
        XCTAssertEqual(
            machine.commitInsertOnly(),
            VoiceCommitEvent(text: "git status", sendEnter: false)
        )

        await machine.startListening(pushToTalk: true)
        await backend.emit(.partialTranscript("git diff"))
        await waitUntil { machine.transcript == "git diff" }

        let releaseEvent = machine.endPushToTalk()
        XCTAssertNil(releaseEvent)
        XCTAssertEqual(machine.state, .finalizing)
        await waitUntil { await backend.stopCallCount == 2 }

        machine.updatePartial("   ")
        machine.updateFinal("")
        await backend.emit(.partialTranscript("   "))
        await backend.emit(.finalTranscript(""))
        await backend.emit(.ended)
        try? await Task.sleep(nanoseconds: 10_000_000)

        XCTAssertEqual(machine.state, .finalizing)
        XCTAssertEqual(machine.transcript, "git diff")
        XCTAssertEqual(
            machine.commitInsertOnly(),
            VoiceCommitEvent(text: "git diff", sendEnter: false)
        )
    }

    func testAppleSpeechVoiceEngineIdleStopAndCancelAreIdempotent() async {
        let engine = AppleSpeechVoiceEngine(locale: Locale(identifier: "en_US"))
        await engine.stopRecognition()
        await engine.cancelRecognition()
    }

    // MARK: - Issue #7: Pause-Safe Accumulation, Pause/Resume & Auto-Send After Pause Delay

    func testPostPauseRecognizerResetAndEmptyPartialAccumulateInsteadOfWiping() async {
        let backend = MockSpeechBackend()
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        await machine.startListening()

        // Segment 1
        await backend.emit(.partialTranscript("check the pull request and run tests"))
        await waitUntil { machine.transcript == "check the pull request and run tests" }

        // Recognizer emits an empty reset partial during a brief pause -> prior words MUST NOT wipe!
        await backend.emit(.partialTranscript(""))
        try? await Task.sleep(nanoseconds: 15_000_000)
        XCTAssertEqual(machine.transcript, "check the pull request and run tests")

        // User resumes speaking -> Segment 2 appends seamlessly after Segment 1
        await backend.emit(.partialTranscript("then deploy to staging"))
        await waitUntil { machine.transcript == "check the pull request and run tests then deploy to staging" }

        // Recognizer abruptly resets without emitting empty first -> Segment 2 committed, Segment 3 appends!
        await backend.emit(.partialTranscript("after verifying CI"))
        await waitUntil {
            machine.transcript == "check the pull request and run tests then deploy to staging after verifying CI"
        }

        let committed = machine.commitInsertOnly()
        XCTAssertEqual(
            committed,
            VoiceCommitEvent(
                text: "check the pull request and run tests then deploy to staging after verifying CI",
                sendEnter: false
            )
        )
    }

    func testExplicitPauseAndResumePreservesAccumulatedTranscriptAcrossMicCycles() async {
        let backend = MockSpeechBackend()
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        await machine.startListening()
        machine.updatePartial("first sentence")
        XCTAssertEqual(machine.transcript, "first sentence")

        // Pause releases mic while keeping transcript intact
        machine.pauseListening()
        XCTAssertEqual(machine.state, .paused)
        XCTAssertEqual(machine.transcript, "first sentence")
        await waitUntil { await backend.stopCallCount == 1 }

        // Resume restarts backend and appends new speech after prior segments
        await machine.resumeListening()
        XCTAssertEqual(machine.state, .listening)
        XCTAssertEqual(machine.transcript, "first sentence")
        let startsAfterResume = await backend.startCallCount
        XCTAssertEqual(startsAfterResume, 2)

        machine.updatePartial("second sentence")
        XCTAssertEqual(machine.transcript, "first sentence second sentence")

        let event = machine.commitInsertAndEnter()
        XCTAssertEqual(event, VoiceCommitEvent(text: "first sentence second sentence", sendEnter: true))
    }

    func testAutoSendAfterPauseDelayOffByDefaultAndCommitsWhenEnabled() async {
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            haptics: NoOpVoiceHaptics(),
            autoEnterEnabled: true,
            autoSendAfterPauseEnabled: false,
            autoSendPauseDelaySeconds: 0.08,
            onCommit: { committed.append($0) }
        )

        // OFF by default -> never auto-commits
        await machine.startListening()
        machine.updatePartial("git status")
        try? await Task.sleep(nanoseconds: 140_000_000)
        XCTAssertTrue(committed.isEmpty)
        XCTAssertEqual(machine.state, .listening)

        // Turning ON auto-send schedules commit after configured pause delay
        machine.autoSendAfterPauseEnabled = true
        await waitUntil { committed.count == 1 }
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "git status", sendEnter: true)])
        XCTAssertEqual(machine.state, .idle)

        // Respects autoEnterEnabled == false as well
        machine.autoEnterEnabled = false
        await machine.startListening()
        machine.updatePartial("git diff")
        await waitUntil { committed.count == 2 }
        XCTAssertEqual(committed.last, VoiceCommitEvent(text: "git diff", sendEnter: false))
    }

    func testBatchWhisperBackendDefersCommitUntilTranscriptionCompletes() async {
        final class MockBatchBackend: SpeechRecognitionBackendProtocol, @unchecked Sendable {
            private let lock = NSLock()
            private var handler: (@Sendable (SpeechBackendEvent) -> Void)?
            var supportsLivePartialTranscripts: Bool { false }

            func requestPermissions() async -> VoicePermissionStatus { .authorized }
            func startRecognition(onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void) async throws {
                lock.lock()
                handler = onEvent
                lock.unlock()
            }
            func stopRecognition() async {
                let current: (@Sendable (SpeechBackendEvent) -> Void)?
                lock.lock()
                current = handler
                handler = nil
                lock.unlock()
                current?(.finalTranscript("git rebase main"))
                current?(.ended)
            }
            func cancelRecognition() async {
                lock.lock()
                handler = nil
                lock.unlock()
            }
        }

        let batchBackend = MockBatchBackend()
        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            backend: batchBackend,
            haptics: NoOpVoiceHaptics(),
            onCommit: { committed.append($0) }
        )

        await machine.startListening()
        XCTAssertEqual(machine.state, .listening)
        XCTAssertTrue(machine.canCommitNow)

        // Tapping ↵ while Whisper is recording transitions to .transcribing then commits automatically
        let immediate = machine.commitInsertAndEnter()
        XCTAssertNil(immediate)
        await waitUntil { committed.count == 1 }
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "git rebase main", sendEnter: true)])
        XCTAssertEqual(machine.state, .idle)
    }

    private func waitUntil(
        maxAttempts: Int = 200,
        file: StaticString = #filePath,
        line: UInt = #line,
        condition: () async -> Bool
    ) async {
        for attempt in 0..<maxAttempts {
            if await condition() {
                return
            }
            if attempt < 10 {
                await Task.yield()
            } else {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
        }
        XCTFail("Timed out waiting for condition", file: file, line: line)
    }
}
