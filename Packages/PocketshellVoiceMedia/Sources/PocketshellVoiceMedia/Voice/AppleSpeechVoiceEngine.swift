import AVFoundation
import CoreGraphics
import Dispatch
import Foundation
import Speech

/// Thin internal seams around Apple's Speech and AVFoundation primitives so `AppleSpeechVoiceEngine`
/// lifecycle, audio-session teardown, and on-device enforcement can be tested deterministically
/// without live microphone hardware while keeping the public API and production behavior unchanged.
struct SpeechRecognitionResultPayload: Sendable {
    let formattedText: String?
    let isFinal: Bool
    let errorDescription: String?
}

protocol SpeechAudioSessionProtocol: AnyObject {
    func configureAndActivate() throws
    func deactivate() throws
}

protocol SpeechAudioEngineProtocol: AnyObject {
    var isRunning: Bool { get }
    var inputFormat: AVAudioFormat? { get }
    func installInputTap(
        bufferSize: AVAudioFrameCount,
        format: AVAudioFormat,
        block: @escaping (AVAudioPCMBuffer) -> Void
    )
    func removeInputTap()
    func prepare()
    func start() throws
    func stop()
}

protocol SpeechRecognitionTaskProtocol: AnyObject {
    func finish()
    func cancel()
}

protocol SpeechRecognitionRequestProtocol: AnyObject {
    var shouldReportPartialResults: Bool { get set }
    var addsPunctuation: Bool { get set }
    var requiresOnDeviceRecognition: Bool { get set }
    var contextualStrings: [String] { get set }
    func append(_ buffer: AVAudioPCMBuffer)
    func endAudio()
    func startTask(
        resultHandler: @escaping @Sendable (SpeechRecognitionResultPayload) -> Void
    ) -> any SpeechRecognitionTaskProtocol
}

protocol SpeechRecognizerProtocol: AnyObject {
    var isAvailable: Bool { get }
    var supportsOnDeviceRecognition: Bool { get }
    func makeRequest() -> any SpeechRecognitionRequestProtocol
}

private final class SystemSpeechAudioSession: SpeechAudioSessionProtocol {
    func configureAndActivate() throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(
            .playAndRecord,
            mode: .measurement,
            options: [.duckOthers, .defaultToSpeaker]
        )
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
    }

    func deactivate() throws {
        try AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }
}

private final class SystemSpeechAudioEngine: SpeechAudioEngineProtocol {
    private let engine = AVAudioEngine()

    var isRunning: Bool {
        engine.isRunning
    }

    var inputFormat: AVAudioFormat? {
        engine.inputNode.outputFormat(forBus: 0)
    }

    func installInputTap(
        bufferSize: AVAudioFrameCount,
        format: AVAudioFormat,
        block: @escaping (AVAudioPCMBuffer) -> Void
    ) {
        // Install tap outside any MainActor context so CoreAudio's realtime thread executes safely.
        engine.inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: format) { buffer, _ in
            block(buffer)
        }
    }

    func removeInputTap() {
        engine.inputNode.removeTap(onBus: 0)
    }

    func prepare() {
        engine.prepare()
    }

    func start() throws {
        try engine.start()
    }

    func stop() {
        engine.stop()
    }
}

private final class SystemSpeechRecognitionTask: SpeechRecognitionTaskProtocol {
    private let rawTask: SFSpeechRecognitionTask

    init(_ rawTask: SFSpeechRecognitionTask) {
        self.rawTask = rawTask
    }

    func finish() {
        rawTask.finish()
    }

    func cancel() {
        rawTask.cancel()
    }
}

private final class SystemSpeechRecognitionRequest: SpeechRecognitionRequestProtocol {
    private let recognizer: SFSpeechRecognizer
    private let rawRequest = SFSpeechAudioBufferRecognitionRequest()

    init(recognizer: SFSpeechRecognizer) {
        self.recognizer = recognizer
        self.rawRequest.taskHint = .dictation
    }

