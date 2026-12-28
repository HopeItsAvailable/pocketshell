import AVFoundation
import CoreGraphics
import Dispatch
import Foundation
import os

/// Configuration for OpenAI-compatible `/v1/audio/transcriptions` Whisper endpoints
/// (Groq Whisper, OpenAI, or self-hosted `faster-whisper` over Tailscale).
public struct WhisperAPIVoiceConfiguration: Equatable, Sendable {
    public static let defaultEndpointURLString = "https://api.groq.com/openai/v1/audio/transcriptions"
    public static let defaultModel = "whisper-large-v3-turbo"

    public var endpointURLString: String
    public var model: String
    public var apiKey: String?
    public var language: String?
    public var prompt: String?

    public init(
        endpointURLString: String = Self.defaultEndpointURLString,
        model: String = Self.defaultModel,
        apiKey: String? = nil,
        language: String? = nil,
        prompt: String? = nil
    ) {
        self.endpointURLString = endpointURLString
        self.model = model
        self.apiKey = apiKey
        self.language = language
        self.prompt = prompt
    }

    /// Validates that the configured endpoint is an `http://` or `https://` URL with a non-empty host.
    public var validatedEndpointURL: URL? {
        let trimmed = endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? Self.defaultEndpointURLString : trimmed
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    public var effectiveModel: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultModel : trimmed
    }

