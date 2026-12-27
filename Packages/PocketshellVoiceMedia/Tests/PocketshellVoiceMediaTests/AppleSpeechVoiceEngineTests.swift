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
    private let lock = NSLock()
    var activationError: (any Error)?
    private(set) var activateCount = 0
    private(set) var deactivateCount = 0
    private(set) var isActive = false

    func configureAndActivate() throws {
        lock.lock()
        defer { lock.unlock() }
        activateCount += 1
        if let activationError {
            throw activationError
        }
        isActive = true
    }

    func deactivate() throws {
        lock.lock()
        defer { lock.unlock() }
        deactivateCount += 1
        isActive = false
    }
}

private final class FakeAudioEngine: SpeechAudioEngineProtocol, @unchecked Sendable {
    private let lock = NSLock()
    var inputFormat: AVAudioFormat?
    var startError: (any Error)?
    private(set) var isRunning = false
    private(set) var prepareCount = 0
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var installTapCount = 0
    private(set) var removeTapCount = 0
    private(set) var hasTapInstalled = false
    private var tapBlock: ((AVAudioPCMBuffer) -> Void)?

    init(inputFormat: AVAudioFormat? = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)) {
        self.inputFormat = inputFormat
    }

    func installInputTap(
        bufferSize: AVAudioFrameCount,
        format: AVAudioFormat,
        block: @escaping (AVAudioPCMBuffer) -> Void
    ) {
        lock.lock()
        defer { lock.unlock() }
        installTapCount += 1
        hasTapInstalled = true
        tapBlock = block
    }

    func removeInputTap() {
        lock.lock()
        defer { lock.unlock() }
        removeTapCount += 1
        hasTapInstalled = false
        tapBlock = nil
    }

    func prepare() {
        lock.lock()
        defer { lock.unlock() }
        prepareCount += 1
    }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        startCount += 1
        if let startError {
            throw startError
        }
        isRunning = true
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopCount += 1
        isRunning = false
    }

    func simulateAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        let block: ((AVAudioPCMBuffer) -> Void)?
        lock.lock()
        block = tapBlock
        lock.unlock()
        block?(buffer)
    }
}

private final class FakeRecognitionTask: SpeechRecognitionTaskProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var finishCount = 0
    private(set) var cancelCount = 0
    private var handler: (@Sendable (SpeechRecognitionResultPayload) -> Void)?

    init(handler: @escaping @Sendable (SpeechRecognitionResultPayload) -> Void) {
        self.handler = handler
    }

    func finish() {
        lock.lock()
        finishCount += 1
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelCount += 1
        lock.unlock()
    }

    func emit(_ payload: SpeechRecognitionResultPayload) {
        let currentHandler: (@Sendable (SpeechRecognitionResultPayload) -> Void)?
        lock.lock()
        currentHandler = handler
        lock.unlock()
        currentHandler?(payload)
    }
}

private final class FakeRecognitionRequest: SpeechRecognitionRequestProtocol, @unchecked Sendable {
    private let lock = NSLock()
    var shouldReportPartialResults = false
    var addsPunctuation = false
    var requiresOnDeviceRecognition = false
    private(set) var appendedBufferCount = 0
    private(set) var endAudioCount = 0
    private(set) var lastTask: FakeRecognitionTask?

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        appendedBufferCount += 1
        lock.unlock()
    }

    func endAudio() {
        lock.lock()
        endAudioCount += 1
        lock.unlock()
    }

    func startTask(
        resultHandler: @escaping @Sendable (SpeechRecognitionResultPayload) -> Void
    ) -> any SpeechRecognitionTaskProtocol {
        let task = FakeRecognitionTask(handler: resultHandler)
        lock.lock()
        lastTask = task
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
        XCTAssertTrue(audioSession.isActive)
        XCTAssertTrue(audioEngine.isRunning)
        XCTAssertTrue(audioEngine.hasTapInstalled)

        // Feed a real PCM buffer with amplitude 0.25 through the installed audio tap.
        let buffer = try makePCMBuffer(amplitude: 0.25)
        audioEngine.simulateAudioBuffer(buffer)
        XCTAssertEqual(request.appendedBufferCount, 1)
        let audioLevels = recorder.events.compactMap { event -> CGFloat? in
            if case let .audioLevel(level) = event { return level }
            return nil
        }
        XCTAssertEqual(audioLevels.count, 1)
        XCTAssertEqual(
            audioLevels[0],
            AppleSpeechVoiceEngine.normalizedAudioLevel(rms: 0.25),
            accuracy: 0.001
        )

        // Deliver a partial transcript while listening.
        task.emit(SpeechRecognitionResultPayload(formattedText: "git status", isFinal: false, errorDescription: nil))
        await waitUntil {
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
        await waitUntil {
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

        await waitUntil {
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

        await waitUntil {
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

        let buffer = try makePCMBuffer(amplitude: 0.3)
        audioEngine.simulateAudioBuffer(buffer)
        let task = try XCTUnwrap(recognizer.createdRequests.first?.lastTask)
        task.emit(SpeechRecognitionResultPayload(formattedText: "herdr status", isFinal: false, errorDescription: nil))

        await waitUntil {
            await MainActor.run {
                machine.transcript == "herdr status" && (machine.audioLevels.last ?? 0) > 0.5
            }
        }

        let event = machine.commitInsertAndEnter()
        XCTAssertEqual(event, VoiceCommitEvent(text: "herdr status", sendEnter: true))
        XCTAssertEqual(event?.terminalPayload, "herdr status\r")
        XCTAssertEqual(committed, [VoiceCommitEvent(text: "herdr status", sendEnter: true)])
        XCTAssertEqual(machine.state, .idle)

        await waitUntil {
            audioEngine.stopCount == 1 && audioEngine.removeTapCount == 1 && audioSession.deactivateCount == 1
        }
        XCTAssertFalse(audioSession.isActive)
    }

    // MARK: - Helpers

    private func makePCMBuffer(amplitude: Float, frameCount: AVAudioFrameCount = 256) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channelData = try XCTUnwrap(buffer.floatChannelData)
        for index in 0..<Int(frameCount) {
            channelData[0][index] = amplitude
        }
        return buffer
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
