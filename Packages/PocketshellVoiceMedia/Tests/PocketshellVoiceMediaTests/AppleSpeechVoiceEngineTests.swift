import AVFoundation
import CoreGraphics
import Foundation
import XCTest
@testable import PocketshellVoiceMedia

private enum FakeAudioError: LocalizedError, Sendable {
    case sessionActivationFailed(String)
    case engineStartFailed(String)

    var errorDescription: String? {
        switch self {
        case let .sessionActivationFailed(message), let .engineStartFailed(message):
            return message
        }
    }
}

private final class FakeAudioSession: SpeechAudioSessionProtocol, @unchecked Sendable {
    private struct State {
        var activationError: (any Error)?
        var activateCount = 0
        var deactivateCount = 0
        var isActive = false
    }

    private let lock = NSLock()
    private var state = State()

    var activationError: (any Error)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return state.activationError
        }
        set {
            lock.lock()
            state.activationError = newValue
            lock.unlock()
        }
    }

    var activateCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.activateCount
    }

    var deactivateCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.deactivateCount
    }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.isActive
    }

    func configureAndActivate() throws {
        lock.lock()
        defer { lock.unlock() }
        state.activateCount += 1
        if let activationError = state.activationError {
            throw activationError
        }
        state.isActive = true
    }

    func deactivate() throws {
        lock.lock()
        defer { lock.unlock() }
        state.deactivateCount += 1
        state.isActive = false
    }
}

private final class FakeAudioEngine: SpeechAudioEngineProtocol, @unchecked Sendable {
    private struct State {
        var inputFormat: AVAudioFormat?
        var startError: (any Error)?
        var isRunning = false
        var prepareCount = 0
        var startCount = 0
        var stopCount = 0
        var installTapCount = 0
        var removeTapCount = 0
        var hasTapInstalled = false
        var tapBlock: ((AVAudioPCMBuffer) -> Void)?
    }

    private let lock = NSLock()
    private var state: State

    var inputFormat: AVAudioFormat? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return state.inputFormat
        }
        set {
            lock.lock()
            state.inputFormat = newValue
            lock.unlock()
        }
    }

    var startError: (any Error)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return state.startError
        }
        set {
            lock.lock()
            state.startError = newValue
            lock.unlock()
        }
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.isRunning
    }

    var prepareCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.prepareCount
    }

    var startCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.startCount
    }

    var stopCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.stopCount
    }

    var installTapCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.installTapCount
    }

    var removeTapCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.removeTapCount
    }

    var hasTapInstalled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.hasTapInstalled
    }

    init(inputFormat: AVAudioFormat? = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)) {
        self.state = State(inputFormat: inputFormat)
    }

    func installInputTap(
        bufferSize: AVAudioFrameCount,
        format: AVAudioFormat,
        block: @escaping (AVAudioPCMBuffer) -> Void
    ) {
        lock.lock()
        defer { lock.unlock() }
        state.installTapCount += 1
        state.hasTapInstalled = true
        state.tapBlock = block
    }

    func removeInputTap() {
        lock.lock()
        defer { lock.unlock() }
        state.removeTapCount += 1
        state.hasTapInstalled = false
        state.tapBlock = nil
    }

    func prepare() {
        lock.lock()
        defer { lock.unlock() }
        state.prepareCount += 1
    }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        state.startCount += 1
        if let startError = state.startError {
            throw startError
        }
        state.isRunning = true
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        state.stopCount += 1
        state.isRunning = false
    }

    func simulateAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        let block: ((AVAudioPCMBuffer) -> Void)?
        lock.lock()
        block = state.tapBlock
        lock.unlock()
        block?(buffer)
    }
}

private final class FakeRecognitionTask: SpeechRecognitionTaskProtocol, @unchecked Sendable {
    private struct State {
        var finishCount = 0
        var cancelCount = 0
    }

    private let lock = NSLock()
    private var state = State()
    private let handler: @Sendable (SpeechRecognitionResultPayload) -> Void

    var finishCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.finishCount
    }

    var cancelCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.cancelCount
    }

    init(handler: @escaping @Sendable (SpeechRecognitionResultPayload) -> Void) {
        self.handler = handler
    }

    func finish() {
        lock.lock()
        state.finishCount += 1
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        state.cancelCount += 1
        lock.unlock()
    }

    func emit(_ payload: SpeechRecognitionResultPayload) {
        handler(payload)
    }
}