    public var effectiveAPIKey: String? {
        guard let trimmed = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Pure-Swift PCM resampler and RIFF WAVE (16 kHz, 16-bit signed mono) encoder for Whisper API uploads.
public enum WhisperWAVEncoder {
    public static let targetSampleRate: Int = 16_000

    /// Extracts mono float samples from an `AVAudioPCMBuffer` and resamples them to 16 kHz Int16 PCM.
    public static func extractPCM16MonoSamples(
        from buffer: AVAudioPCMBuffer,
        targetSampleRate: Int = Self.targetSampleRate
    ) -> [Int16] {
        guard let channelData = buffer.floatChannelData else { return [] }
        let frameCount = Int(buffer.frameLength)
        let channelCount = max(1, Int(buffer.format.channelCount))
        let sourceRate = buffer.format.sampleRate
        guard frameCount > 0, sourceRate > 0, targetSampleRate > 0 else { return [] }

        var mono = [Float](repeating: 0, count: frameCount)
        if channelCount == 1 {
            let src = channelData[0]
            for i in 0..<frameCount {
                mono[i] = src[i]
            }
        } else {
            let scale = 1.0 / Float(channelCount)
            for i in 0..<frameCount {
                var sum: Float = 0
                for ch in 0..<channelCount {
                    sum += channelData[ch][i]
                }
                mono[i] = sum * scale
            }
        }

        return resampleFloatToPCM16(
            mono,
            sourceSampleRate: sourceRate,
            targetSampleRate: Double(targetSampleRate)
        )
    }

    /// Linearly resamples mono floating-point samples in `-1...1` to Int16 PCM at `targetSampleRate`.
    public static func resampleFloatToPCM16(
        _ samples: [Float],
        sourceSampleRate: Double,
        targetSampleRate: Double = Double(Self.targetSampleRate)
    ) -> [Int16] {
        guard !samples.isEmpty, sourceSampleRate > 0, targetSampleRate > 0 else { return [] }

        let ratio = sourceSampleRate / targetSampleRate
        let outputCount = max(1, Int((Double(samples.count) / ratio).rounded(.down)))
        var output = [Int16]()
        output.reserveCapacity(outputCount)

        for outIndex in 0..<outputCount {
            let srcPos = Double(outIndex) * ratio
            let idx0 = min(Int(srcPos), samples.count - 1)
            let idx1 = min(idx0 + 1, samples.count - 1)
            let frac = Float(srcPos - Double(idx0))
            let interpolated = samples[idx0] + (samples[idx1] - samples[idx0]) * frac
            let clamped = min(max(interpolated, -1.0), 1.0)
            let scaled = (clamped * Float(Int16.max)).rounded()
            output.append(Int16(clamping: Int(scaled)))
        }
        return output
    }

    /// Wraps 16-bit signed mono PCM samples in a valid 44-byte RIFF/WAVE header.
    public static func encodeWAV(
        pcm16MonoSamples samples: [Int16],
        sampleRate: Int = Self.targetSampleRate
    ) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * MemoryLayout<Int16>.size)
        let chunkSize = 36 + dataSize

        var data = Data()
        data.reserveCapacity(44 + Int(dataSize))

        func appendUInt32LE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt16LE(_ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        // RIFF header
        data.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(chunkSize)
        data.append(contentsOf: "WAVE".utf8)

        // fmt subchunk
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(16) // PCM fmt chunk size
        appendUInt16LE(1)  // PCM format tag
        appendUInt16LE(numChannels)
        appendUInt32LE(UInt32(sampleRate))
        appendUInt32LE(byteRate)
        appendUInt16LE(blockAlign)
        appendUInt16LE(bitsPerSample)

        // data subchunk
        data.append(contentsOf: "data".utf8)
        appendUInt32LE(dataSize)

        for sample in samples {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        return data
    }
}

/// Builds OpenAI-compatible `multipart/form-data` requests for `/v1/audio/transcriptions` and
/// parses both transcription payloads and structured API errors.
public enum WhisperMultipartBuilder {
    private struct TranscriptionResponse: Decodable {
        let text: String
    }

    private struct ErrorEnvelope: Decodable {
        struct ErrorBody: Decodable {
            let message: String?
        }
        let error: ErrorBody?
        let detail: String?
    }

    public static func makeRequest(
        configuration: WhisperAPIVoiceConfiguration,
        wavData: Data,
        boundary: String = "PocketshellWhisper-\(UUID().uuidString)"
    ) throws -> URLRequest {
        guard let url = configuration.validatedEndpointURL else {
            throw VoiceError.recognitionFailed("Invalid Whisper endpoint URL.")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let apiKey = configuration.effectiveAPIKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        var body = Data()

        func appendField(name: String, value: String) {
            body.append(contentsOf: "--\(boundary)\r\n".utf8)
            body.append(contentsOf: "Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8)
            body.append(contentsOf: "\(value)\r\n".utf8)
        }

        // File field (`dictation.wav`)
        body.append(contentsOf: "--\(boundary)\r\n".utf8)
        body.append(contentsOf: "Content-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: audio/wav\r\n\r\n".utf8)
        body.append(wavData)
        body.append(contentsOf: "\r\n".utf8)

        appendField(name: "model", value: configuration.effectiveModel)
        appendField(name: "response_format", value: "json")

        if let language = configuration.language?.trimmingCharacters(in: .whitespacesAndNewlines),
           !language.isEmpty {
            appendField(name: "language", value: language)
        }

        if let prompt = configuration.prompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prompt.isEmpty {
            // Whisper prompt tokens are bounded; keep concise.
            let truncated = String(prompt.prefix(600))
            appendField(name: "prompt", value: truncated)
        }

        body.append(contentsOf: "--\(boundary)--\r\n".utf8)
        request.httpBody = body
        return request
    }

    public static func parseResponse(data: Data, statusCode: Int) throws -> String {
        guard (200...299).contains(statusCode) else {
            if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
                if let msg = envelope.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
                    throw VoiceError.recognitionFailed(msg)
                }
                if let detail = envelope.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                    throw VoiceError.recognitionFailed(detail)
                }
            }
            if let plain = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !plain.isEmpty {
                throw VoiceError.recognitionFailed("Whisper API error (HTTP \(statusCode)): \(String(plain.prefix(160)))")
            }
            throw VoiceError.recognitionFailed("Whisper API error (HTTP \(statusCode)).")
        }

        if let decoded = try? JSONDecoder().decode(TranscriptionResponse.self, from: data) {
            return decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let plain = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plain.isEmpty {
            return plain
        }

        throw VoiceError.recognitionFailed("Whisper API returned an unreadable response.")
    }
}

/// Speech recognition backend that captures 16 kHz mono WAV audio via `AVAudioEngine` (emitting
/// live waveform levels) and uploads it to any OpenAI-compatible `/v1/audio/transcriptions` endpoint.
public final class WhisperAPIVoiceEngine: SpeechRecognitionBackendProtocol, @unchecked Sendable {
    struct Dependencies: Sendable {
        let requestRecordPermission: @Sendable () async -> Bool
        let makeAudioSession: @Sendable () -> any SpeechAudioSessionProtocol
        let makeAudioEngine: @Sendable () -> any SpeechAudioEngineProtocol
        let urlSession: URLSession

        static func live(urlSession: URLSession = .shared) -> Dependencies {
            Dependencies(
                requestRecordPermission: {
                    await AVAudioApplication.requestRecordPermission()
                },
                makeAudioSession: {
                    WhisperSystemAudioSession()
                },
                makeAudioEngine: {
                    WhisperSystemAudioEngine()
                },
                urlSession: urlSession
            )
        }
    }

    public var supportsLivePartialTranscripts: Bool { false }

    private let lifecycleQueue = DispatchQueue(label: "com.pocketshell.voice.whisper-engine")
    private let dependencies: Dependencies
    private let sampleBufferLock = OSAllocatedUnfairLock(initialState: [Int16]())

    private var configuration: WhisperAPIVoiceConfiguration
    private var activeGeneration: UInt64 = 0
    private var activeEventHandler: (@Sendable (SpeechBackendEvent) -> Void)?
    private var audioSession: (any SpeechAudioSessionProtocol)?
    private var audioEngine: (any SpeechAudioEngineProtocol)?
    private var hasInstalledTap: Bool = false
    private var isAudioSessionActive: Bool = false
    private var uploadTask: Task<Void, Never>?

    public convenience init(
        configuration: WhisperAPIVoiceConfiguration = WhisperAPIVoiceConfiguration(),
        urlSession: URLSession = .shared
    ) {
        self.init(configuration: configuration, dependencies: .live(urlSession: urlSession))
    }

    init(
        configuration: WhisperAPIVoiceConfiguration,
        dependencies: Dependencies
    ) {
        self.configuration = configuration
        self.dependencies = dependencies
    }

    deinit {
        cancelAllOnQueue()
    }

    public func updateConfiguration(_ newConfiguration: WhisperAPIVoiceConfiguration) {
        lifecycleQueue.sync {
            self.configuration = newConfiguration
        }
    }

    public func requestPermissions() async -> VoicePermissionStatus {
        let micGranted = await dependencies.requestRecordPermission()
        return micGranted ? .authorized : .microphoneDenied
    }

    public func startRecognition(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            lifecycleQueue.async {
                do {
                    try self.startRecordingOnQueue(onEvent: onEvent)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func stopRecognition() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lifecycleQueue.async {
                self.stopAndUploadOnQueue()
                continuation.resume()
            }
        }
    }

    public func cancelRecognition() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lifecycleQueue.async {
                self.cancelAllOnQueue()
                continuation.resume()
            }
        }
    }

    // MARK: - Private Recording & Upload

    private func startRecordingOnQueue(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) throws {
        cancelAllOnQueue()

        guard configuration.validatedEndpointURL != nil else {
            throw VoiceError.recognitionFailed("Invalid Whisper endpoint URL. Check Settings → Voice Control.")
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
        guard let inputFormat = engine.inputFormat,
              inputFormat.sampleRate > 0,
              inputFormat.channelCount > 0 else {
            cancelAllOnQueue()
            throw VoiceError.audioEngineFailed("No active audio input format available.")
        }

        sampleBufferLock.withLock { $0.removeAll(keepingCapacity: true) }
        activeGeneration &+= 1
        activeEventHandler = onEvent
        audioEngine = engine

        let sampleLock = self.sampleBufferLock
        engine.installInputTap(bufferSize: 1024, format: inputFormat) { buffer in
            let samples = WhisperWAVEncoder.extractPCM16MonoSamples(from: buffer)
            if !samples.isEmpty {
                sampleLock.withLock { storage in
                    // Cap single-segment buffer to ~5 minutes at 16 kHz mono (~9.6 MB WAV).
                    let maxSamples = WhisperWAVEncoder.targetSampleRate * 300
                    if storage.count < maxSamples {
                        storage.append(contentsOf: samples.prefix(maxSamples - storage.count))
                    }
                }
            }
            let rms = Self.computeRMS(from: buffer)
            onEvent(.audioLevel(AppleSpeechVoiceEngine.normalizedAudioLevel(rms: rms)))
        }
        hasInstalledTap = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            cancelAllOnQueue()
            throw VoiceError.audioEngineFailed(error.localizedDescription)
        }
    }

    private func stopAndUploadOnQueue() {
        stopAudioCaptureOnQueue()

        guard let onEvent = activeEventHandler else {
            return
        }
        let generation = activeGeneration
        let configSnapshot = configuration
        let samples = sampleBufferLock.withLock { storage -> [Int16] in
            let copy = storage
            storage.removeAll(keepingCapacity: false)
            return copy
        }

        guard !samples.isEmpty else {
            activeEventHandler = nil
            onEvent(.ended)
            return
        }

        let wavData = WhisperWAVEncoder.encodeWAV(pcm16MonoSamples: samples)
        let urlSession = dependencies.urlSession

        uploadTask?.cancel()
        uploadTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let request = try WhisperMultipartBuilder.makeRequest(
                    configuration: configSnapshot,
                    wavData: wavData
                )
                let (data, response) = try await urlSession.data(for: request)
                guard !Task.isCancelled else { return }

                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                let transcript = try WhisperMultipartBuilder.parseResponse(
                    data: data,
                    statusCode: statusCode
                )

                self?.deliverUploadOutcome(
                    generation: generation,
                    onEvent: onEvent,
                    result: .success(transcript)
                )
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch let voiceError as VoiceError {
                self?.deliverUploadOutcome(
                    generation: generation,
                    onEvent: onEvent,
                    result: .failure(voiceError)
                )
            } catch {
                self?.deliverUploadOutcome(
                    generation: generation,
                    onEvent: onEvent,
                    result: .failure(.recognitionFailed(error.localizedDescription))
                )
            }
        }
    }

