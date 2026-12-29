import CoreGraphics
import Foundation
import XCTest
@testable import PocketshellVoiceMedia

private final class MutableTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowDate: Date

    init(start: Date) {
        self.nowDate = start
    }

    var current: Date {
        lock.lock()
        defer { lock.unlock() }
        return nowDate
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        nowDate = nowDate.addingTimeInterval(seconds)
        lock.unlock()
    }
}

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

private actor MockBatchBackend: SpeechRecognitionBackendProtocol {
    private var handler: (@Sendable (SpeechBackendEvent) -> Void)?
    nonisolated var supportsLivePartialTranscripts: Bool { false }

    func requestPermissions() async -> VoicePermissionStatus { .authorized }

    func startRecognition(onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void) async throws {
        handler = onEvent
    }

    func stopRecognition() async {
        let current = handler
        handler = nil
        current?(.finalTranscript("git rebase main"))
        current?(.ended)
    }

    func cancelRecognition() async {
        handler = nil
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

    // MARK: - Post-Pause Overwrite Regression Tests

    func testLongMultiLineSegmentIsNeverOverwrittenWhenPostPauseResetStartsWithCommonOrRepeatedWords() async {
        let backend = MockSpeechBackend()
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        await machine.startListening()

        // Segment 1 (the first line) gets committed after Pause #1.
        let segment1 = "Hey can you check the repository status first"
        await backend.emit(.partialTranscript(segment1))
        await waitUntil { machine.transcript == segment1 }

        // Pause #1 -> Segment 2 grows across multiple sentences / lines (26 words containing common words).
        let segment2 = "We need to update the API handler so that it handles timeouts properly and also retries on 503 errors before returning a failure to the client"
        await backend.emit(.partialTranscript("We need to update the API handler"))
        await waitUntil { machine.transcript == "\(segment1) We need to update the API handler" }
        await backend.emit(.partialTranscript(segment2))
        await waitUntil { machine.transcript == "\(segment1) \(segment2)" }

        // Pause #2 -> Apple Speech resets without isFinal and emits a 1-word common word ("And")
        // that ALREADY appears inside segment 2. Previously `overlapCount / nextWords.count == 1.0 >= 0.4`
        // returned false from `isSegmentReset`, overwriting ALL of segment 2 while keeping segment 1!
        await backend.emit(.partialTranscript("And"))
        await waitUntil { machine.transcript == "\(segment1) \(segment2) And" }

        await backend.emit(.partialTranscript("And then"))
        await waitUntil { machine.transcript == "\(segment1) \(segment2) And then" }

        let segment3 = "And then run the full integration test suite before deploying"
        await backend.emit(.partialTranscript(segment3))
        await waitUntil { machine.transcript == "\(segment1) \(segment2) \(segment3)" }

        // Pause #3 -> Apple Speech resets without isFinal and starts with the EXACT same leading words
        // as segment 3 ("And then" / "We need"). Must STILL preserve segment 3!
        await backend.emit(.partialTranscript("And"))
        await waitUntil { machine.transcript == "\(segment1) \(segment2) \(segment3) And" }

        let segment4 = "And make sure the staging logs look clean"
        await backend.emit(.partialTranscript(segment4))
        await waitUntil { machine.transcript == "\(segment1) \(segment2) \(segment3) \(segment4)" }

        let event = machine.commitInsertOnly()
        XCTAssertEqual(
            event,
            VoiceCommitEvent(
                text: "\(segment1) \(segment2) \(segment3) \(segment4)",
                sendEnter: false
            )
        )
    }

    func testLongDictationWithRepeatedFirstWordResetPreservesPriorMultiLineSegment() async {
        let machine = VoiceSessionStateMachine(haptics: NoOpVoiceHaptics())
        await machine.startListening()

        let seg1 = "First check the deployment pipeline"
        let seg2 = "We should inspect the Kubernetes pods because the worker restarted three times after the database migration completed"
        let seg3 = "We also need to verify the health endpoint"

        machine.updatePartial(seg1)
        machine.updatePartial("We should inspect the Kubernetes pods")
        machine.updatePartial(seg2)
        XCTAssertEqual(machine.transcript, "\(seg1) \(seg2)")

        // Recognizer resets directly to "We" (same first word as seg2!) then "We also..."
        machine.updatePartial("We")
        XCTAssertEqual(machine.transcript, "\(seg1) \(seg2) We")
        machine.updatePartial("We also")
        XCTAssertEqual(machine.transcript, "\(seg1) \(seg2) We also")
        machine.updatePartial(seg3)
        XCTAssertEqual(machine.transcript, "\(seg1) \(seg2) \(seg3)")
    }

    func testFourPausesInContinuousDictationAccumulateWithZeroDataLoss() async {
        let clock = MutableTestClock(start: Date(timeIntervalSince1970: 1_000))
        let machine = VoiceSessionStateMachine(
            haptics: NoOpVoiceHaptics(),
            pauseResetThresholdSeconds: 1.5,
            now: { clock.current }
        )
        await machine.startListening()

        // Utterance 1 (incremental word-by-word)
        let u1 = "First check the server memory usage on node one"
        machine.updatePartial("First check")
        clock.advance(by: 0.2)
        machine.updatePartial("First check the server memory")
        clock.advance(by: 0.2)
        machine.updatePartial(u1)

        // Pause 1 (2.5s) -> resets with common word "And"
        clock.advance(by: 2.5)
        let u2 = "And inspect the nginx error log from the last thirty minutes"
        machine.updatePartial("And")
        clock.advance(by: 0.2)
        machine.updatePartial("And inspect the nginx error log")
        clock.advance(by: 0.2)
        machine.updatePartial(u2)

        // Pause 2 (3.0s) -> resets with same leading phrase "The"
        clock.advance(by: 3.0)
        let u3 = "The worker queue backed up right after the cron job fired"
        machine.updatePartial("The")
        clock.advance(by: 0.2)
        machine.updatePartial("The worker queue")
        clock.advance(by: 0.2)
        machine.updatePartial(u3)

        // Pause 3 (2.0s) -> empty reset partial then fresh utterance
        clock.advance(by: 2.0)
        machine.updatePartial("")
        let u4 = "So restart the background worker and watch stdout"
        clock.advance(by: 0.3)
        machine.updatePartial("So")
        clock.advance(by: 0.2)
        machine.updatePartial(u4)

        // Pause 4 (2.0s) -> resets with repeated words "So restart"
        clock.advance(by: 2.0)
        let u5 = "So restart only if cpu stays below fifty percent"
        machine.updatePartial("So")
        clock.advance(by: 0.2)
        machine.updatePartial("So restart")
        clock.advance(by: 0.2)
        machine.updatePartial(u5)

        let expected = [u1, u2, u3, u4, u5].joined(separator: " ")
        XCTAssertEqual(machine.transcript, expected)

        let committed = machine.commitInsertAndEnter()
        XCTAssertEqual(committed, VoiceCommitEvent(text: expected, sendEnter: true))
    }

    func testPrefixPreservingTailWipePreservesDroppedLinesWithoutDuplicatingFirstLine() async {
        let machine = VoiceSessionStateMachine(haptics: NoOpVoiceHaptics())
        await machine.startListening()

        let prefix = "First line check the server status and memory usage."
        let droppedLines = "Second line look at the error logs from last night. Third line restart the worker if needed."
        let fullBeforePause = "\(prefix) \(droppedLines)"

        machine.updatePartial(prefix)
        machine.updatePartial(fullBeforePause)
        XCTAssertEqual(machine.transcript, fullBeforePause)

        // Transient pure prefix truncation must not erase the tail.
        machine.updatePartial(prefix)
        XCTAssertEqual(machine.transcript, fullBeforePause)

        // Recognizer keeps the leading line and replaces the last two lines with new speech:
        // droppedLines must be preserved AND prefix must NOT be duplicated.
        machine.updatePartial("\(prefix) Now check the database")
        XCTAssertEqual(machine.transcript, "\(fullBeforePause) Now check the database")

        // Subsequent incremental partials carrying the same leading prefix continue updating smoothly.
        machine.updatePartial("\(prefix) Now check the database connection pool")
        XCTAssertEqual(machine.transcript, "\(fullBeforePause) Now check the database connection pool")
    }

    func testAnchorOnlyFinalAfterPrefixPreservingResetNeitherOverwritesNorDuplicates() async {
        let machine = VoiceSessionStateMachine(haptics: NoOpVoiceHaptics())
        await machine.startListening()

        let prefix = "First line check the server status and memory usage."
        let droppedLines = "Second line look at the error logs from last night. Third line restart the worker if needed."
        let fullBeforePause = "\(prefix) \(droppedLines)"

        machine.updatePartial(prefix)
        machine.updatePartial(fullBeforePause)
        machine.updatePartial("\(prefix) Now check the database")
        XCTAssertEqual(machine.transcript, "\(fullBeforePause) Now check the database")

        machine.updateFinal(prefix)
        XCTAssertEqual(machine.transcript, "\(fullBeforePause) Now check the database")

        machine.updatePartial("Verify metrics")
        XCTAssertEqual(machine.transcript, "\(fullBeforePause) Now check the database Verify metrics")
        machine.cancel()

        await machine.startListening()
        machine.updatePartial(prefix)
        machine.updatePartial(fullBeforePause)
        machine.updatePartial("\(prefix) Restart nginx")
        XCTAssertEqual(machine.transcript, "\(fullBeforePause) Restart nginx")

        machine.updateFinal(prefix)
        XCTAssertEqual(machine.transcript, "\(fullBeforePause) Restart nginx")
    }

    func testNormalIncrementalUpdatesAndSelfCorrectionsNeverDuplicateText() async {
        let clock = MutableTestClock(start: Date(timeIntervalSince1970: 2_000))
        let machine = VoiceSessionStateMachine(
            haptics: NoOpVoiceHaptics(),
            pauseResetThresholdSeconds: 1.5,
            now: { clock.current }
        )

        // 1. Word-by-word incremental growth + mid-word completion + trailing homophone revision
        await machine.startListening()
        machine.updatePartial("check")
        clock.advance(by: 0.15)
        machine.updatePartial("check git stat")
        clock.advance(by: 0.15)
        machine.updatePartial("check git status")
        clock.advance(by: 0.15)
        machine.updatePartial("check git status and their")
        clock.advance(by: 0.15)
        machine.updatePartial("check git status and there")
        clock.advance(by: 0.15)
        machine.updatePartial("check git status and there logs")
        XCTAssertEqual(machine.transcript, "check git status and there logs")
        machine.cancel()

        // 2. Trailing 2-word phonetic merge ("pie test" -> "pytest", "her der" -> "herdr")
        await machine.startListening()
        machine.updatePartial("run pie test")
        clock.advance(by: 0.2)
        machine.updatePartial("run pytest")
        XCTAssertEqual(machine.transcript, "run pytest")
        machine.cancel()

        await machine.startListening()
        machine.updatePartial("her der")
        clock.advance(by: 0.2)
        machine.updatePartial("herdr")
        XCTAssertEqual(machine.transcript, "herdr")
        machine.cancel()

        // 3. Numeric / currency formatting normalization
        await machine.startListening()
        machine.updatePartial("set port to eighty eighty")
        clock.advance(by: 0.2)
        machine.updatePartial("set port to 8080")
        XCTAssertEqual(machine.transcript, "set port to 8080")
        machine.cancel()

        await machine.startListening()
        machine.updatePartial("twenty five hundred dollars")
        clock.advance(by: 0.2)
        machine.updatePartial("$2500")
        XCTAssertEqual(machine.transcript, "$2500")
        machine.cancel()

        // 4. Mid-sentence revision combined with trailing growth
        await machine.startListening()
        machine.updatePartial("We need to check their server logs and deploy to staging")
        clock.advance(by: 0.2)
        machine.updatePartial("We need to check there server logs and deploy to staging tomorrow")
        XCTAssertEqual(
            machine.transcript,
            "We need to check there server logs and deploy to staging tomorrow"
        )

        // 5. Post-pause full continuation (Apple keeps full context after 3s pause and appends)
        clock.advance(by: 3.0)
        machine.updatePartial("We need to check there server logs and deploy to staging tomorrow morning")
        XCTAssertEqual(
            machine.transcript,
            "We need to check there server logs and deploy to staging tomorrow morning"
        )
    }

    func testPauseDurationBoundaryDuplicateSilencePartialsAndTransientEmptyReset() async {
        let clock = MutableTestClock(start: Date(timeIntervalSince1970: 3_000))
        let machine = VoiceSessionStateMachine(
            haptics: NoOpVoiceHaptics(),
            pauseResetThresholdSeconds: 1.5,
            now: { clock.current }
        )

        // 1. Single-word live revision (< 1.5s) replaces in-place; after >= 1.5s pause it preserves.
        await machine.startListening()
        machine.updatePartial("Wait")
        clock.advance(by: 0.4)
        machine.updatePartial("Weight")
        XCTAssertEqual(machine.transcript, "Weight")

        clock.advance(by: 2.0)
        machine.updatePartial("Check")
        XCTAssertEqual(machine.transcript, "Weight Check")
        machine.cancel()

        // 2. Duplicate unchanged partials during silence do NOT reset the pause timer.
        await machine.startListening()
        machine.updatePartial("Hello world")
        clock.advance(by: 1.0)
        machine.updatePartial("Hello world") // identical callback mid-silence
        clock.advance(by: 1.0) // total silence since last real change = 2.0s >= 1.5s
        machine.updatePartial("Hello")
        XCTAssertEqual(machine.transcript, "Hello world Hello")
        machine.cancel()

        // 3. Transient empty partial followed by continuation of same hypothesis does NOT duplicate.
        await machine.startListening()
        machine.updatePartial("check the pull request")
        clock.advance(by: 0.2)
        machine.updatePartial("")
        XCTAssertEqual(machine.transcript, "check the pull request")
        clock.advance(by: 0.2)
        machine.updatePartial("check the pull request and run tests")
        XCTAssertEqual(machine.transcript, "check the pull request and run tests")
        machine.cancel()

        // 4. Post-pause minor contraction or numeric normalization on a long segment does NOT duplicate.
        await machine.startListening()
        machine.updatePartial("We need to check the server logs on port eighty eighty")
        clock.advance(by: 2.0)
        machine.updatePartial("We need to check the server logs on port 8080")
        XCTAssertEqual(machine.transcript, "We need to check the server logs on port 8080")
        machine.cancel()

        await machine.startListening()
        machine.updatePartial("Check the server logs please")
        clock.advance(by: 2.0)
        machine.updateFinal("Check the server logs")
        XCTAssertEqual(machine.transcript, "Check the server logs")
    }

    func testLiveBackendMidSessionFailureAndShortenedFinalPreserveAccumulatedTranscript() async {
        let backend = MockSpeechBackend()
        let machine = VoiceSessionStateMachine(backend: backend, haptics: NoOpVoiceHaptics())

        // 1. Live streaming backend mid-session silence error preserves text in .paused instead of wiping.
        await machine.startListening()
        await backend.emit(.partialTranscript("check the worker queue and restart failed pods"))
        await waitUntil { machine.transcript == "check the worker queue and restart failed pods" }

        await backend.emit(.failed(.recognitionFailed("No speech detected")))
        await waitUntil { machine.state == .paused }
        XCTAssertEqual(machine.transcript, "check the worker queue and restart failed pods")

        // User can resume seamlessly after the preserved pause.
        await machine.resumeListening()
        XCTAssertEqual(machine.state, .listening)
        await backend.emit(.partialTranscript("then check grafana"))
        await waitUntil {
            machine.transcript == "check the worker queue and restart failed pods then check grafana"
        }
        machine.cancel()

        // 2. Prefix-only isFinal (e.g. SpeechTranscriber finalizing sentence 1 while sentence 2 is volatile)
        // preserves the unfinalized tail without loss or duplication.
        await machine.startListening()
        machine.updatePartial("First sentence done. Second sentence still going")
        machine.updateFinal("First sentence done.")
        XCTAssertEqual(machine.transcript, "First sentence done. Second sentence still going")
        machine.updatePartial("Second sentence still going strong")
        XCTAssertEqual(machine.transcript, "First sentence done. Second sentence still going strong")
    }

    func testIsSegmentResetStaticHeuristicAccuracy() {
        let longPrior = "We need to update the API handler so that it handles timeouts properly and also retries on 503 errors before returning a failure to the client"

        // Resets using common words or repeated leading words MUST return true.
        XCTAssertTrue(VoiceSessionStateMachine.isSegmentReset(previous: longPrior, incoming: "And"))
        XCTAssertTrue(VoiceSessionStateMachine.isSegmentReset(previous: longPrior, incoming: "And then"))
        XCTAssertTrue(VoiceSessionStateMachine.isSegmentReset(previous: longPrior, incoming: "We"))
        XCTAssertTrue(VoiceSessionStateMachine.isSegmentReset(previous: longPrior, incoming: "We need"))
        XCTAssertTrue(VoiceSessionStateMachine.isSegmentReset(previous: longPrior, incoming: "So we need to"))
        XCTAssertTrue(VoiceSessionStateMachine.isSegmentReset(previous: longPrior, incoming: "The client"))

        // Normal live growth and minor self-corrections MUST return false.
        XCTAssertFalse(VoiceSessionStateMachine.isSegmentReset(previous: longPrior, incoming: "\(longPrior) immediately"))
        XCTAssertFalse(VoiceSessionStateMachine.isSegmentReset(previous: "git stat", incoming: "git status"))
        XCTAssertFalse(VoiceSessionStateMachine.isSegmentReset(previous: "I want to go to their", incoming: "I want to go to there"))
        XCTAssertFalse(VoiceSessionStateMachine.isSegmentReset(previous: "set port to eighty eighty", incoming: "set port to 8080"))
        XCTAssertFalse(VoiceSessionStateMachine.isSegmentReset(previous: "twenty five hundred dollars", incoming: "$2500"))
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