private final class FakeRecognitionRequest: SpeechRecognitionRequestProtocol, @unchecked Sendable {
    private struct State {
        var shouldReportPartialResults = false
        var addsPunctuation = false
        var requiresOnDeviceRecognition = false
        var contextualStrings: [String] = []
        var appendedBufferCount = 0
        var endAudioCount = 0
        var lastTask: FakeRecognitionTask?
    }

    private let lock = NSLock()
    private var state = State()

    var shouldReportPartialResults: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return state.shouldReportPartialResults
        }
        set {
            lock.lock()
            state.shouldReportPartialResults = newValue
            lock.unlock()
        }
    }

    var addsPunctuation: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return state.addsPunctuation
        }
        set {
            lock.lock()
            state.addsPunctuation = newValue
            lock.unlock()
        }
    }

    var requiresOnDeviceRecognition: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return state.requiresOnDeviceRecognition
        }
        set {
            lock.lock()
            state.requiresOnDeviceRecognition = newValue
            lock.unlock()
        }
    }

    var contextualStrings: [String] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return state.contextualStrings
        }
        set {
            lock.lock()
            state.contextualStrings = newValue
            lock.unlock()
        }
    }

    var appendedBufferCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.appendedBufferCount
    }

    var endAudioCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return state.endAudioCount
    }

    var lastTask: FakeRecognitionTask? {
        lock.lock()
        defer { lock.unlock() }
        return state.lastTask
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        state.appendedBufferCount += 1
        lock.unlock()
    }

    func endAudio() {
        lock.lock()
        state.endAudioCount += 1
        lock.unlock()
    }

    func startTask(
        resultHandler: @escaping @Sendable (SpeechRecognitionResultPayload) -> Void
    ) -> any SpeechRecognitionTaskProtocol {
        let task = FakeRecognitionTask(handler: resultHandler)
        lock.lock()
        state.lastTask = task
        lock.unlock()
        return task
    }
}

private final class FakeSpeechRecognizer: SpeechRecognizerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    let isAvailable: Bool
    let supportsOnDeviceRecognition: Bool
    private var storage: [FakeRecognitionRequest] = []

    var createdRequests: [FakeRecognitionRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    init(isAvailable: Bool = true, supportsOnDeviceRecognition: Bool = true) {
        self.isAvailable = isAvailable
        self.supportsOnDeviceRecognition = supportsOnDeviceRecognition
    }

    func makeRequest() -> any SpeechRecognitionRequestProtocol {
        let request = FakeRecognitionRequest()
        lock.lock()
        storage.append(request)
        lock.unlock()
        return request
    }
}