    private func deliverUploadOutcome(
        generation: UInt64,
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void,
        result: Result<String, VoiceError>
    ) {
        lifecycleQueue.async {
            guard self.activeGeneration == generation else { return }
            self.activeEventHandler = nil
            self.uploadTask = nil

            switch result {
            case let .success(text):
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    onEvent(.finalTranscript(text))
                }
                onEvent(.ended)
            case let .failure(error):
                onEvent(.failed(error))
            }
        }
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

    private func cancelAllOnQueue() {
        activeGeneration &+= 1
        activeEventHandler = nil
        uploadTask?.cancel()
        uploadTask = nil
        sampleBufferLock.withLock { $0.removeAll(keepingCapacity: false) }
        stopAudioCaptureOnQueue()
    }

    private static func computeRMS(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        let samples = channelData[0]
        var sumOfSquares: Float = 0
        for index in 0..<frameCount {
            let sample = samples[index]
            sumOfSquares += sample * sample
        }
        return sqrt(sumOfSquares / Float(frameCount))
    }
}

private final class WhisperSystemAudioSession: SpeechAudioSessionProtocol {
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

private final class WhisperSystemAudioEngine: SpeechAudioEngineProtocol {
    private let engine = AVAudioEngine()

    var isRunning: Bool { engine.isRunning }