    var shouldReportPartialResults: Bool {
        get { rawRequest.shouldReportPartialResults }
        set { rawRequest.shouldReportPartialResults = newValue }
    }

    var addsPunctuation: Bool {
        get { rawRequest.addsPunctuation }
        set { rawRequest.addsPunctuation = newValue }
    }

    var requiresOnDeviceRecognition: Bool {
        get { rawRequest.requiresOnDeviceRecognition }
        set { rawRequest.requiresOnDeviceRecognition = newValue }
    }

    var contextualStrings: [String] {
        get { rawRequest.contextualStrings }
        set { rawRequest.contextualStrings = newValue }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        rawRequest.append(buffer)
    }

    func endAudio() {
        rawRequest.endAudio()
    }

    func startTask(
        resultHandler: @escaping @Sendable (SpeechRecognitionResultPayload) -> Void
    ) -> any SpeechRecognitionTaskProtocol {
        let task = recognizer.recognitionTask(with: rawRequest) { result, error in
            let payload = SpeechRecognitionResultPayload(
                formattedText: result?.bestTranscription.formattedString,
                isFinal: result?.isFinal ?? false,
                errorDescription: error?.localizedDescription
            )
            resultHandler(payload)
        }
        return SystemSpeechRecognitionTask(task)
    }
}

private final class SystemSpeechRecognizer: SpeechRecognizerProtocol {
    private let rawRecognizer: SFSpeechRecognizer

    init(_ rawRecognizer: SFSpeechRecognizer) {
        self.rawRecognizer = rawRecognizer
    }

    var isAvailable: Bool {
        rawRecognizer.isAvailable
    }

    var supportsOnDeviceRecognition: Bool {
        rawRecognizer.supportsOnDeviceRecognition
    }

    func makeRequest() -> any SpeechRecognitionRequestProtocol {
        SystemSpeechRecognitionRequest(recognizer: rawRecognizer)
    }
}

/// Production on-device speech recognition engine backed by Apple's native `SpeechAnalyzer`
/// on iOS 26+ (when compiled with the iOS 26 SDK) with automatic `SFSpeechRecognizer`
/// (`requiresOnDeviceRecognition = true`) fallback on iOS 17–18, plus curated + user-editable
/// developer vocabulary (`contextualStrings`).
///
/// Guarantees clean `AVAudioSession` activation/deactivation, input tap removal, and
/// `AVAudioEngine` shutdown on every stop, cancel, completion, and error path.
public final class AppleSpeechVoiceEngine: SpeechRecognitionBackendProtocol, @unchecked Sendable {
    struct Dependencies: Sendable {
        let requestRecordPermission: @Sendable () async -> Bool
        let requestSpeechAuthorization: @Sendable () async -> Bool
        let makeRecognizer: @Sendable (Locale) -> (any SpeechRecognizerProtocol)?
        let makeAudioSession: @Sendable () -> any SpeechAudioSessionProtocol
        let makeAudioEngine: @Sendable () -> any SpeechAudioEngineProtocol
        let prefersModernSpeechAnalyzer: Bool

        init(
            requestRecordPermission: @escaping @Sendable () async -> Bool,
            requestSpeechAuthorization: @escaping @Sendable () async -> Bool,
            makeRecognizer: @escaping @Sendable (Locale) -> (any SpeechRecognizerProtocol)?,
            makeAudioSession: @escaping @Sendable () -> any SpeechAudioSessionProtocol,
            makeAudioEngine: @escaping @Sendable () -> any SpeechAudioEngineProtocol,
            prefersModernSpeechAnalyzer: Bool = false
        ) {
            self.requestRecordPermission = requestRecordPermission
            self.requestSpeechAuthorization = requestSpeechAuthorization
            self.makeRecognizer = makeRecognizer
            self.makeAudioSession = makeAudioSession
            self.makeAudioEngine = makeAudioEngine
            self.prefersModernSpeechAnalyzer = prefersModernSpeechAnalyzer
        }