private final class LockedEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [SpeechBackendEvent] = []

    func append(_ event: SpeechBackendEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }

    var events: [SpeechBackendEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    var current: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class AppleSpeechVoiceEngineTests: XCTestCase {
    func testPermissionsMicrophoneDeniedShortCircuitsSpeechAuthorization() async {
        let speechRequested = LockedFlag()
        let audioSession = FakeAudioSession()
        let audioEngine = FakeAudioEngine()

        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { false },
                requestSpeechAuthorization: {
                    speechRequested.set(true)
                    return true
                },
                makeRecognizer: { _ in FakeSpeechRecognizer() },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        let status = await engine.requestPermissions()

        XCTAssertEqual(status, .microphoneDenied)
        XCTAssertFalse(speechRequested.current)
        XCTAssertEqual(audioSession.activateCount, 0)
        XCTAssertEqual(audioEngine.startCount, 0)
    }

    func testPermissionsSpeechDeniedAndAuthorizedFlows() async {
        let deniedEngine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { false },
                makeRecognizer: { _ in FakeSpeechRecognizer() },
                makeAudioSession: { FakeAudioSession() },
                makeAudioEngine: { FakeAudioEngine() }
            )
        )
        let deniedStatus = await deniedEngine.requestPermissions()
        XCTAssertEqual(deniedStatus, .speechDenied)

        let authorizedEngine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in FakeSpeechRecognizer() },
                makeAudioSession: { FakeAudioSession() },
                makeAudioEngine: { FakeAudioEngine() }
            )
        )
        let authorizedStatus = await authorizedEngine.requestPermissions()
        XCTAssertEqual(authorizedStatus, .authorized)
    }

    func testRejectsRecognizerWithoutOnDeviceSupportWithoutActivatingAudioSession() async {
        let recognizer = FakeSpeechRecognizer(isAvailable: true, supportsOnDeviceRecognition: false)
        let audioSession = FakeAudioSession()
        let audioEngine = FakeAudioEngine()

        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in recognizer },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        do {
            try await engine.startRecognition { _ in }
            XCTFail("Expected onDeviceRecognitionUnavailable error")
        } catch let error as VoiceError {
            XCTAssertEqual(error, .onDeviceRecognitionUnavailable(localeIdentifier: "en_US"))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertEqual(audioSession.activateCount, 0)
        XCTAssertEqual(audioSession.deactivateCount, 0)
        XCTAssertEqual(audioEngine.installTapCount, 0)
        XCTAssertEqual(audioEngine.startCount, 0)
    }

    func testRejectsUnavailableRecognizerWithoutActivatingAudioSession() async {
        let audioSession = FakeAudioSession()
        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "fr_FR"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in FakeSpeechRecognizer(isAvailable: false, supportsOnDeviceRecognition: true) },
                makeAudioSession: { audioSession },
                makeAudioEngine: { FakeAudioEngine() }
            )
        )

        do {
            try await engine.startRecognition { _ in }
            XCTFail("Expected recognizerUnavailable error")
        } catch let error as VoiceError {
            XCTAssertEqual(error, .recognizerUnavailable(localeIdentifier: "fr_FR"))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertEqual(audioSession.activateCount, 0)
    }

    func testAudioSessionFailureSurfacesAudioSessionFailedWithoutDeactivating() async {
        let audioSession = FakeAudioSession()
        audioSession.activationError = FakeAudioError.sessionActivationFailed("Audio route busy")
        let audioEngine = FakeAudioEngine()

        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in FakeSpeechRecognizer() },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        do {
            try await engine.startRecognition { _ in }
            XCTFail("Expected audioSessionFailed error")
        } catch let error as VoiceError {
            XCTAssertEqual(error, .audioSessionFailed("Audio route busy"))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertEqual(audioSession.activateCount, 1)
        XCTAssertEqual(audioSession.deactivateCount, 0)
        XCTAssertEqual(audioEngine.installTapCount, 0)
    }

    func testInvalidAudioInputFormatDeactivatesAudioSessionAndEndsRequest() async {
        let recognizer = FakeSpeechRecognizer()
        let audioSession = FakeAudioSession()
        let audioEngine = FakeAudioEngine(inputFormat: nil)

        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in recognizer },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        do {
            try await engine.startRecognition { _ in }
            XCTFail("Expected audioEngineFailed error")
        } catch let error as VoiceError {
            XCTAssertEqual(error, .audioEngineFailed("No active audio input format available."))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertEqual(audioSession.activateCount, 1)
        XCTAssertEqual(audioSession.deactivateCount, 1)
        XCTAssertFalse(audioSession.isActive)
        XCTAssertEqual(audioEngine.installTapCount, 0)
        XCTAssertEqual(audioEngine.removeTapCount, 0)
        XCTAssertEqual(recognizer.createdRequests.first?.endAudioCount, 1)
    }

    func testAudioEngineStartFailureRemovesTapDeactivatesSessionAndCancelsTask() async {
        let recognizer = FakeSpeechRecognizer()
        let audioSession = FakeAudioSession()
        let audioEngine = FakeAudioEngine()
        audioEngine.startError = FakeAudioError.engineStartFailed("Hardware start failed")

        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in recognizer },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        do {
            try await engine.startRecognition { _ in }
            XCTFail("Expected audioEngineFailed error")
        } catch let error as VoiceError {
            XCTAssertEqual(error, .audioEngineFailed("Hardware start failed"))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        XCTAssertEqual(audioEngine.prepareCount, 1)
        XCTAssertEqual(audioEngine.installTapCount, 1)
        XCTAssertEqual(audioEngine.removeTapCount, 1)
        XCTAssertFalse(audioEngine.hasTapInstalled)
        XCTAssertFalse(audioEngine.isRunning)
        XCTAssertEqual(audioSession.deactivateCount, 1)
        XCTAssertFalse(audioSession.isActive)
        XCTAssertEqual(recognizer.createdRequests.first?.endAudioCount, 1)
        XCTAssertEqual(recognizer.createdRequests.first?.lastTask?.cancelCount, 1)
    }

    func testNormalStartStopEnforcesOnDeviceRoutesAudioAndDeliversLateFinalTranscript() async throws {
        let recognizer = FakeSpeechRecognizer()
        let audioSession = FakeAudioSession()
        let audioEngine = FakeAudioEngine()
        let recorder = LockedEventRecorder()

        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in recognizer },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        try await engine.startRecognition { event in
            recorder.append(event)
        }

        let request = try XCTUnwrap(recognizer.createdRequests.first)
        let task = try XCTUnwrap(request.lastTask)
        XCTAssertTrue(request.requiresOnDeviceRecognition)
        XCTAssertTrue(request.shouldReportPartialResults)
        XCTAssertTrue(request.addsPunctuation)
        XCTAssertTrue(request.contextualStrings.contains("tmux"))
        XCTAssertTrue(request.contextualStrings.contains("herdr"))
        XCTAssertTrue(request.contextualStrings.contains("agy"))
        XCTAssertTrue(request.contextualStrings.contains("Pocketshell"))
        XCTAssertTrue(audioSession.isActive)
        XCTAssertTrue(audioEngine.isRunning)
        XCTAssertTrue(audioEngine.hasTapInstalled)

        // Feed a real PCM buffer with amplitude 0.25 through the installed audio tap.
        let buffer = try Self.makePCMBuffer(amplitude: 0.25)
        audioEngine.simulateAudioBuffer(buffer)
        XCTAssertEqual(request.appendedBufferCount, 1)
        let audioLevels = recorder.events.compactMap { event -> CGFloat? in
            if case let .audioLevel(level) = event { return level }
            return nil
        }
        XCTAssertEqual(audioLevels.count, 1)
        XCTAssertEqual(audioLevels[0], 0.859, accuracy: 0.002)

        // Deliver a partial transcript while listening.
        task.emit(SpeechRecognitionResultPayload(formattedText: "git status", isFinal: false, errorDescription: nil))
        await Self.waitUntil {
            recorder.events.contains(.partialTranscript("git status"))
        }

        // Stop recognition: audio hardware must release immediately while task finalizes.
        await engine.stopRecognition()
        XCTAssertEqual(audioEngine.stopCount, 1)
        XCTAssertEqual(audioEngine.removeTapCount, 1)
        XCTAssertFalse(audioEngine.isRunning)
        XCTAssertFalse(audioEngine.hasTapInstalled)
        XCTAssertEqual(audioSession.deactivateCount, 1)
        XCTAssertFalse(audioSession.isActive)
        XCTAssertEqual(request.endAudioCount, 1)
        XCTAssertEqual(task.finishCount, 1)

        // Deliver late finalized transcript after stopRecognition().
        task.emit(SpeechRecognitionResultPayload(formattedText: "git status --short", isFinal: true, errorDescription: nil))
        await Self.waitUntil {
            recorder.events.contains(.finalTranscript("git status --short"))
                && recorder.events.contains(.ended)
        }
        XCTAssertTrue(recorder.events.contains(.finalTranscript("git status --short")))
        XCTAssertTrue(recorder.events.contains(.ended))
    }

    func testCancelTearsDownAudioHardwareAndSuppressesLateCallbacks() async throws {
        let recognizer = FakeSpeechRecognizer()
        let audioSession = FakeAudioSession()
        let audioEngine = FakeAudioEngine()
        let recorder = LockedEventRecorder()

        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in recognizer },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        try await engine.startRecognition { event in
            recorder.append(event)
        }

        let request = try XCTUnwrap(recognizer.createdRequests.first)
        let task = try XCTUnwrap(request.lastTask)

        await engine.cancelRecognition()

        XCTAssertEqual(audioEngine.stopCount, 1)
        XCTAssertEqual(audioEngine.removeTapCount, 1)
        XCTAssertEqual(audioSession.deactivateCount, 1)
        XCTAssertFalse(audioSession.isActive)
        XCTAssertEqual(request.endAudioCount, 1)
        XCTAssertEqual(task.cancelCount, 1)

        // Late callbacks after cancel must be ignored completely.
        task.emit(SpeechRecognitionResultPayload(formattedText: "stale", isFinal: true, errorDescription: nil))
        task.emit(SpeechRecognitionResultPayload(formattedText: nil, isFinal: false, errorDescription: "cancelled"))
        try await Task.sleep(nanoseconds: 30_000_000)

        XCTAssertTrue(recorder.events.isEmpty)
    }

    func testRecognitionErrorTearsDownAudioHardwareAndEmitsFailed() async throws {
        let recognizer = FakeSpeechRecognizer()
        let audioSession = FakeAudioSession()
        let audioEngine = FakeAudioEngine()
        let recorder = LockedEventRecorder()

        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in recognizer },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        try await engine.startRecognition { event in
            recorder.append(event)
        }

        let request = try XCTUnwrap(recognizer.createdRequests.first)
        let task = try XCTUnwrap(request.lastTask)
        task.emit(SpeechRecognitionResultPayload(formattedText: nil, isFinal: false, errorDescription: "On-device decoder interrupted"))

        await Self.waitUntil {
            recorder.events.contains(.failed(.recognitionFailed("On-device decoder interrupted")))
        }

        XCTAssertEqual(audioEngine.stopCount, 1)
        XCTAssertEqual(audioEngine.removeTapCount, 1)
        XCTAssertEqual(audioSession.deactivateCount, 1)
        XCTAssertFalse(audioSession.isActive)
        XCTAssertEqual(task.cancelCount, 1)
    }

    func testFinalTranscriptDuringListeningTearsDownAudioHardwareAndIgnoresEmptyFinalText() async throws {
        let recognizer = FakeSpeechRecognizer()
        let audioSession = FakeAudioSession()
        let audioEngine = FakeAudioEngine()
        let recorder = LockedEventRecorder()

        let engine = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in recognizer },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        try await engine.startRecognition { event in
            recorder.append(event)
        }
        let task = try XCTUnwrap(recognizer.createdRequests.first?.lastTask)
        task.emit(SpeechRecognitionResultPayload(formattedText: "   ", isFinal: true, errorDescription: nil))

        await Self.waitUntil {
            recorder.events.contains(.ended)
        }

        XCTAssertEqual(audioEngine.stopCount, 1)
        XCTAssertEqual(audioEngine.removeTapCount, 1)
        XCTAssertEqual(audioSession.deactivateCount, 1)
        XCTAssertFalse(recorder.events.contains { event in
            if case .finalTranscript = event { return true }
            return false
        })
    }

    @MainActor
    func testEndToEndStateMachineIntegrationWithInjectedAppleSpeechVoiceEngine() async throws {
        let recognizer = FakeSpeechRecognizer()
        let audioSession = FakeAudioSession()
        let audioEngine = FakeAudioEngine()

        let backend = AppleSpeechVoiceEngine(
            locale: Locale(identifier: "en_US"),
            dependencies: AppleSpeechVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                requestSpeechAuthorization: { true },
                makeRecognizer: { _ in recognizer },
                makeAudioSession: { audioSession },
                makeAudioEngine: { audioEngine }
            )
        )

        var committed: [VoiceCommitEvent] = []
        let machine = VoiceSessionStateMachine(
            backend: backend,
            haptics: NoOpVoiceHaptics(),
            onCommit: { committed.append($0) }
        )

        await machine.startListening()
        XCTAssertEqual(machine.state, .listening)

        let buffer = try Self.makePCMBuffer(amplitude: 0.3)
        audioEngine.simulateAudioBuffer(buffer)
        let task = try XCTUnwrap(recognizer.createdRequests.first?.lastTask)
        task.emit(SpeechRecognitionResultPayload(formattedText: "herdr status", isFinal: false, errorDescription: nil))

        await Self.waitUntil {
            await MainActor.run {
                machine.transcript == "herdr status" && (machine.audioLevels.last ?? 0) > 0.5
            }
        }

        let event = machine.commitInsertAndEnter()
        XCTAssertEqual(event, VoiceCommitEvent(text: "herdr status", sendEnter: true))
        XCTAssertEqual(event?.terminalPayload, "herdr status\r")
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "herdr status", sendEnter: true)])
        XCTAssertEqual(machine.state, .idle)

        await Self.waitUntil {
            audioEngine.stopCount == 1 && audioEngine.removeTapCount == 1 && audioSession.deactivateCount == 1
        }
        XCTAssertFalse(audioSession.isActive)
    }

    // MARK: - Helpers

    private static func makePCMBuffer(amplitude: Float, frameCount: AVAudioFrameCount = 256) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channelData = try XCTUnwrap(buffer.floatChannelData)
        for index in 0..<Int(frameCount) {
            channelData[0][index] = amplitude
        }
        return buffer
    }

    private static func waitUntil(
        maxAttempts: Int = 200,
        file: StaticString = #filePath,
        line: UInt = #line,
        condition: @Sendable () async -> Bool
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