    var inputFormat: AVAudioFormat? {
        engine.inputNode.outputFormat(forBus: 0)
    }

    func installInputTap(
        bufferSize: AVAudioFrameCount,
        format: AVAudioFormat,
        block: @escaping (AVAudioPCMBuffer) -> Void
    ) {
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

/// Active voice engine selector routed by `RoutingSpeechBackend`.
public enum SpeechBackendRoute: Equatable, Sendable {
    case appleOnDevice
    case whisperAPI
}

/// Thread-safe backend router allowing `VoiceSessionStateMachine` to stay stable while
/// dynamically switching between Apple On-Device Speech and OpenAI-Compatible Whisper API.
public final class RoutingSpeechBackend: SpeechRecognitionBackendProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var route: SpeechBackendRoute
        var inFlightRoute: SpeechBackendRoute?
    }

    public let appleBackend: any SpeechRecognitionBackendProtocol
    public let whisperBackend: any SpeechRecognitionBackendProtocol
    private let stateLock: OSAllocatedUnfairLock<State>

    public init(
        appleBackend: any SpeechRecognitionBackendProtocol = AppleSpeechVoiceEngine(),
        whisperBackend: any SpeechRecognitionBackendProtocol = WhisperAPIVoiceEngine(),
        initialRoute: SpeechBackendRoute = .appleOnDevice
    ) {
        self.appleBackend = appleBackend
        self.whisperBackend = whisperBackend
        self.stateLock = OSAllocatedUnfairLock(
            initialState: State(route: initialRoute, inFlightRoute: nil)
        )
    }

    public var currentRoute: SpeechBackendRoute {
        stateLock.withLock { $0.route }
    }

    public func setRoute(_ route: SpeechBackendRoute) {
        stateLock.withLock { $0.route = route }
    }

    public var supportsLivePartialTranscripts: Bool {
        let route = stateLock.withLock { $0.inFlightRoute ?? $0.route }
        return backend(for: route).supportsLivePartialTranscripts
    }

    public func requestPermissions() async -> VoicePermissionStatus {
        let route = stateLock.withLock { $0.route }
        return await backend(for: route).requestPermissions()
    }

    public func startRecognition(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) async throws {
        let route = stateLock.withLock { state -> SpeechBackendRoute in
            state.inFlightRoute = state.route
            return state.route
        }
        do {
            try await backend(for: route).startRecognition(onEvent: onEvent)
        } catch {
            stateLock.withLock { state in
                if state.inFlightRoute == route {
                    state.inFlightRoute = nil
                }
            }
            throw error
        }
    }

    public func stopRecognition() async {
        let route = stateLock.withLock { state -> SpeechBackendRoute in
            let active = state.inFlightRoute ?? state.route
            state.inFlightRoute = nil
            return active
        }
        await backend(for: route).stopRecognition()
    }

    public func cancelRecognition() async {
        let route = stateLock.withLock { state -> SpeechBackendRoute in
            let active = state.inFlightRoute ?? state.route
            state.inFlightRoute = nil
            return active
        }
        await backend(for: route).cancelRecognition()
    }

    private func backend(for route: SpeechBackendRoute) -> any SpeechRecognitionBackendProtocol {
        switch route {
        case .appleOnDevice:
            return appleBackend
        case .whisperAPI:
            return whisperBackend
        }
    }
}