        static var live: Dependencies {
            Dependencies(
                requestRecordPermission: {
                    await AVAudioApplication.requestRecordPermission()
                },
                requestSpeechAuthorization: {
                    await withCheckedContinuation { continuation in
                        SFSpeechRecognizer.requestAuthorization { status in
                            continuation.resume(returning: status == .authorized)
                        }
                    }
                },
                makeRecognizer: { locale in
                    SFSpeechRecognizer(locale: locale).map(SystemSpeechRecognizer.init)
                },
                makeAudioSession: {
                    SystemSpeechAudioSession()
                },
                makeAudioEngine: {
                    SystemSpeechAudioEngine()
                },
                prefersModernSpeechAnalyzer: true
            )
        }
    }

    private enum SessionPhase {
        case idle
        case listening(generation: UInt64, onEvent: @Sendable (SpeechBackendEvent) -> Void)
        case finalizing(generation: UInt64, onEvent: @Sendable (SpeechBackendEvent) -> Void)
    }

    private let locale: Locale
    private let dependencies: Dependencies
    private let lifecycleQueue = DispatchQueue(label: "com.pocketshell.voice.speech-engine")

    private var customVocabularyRaw: String
    private var activeGeneration: UInt64 = 0
    private var sessionPhase: SessionPhase = .idle
    private var audioSession: (any SpeechAudioSessionProtocol)?
    private var audioEngine: (any SpeechAudioEngineProtocol)?
    private var recognitionRequest: (any SpeechRecognitionRequestProtocol)?
    private var recognitionTask: (any SpeechRecognitionTaskProtocol)?
    private var hasInstalledTap: Bool = false
    private var isAudioSessionActive: Bool = false

    #if compiler(>=6.2)
    private final class UncheckedBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }

    private var modernAnalyzerStopHandler: (@Sendable () async -> Void)?
    private var modernAnalyzerCancelHandler: (@Sendable () async -> Void)?
    private var modernAnalyzerSyncTeardown: (@Sendable () -> Void)?
    #endif

    public convenience init(
        locale: Locale = .current,
        customVocabulary: String = ""
    ) {
        self.init(locale: locale, customVocabulary: customVocabulary, dependencies: .live)
    }

    init(
        locale: Locale = .current,
        customVocabulary: String = "",
        dependencies: Dependencies
    ) {
        self.locale = locale
        self.customVocabularyRaw = customVocabulary
        self.dependencies = dependencies
    }

    /// Updates user-supplied comma-separated developer vocabulary merged into `contextualStrings`.
    public func updateCustomVocabulary(_ raw: String) {
        lifecycleQueue.sync {
            customVocabularyRaw = raw
        }
    }

    /// Returns the merged developer + custom vocabulary currently applied to recognition requests.
    public var effectiveContextualStrings: [String] {
        lifecycleQueue.sync {
            DeveloperVoiceVocabulary.mergedVocabulary(customRaw: customVocabularyRaw)
        }
    }

    deinit {
        #if compiler(>=6.2)
        let syncTeardown = modernAnalyzerSyncTeardown
        modernAnalyzerStopHandler = nil
        modernAnalyzerCancelHandler = nil
        modernAnalyzerSyncTeardown = nil
        syncTeardown?()
        #endif
        cancelAllOnQueue(cancelTask: true)
    }

    public func requestPermissions() async -> VoicePermissionStatus {
        let micGranted = await dependencies.requestRecordPermission()
        guard micGranted else {
            return .microphoneDenied
        }

        let speechGranted = await dependencies.requestSpeechAuthorization()
        return speechGranted ? .authorized : .speechDenied
    }

    public func startRecognition(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) async throws {
        #if compiler(>=6.2)
        let priorCancel: (@Sendable () async -> Void)? = lifecycleQueue.sync {
            let handler = modernAnalyzerCancelHandler
            modernAnalyzerStopHandler = nil
            modernAnalyzerCancelHandler = nil
            modernAnalyzerSyncTeardown = nil
            return handler
        }
        if let priorCancel {
            await priorCancel()
        }

        if dependencies.prefersModernSpeechAnalyzer, #available(iOS 26.0, *) {
            if try await startModernSpeechAnalyzerIfSupported(onEvent: onEvent) {
                return
            }
        }
        #endif

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            lifecycleQueue.async {
                do {
                    try self.startRecognitionOnQueue(onEvent: onEvent)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func stopRecognition() async {
        #if compiler(>=6.2)
        let stopModern: (@Sendable () async -> Void)? = lifecycleQueue.sync {
            let handler = modernAnalyzerStopHandler
            modernAnalyzerStopHandler = nil
            modernAnalyzerCancelHandler = nil
            modernAnalyzerSyncTeardown = nil
            return handler
        }
        if let stopModern {
            await stopModern()
            return
        }
        #endif

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lifecycleQueue.async {
                self.stopRecognitionOnQueue()
                continuation.resume()
            }
        }
    }

    public func cancelRecognition() async {
        #if compiler(>=6.2)
        let cancelModern: (@Sendable () async -> Void)? = lifecycleQueue.sync {
            let handler = modernAnalyzerCancelHandler
            modernAnalyzerStopHandler = nil
            modernAnalyzerCancelHandler = nil
            modernAnalyzerSyncTeardown = nil
            return handler
        }
        if let cancelModern {
            await cancelModern()
            return
        }
        #endif

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lifecycleQueue.async {
                self.cancelAllOnQueue(cancelTask: true)
                continuation.resume()
            }
        }
    }

    #if compiler(>=6.2)
    /// Uses Apple's native iOS 26+ `SpeechAnalyzer` + `SpeechTranscriber` pipeline when the locale
    /// is supported on-device, returning `false` to fall back cleanly to `SFSpeechRecognizer`.
    @available(iOS 26.0, *)
    private func startModernSpeechAnalyzerIfSupported(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) async throws -> Bool {
        guard let supportedLocale = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            return false
        }

        let transcriber = SpeechTranscriber(
            locale: supportedLocale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
        let installedLocales = await SpeechTranscriber.installedLocales
        guard installedLocales.contains(where: { $0.identifier == supportedLocale.identifier }) else {
            return false
        }

        lifecycleQueue.sync {
            cancelAllOnQueue(cancelTask: true)
        }

        let session = dependencies.makeAudioSession()
        do {
            try session.configureAndActivate()
        } catch {
            throw VoiceError.audioSessionFailed(error.localizedDescription)
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            try? session.deactivate()
            throw VoiceError.audioEngineFailed("No active audio input format available.")
        }

        let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        let converter: AVAudioConverter?
        if let analyzerFormat, analyzerFormat != inputFormat {
            converter = AVAudioConverter(from: inputFormat, to: analyzerFormat)
        } else {
            converter = nil
        }

        let converterBox = UncheckedBox(converter)
        let analyzerFormatBox = UncheckedBox(analyzerFormat)
        let inputFormatBox = UncheckedBox(inputFormat)

        let inputPair = AsyncStream.makeStream(of: AnalyzerInput.self)
        let inputContinuation = inputPair.continuation

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            let rms = Self.computeRMS(from: buffer)
            onEvent(.audioLevel(Self.normalizedAudioLevel(rms: rms)))

            if let activeConverter = converterBox.value,
               let targetFormat = analyzerFormatBox.value {
                let ratio = targetFormat.sampleRate / inputFormatBox.value.sampleRate
                let frameCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
                if let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frameCapacity) {
                    var error: NSError?
                    var didSupplyBuffer = false
                    let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                        if didSupplyBuffer {
                            outStatus.pointee = .noDataNow
                            return nil
                        }
                        didSupplyBuffer = true
                        outStatus.pointee = .haveData
                        return buffer
                    }
                    activeConverter.convert(to: converted, error: &error, withInputFrom: inputBlock)
                    if error == nil, converted.frameLength > 0 {
                        inputContinuation.yield(AnalyzerInput(buffer: converted))
                    }
                }
            } else {
                inputContinuation.yield(AnalyzerInput(buffer: buffer))
            }
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            onEvent(.finalTranscript(text))
                        }
                    } else {
                        onEvent(.partialTranscript(text))
                    }
                }
                onEvent(.ended)
            } catch is CancellationError {
            } catch {
                onEvent(.failed(.recognitionFailed(error.localizedDescription)))
            }
        }

        engine.prepare()
        do {
            try engine.start()
            try await analyzer.start(inputSequence: inputPair.stream)
        } catch {
            if engine.isRunning { engine.stop() }
            inputNode.removeTap(onBus: 0)
            inputContinuation.finish()
            resultsTask.cancel()
            try? session.deactivate()
            throw VoiceError.audioEngineFailed(error.localizedDescription)
        }

        let engineBox = UncheckedBox(engine)
        let sessionBox = UncheckedBox(session)
        let stopAudioOnly: @Sendable () -> Void = {
            if engineBox.value.isRunning {
                engineBox.value.stop()
            }
            engineBox.value.inputNode.removeTap(onBus: 0)
            try? sessionBox.value.deactivate()
        }

        lifecycleQueue.sync {
            modernAnalyzerStopHandler = {
                stopAudioOnly()
                inputContinuation.finish()
                try? await analyzer.finalizeAndFinishThroughEndOfInput()
            }
            modernAnalyzerCancelHandler = {
                stopAudioOnly()
                inputContinuation.finish()
                resultsTask.cancel()
                await analyzer.cancelAndFinishNow()
            }
            modernAnalyzerSyncTeardown = {
                stopAudioOnly()
                inputContinuation.finish()
                resultsTask.cancel()
            }
        }

        return true
    }
    #endif

    // MARK: - Audio Metering Helpers

    /// Converts an RMS signal amplitude into a smooth `0...1` visual meter level using a decibel scale (`-55 dB` to `-5 dB`).
    public static func normalizedAudioLevel(rms: Float) -> CGFloat {
        guard rms.isFinite, rms > 0 else {
            return 0
        }
        let minDb: Float = -55.0
        let maxDb: Float = -5.0
        let db = 20.0 * log10(max(rms, 1e-6))
        let normalized = (db - minDb) / (maxDb - minDb)
        return CGFloat(min(max(normalized, 0), 1))
    }

    private static func computeRMS(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else {
            return 0
        }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else {
            return 0
        }
        let samples = channelData[0]
        var sumOfSquares: Float = 0
        for index in 0..<frameCount {
            let sample = samples[index]
            sumOfSquares += sample * sample
        }
        return sqrt(sumOfSquares / Float(frameCount))
    }

    // MARK: - Serialized Lifecycle

    private func startRecognitionOnQueue(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) throws {
        cancelAllOnQueue(cancelTask: true)

        guard let recognizer = dependencies.makeRecognizer(locale), recognizer.isAvailable else {
            throw VoiceError.recognizerUnavailable(localeIdentifier: locale.identifier)
        }

        guard recognizer.supportsOnDeviceRecognition else {
            throw VoiceError.onDeviceRecognitionUnavailable(localeIdentifier: locale.identifier)
        }

        let session = dependencies.makeAudioSession()
        do {
            try session.configureAndActivate()
        } catch {
            throw VoiceError.audioSessionFailed(error.localizedDescription)
        }
        audioSession = session
        isAudioSessionActive = true

        let engine = dependencies.makeAudioEngine()
        let request = recognizer.makeRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = true
        request.contextualStrings = DeveloperVoiceVocabulary.mergedVocabulary(customRaw: customVocabularyRaw)

        activeGeneration &+= 1
        let generation = activeGeneration
        audioEngine = engine
        recognitionRequest = request
        sessionPhase = .listening(generation: generation, onEvent: onEvent)

        guard let recordingFormat = engine.inputFormat,
              recordingFormat.sampleRate > 0,
              recordingFormat.channelCount > 0 else {
            cancelAllOnQueue(cancelTask: true)
            throw VoiceError.audioEngineFailed("No active audio input format available.")
        }

        engine.installInputTap(bufferSize: 1024, format: recordingFormat) { [request, onEvent] buffer in
            request.append(buffer)
            let rms = Self.computeRMS(from: buffer)
            let level = Self.normalizedAudioLevel(rms: rms)
            onEvent(.audioLevel(level))
        }
        hasInstalledTap = true

        let task = request.startTask { [weak self] payload in
            guard let self else { return }
            self.lifecycleQueue.async { [weak self] in
                self?.handleRecognitionCallbackOnQueue(payload, generation: generation)
            }
        }
        recognitionTask = task

        engine.prepare()
        do {
            try engine.start()
        } catch {
            cancelAllOnQueue(cancelTask: true)
            throw VoiceError.audioEngineFailed(error.localizedDescription)
        }
    }

    private func stopRecognitionOnQueue() {
        stopAudioCaptureOnQueue()

        switch sessionPhase {
        case .idle, .finalizing:
            return
        case let .listening(generation, onEvent):
            let request = recognitionRequest
            recognitionRequest = nil
            request?.endAudio()

            if let task = recognitionTask {
                sessionPhase = .finalizing(generation: generation, onEvent: onEvent)
                task.finish()
            } else {
                activeGeneration &+= 1
                sessionPhase = .idle
            }
        }
    }

    private func handleRecognitionCallbackOnQueue(
        _ payload: SpeechRecognitionResultPayload,
        generation: UInt64
    ) {
        switch sessionPhase {
        case let .listening(currentGeneration, onEvent) where currentGeneration == generation:
            if let text = payload.formattedText {
                if payload.isFinal {
                    cancelAllOnQueue(cancelTask: false)
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        onEvent(.finalTranscript(text))
                    }
                    onEvent(.ended)
                    return
                }
                onEvent(.partialTranscript(text))
            }

            if let errorDescription = payload.errorDescription {
                cancelAllOnQueue(cancelTask: true)
                onEvent(.failed(.recognitionFailed(errorDescription)))
            }

        case let .finalizing(currentGeneration, onEvent) where currentGeneration == generation:
            if let text = payload.formattedText {
                let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if payload.isFinal {
                    finishFinalizingOnQueue()
                    if hasText {
                        onEvent(.finalTranscript(text))
                    }
                    onEvent(.ended)
                    return
                }
                if hasText {
                    onEvent(.partialTranscript(text))
                }
            }

            if payload.errorDescription != nil {
                finishFinalizingOnQueue()
                onEvent(.ended)
            }

        case .idle, .listening, .finalizing:
            return
        }
    }

    private func finishFinalizingOnQueue() {
        activeGeneration &+= 1
        sessionPhase = .idle
        recognitionRequest = nil
        recognitionTask = nil
    }

    private func stopAudioCaptureOnQueue() {
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            if hasInstalledTap {
                engine.removeInputTap()
            }
        }
        audioEngine = nil
        hasInstalledTap = false

        if isAudioSessionActive {
            try? audioSession?.deactivate()
            audioSession = nil
            isAudioSessionActive = false
        }
    }

    private func cancelAllOnQueue(cancelTask: Bool) {
        activeGeneration &+= 1
        sessionPhase = .idle
        stopAudioCaptureOnQueue()

        let request = recognitionRequest
        recognitionRequest = nil
        request?.endAudio()

        let task = recognitionTask
        recognitionTask = nil
        if cancelTask {
            task?.cancel()
        } else {
            task?.finish()
        }
    }
}
