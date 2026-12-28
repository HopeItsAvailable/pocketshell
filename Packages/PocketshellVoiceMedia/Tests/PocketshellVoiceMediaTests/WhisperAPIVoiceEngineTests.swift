import AVFoundation
import CoreGraphics
import Foundation
import os
import XCTest
@testable import PocketshellVoiceMedia

private final class MockWhisperURLProtocol: URLProtocol, @unchecked Sendable {
    private struct Storage: @unchecked Sendable {
        var capturedRequests: [URLRequest] = []
        var capturedBodies: [Data] = []
        var responseHandler: (@Sendable (URLRequest, Data) throws -> (HTTPURLResponse, Data))?
    }

    private static let storage = OSAllocatedUnfairLock(initialState: Storage())

    static func reset(
        handler: (@Sendable (URLRequest, Data) throws -> (HTTPURLResponse, Data))? = nil
    ) {
        storage.withLock { s in
            s.capturedRequests.removeAll()
            s.capturedBodies.removeAll()
            s.responseHandler = handler
        }
    }

    static var lastRequest: (request: URLRequest, body: Data)? {
        storage.withLock { s in
            guard let req = s.capturedRequests.last, let body = s.capturedBodies.last else { return nil }
            return (req, body)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let body = readBody(from: request)
        let handler = Self.storage.withLock { s -> (@Sendable (URLRequest, Data) throws -> (HTTPURLResponse, Data))? in
            s.capturedRequests.append(request)
            s.capturedBodies.append(body)
            return s.responseHandler
        }

        do {
            guard let handler else {
                throw URLError(.badServerResponse)
            }
            let (response, data) = try handler(request, body)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private func readBody(from request: URLRequest) -> Data {
        if let httpBody = request.httpBody {
            return httpBody
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                result.append(buffer, count: count)
            } else {
                break
            }
        }
        return result
    }
}

private final class WhisperFakeAudioSession: SpeechAudioSessionProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _isActive = false
    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isActive
    }
    func configureAndActivate() throws {
        lock.lock()
        _isActive = true
        lock.unlock()
    }
    func deactivate() throws {
        lock.lock()
        _isActive = false
        lock.unlock()
    }
}

private final class WhisperFakeAudioEngine: SpeechAudioEngineProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _isRunning = false
    private var tapBlock: ((AVAudioPCMBuffer) -> Void)?
    let inputFormat: AVAudioFormat?

    init(sampleRate: Double = 48_000, channels: AVAudioChannelCount = 1) {
        self.inputFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isRunning
    }

    func installInputTap(
        bufferSize: AVAudioFrameCount,
        format: AVAudioFormat,
        block: @escaping (AVAudioPCMBuffer) -> Void
    ) {
        lock.lock()
        tapBlock = block
        lock.unlock()
    }

    func removeInputTap() {
        lock.lock()
        tapBlock = nil
        lock.unlock()
    }

    func prepare() {}

    func start() throws {
        lock.lock()
        _isRunning = true
        lock.unlock()
    }

    func stop() {
        lock.lock()
        _isRunning = false
        lock.unlock()
    }

    func emitSampleBuffer(amplitude: Float = 0.25, frameCount: AVAudioFrameCount = 1024) throws {
        guard let format = inputFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw NSError(domain: "WhisperTest", code: 1)
        }
        buffer.frameLength = frameCount
        if let ptr = buffer.floatChannelData?[0] {
            for i in 0..<Int(frameCount) {
                ptr[i] = amplitude
            }
        }
        let block: ((AVAudioPCMBuffer) -> Void)?
        lock.lock()
        block = tapBlock
        lock.unlock()
        block?(buffer)
    }
}

private final class WhisperEventCollector: @unchecked Sendable {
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

final class WhisperAPIVoiceEngineTests: XCTestCase {
    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockWhisperURLProtocol.self]
        return URLSession(configuration: config)
    }

    func testWAVEncoderProducesValidRIFFHeaderAndResamplesTo16kHz() {
        let samples = WhisperWAVEncoder.resampleFloatToPCM16(
            Array(repeating: 0.5, count: 480),
            sourceSampleRate: 48_000,
            targetSampleRate: 16_000
        )
        XCTAssertEqual(samples.count, 160)

        let wav = WhisperWAVEncoder.encodeWAV(pcm16MonoSamples: samples, sampleRate: 16_000)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav[12..<16], encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: wav[36..<40], encoding: .ascii), "data")
        XCTAssertEqual(wav.count, 44 + 160 * 2)
    }

    func testMultipartUploadSendsBearerHeaderModelPromptAndParsesJSONTranscript() async throws {
        MockWhisperURLProtocol.reset { request, _ in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = Data(#"{"text":"  git status --short  "}"#.utf8)
            return (response, payload)
        }

        let session = WhisperFakeAudioSession()
        let audioEngine = WhisperFakeAudioEngine(sampleRate: 16_000, channels: 1)
        let collector = WhisperEventCollector()

        let config = WhisperAPIVoiceConfiguration(
            endpointURLString: "https://api.groq.com/openai/v1/audio/transcriptions",
            model: "whisper-large-v3-turbo",
            apiKey: "gsk_test_secret_key",
            prompt: "tmux, herdr, agy"
        )
        let engine = WhisperAPIVoiceEngine(
            configuration: config,
            dependencies: WhisperAPIVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                makeAudioSession: { session },
                makeAudioEngine: { audioEngine },
                urlSession: makeMockSession()
            )
        )

        XCTAssertFalse(engine.supportsLivePartialTranscripts)
        let perm = await engine.requestPermissions()
        XCTAssertEqual(perm, .authorized)

        try await engine.startRecognition { collector.append($0) }
        XCTAssertTrue(session.isActive)
        XCTAssertTrue(audioEngine.isRunning)

        try audioEngine.emitSampleBuffer(amplitude: 0.25, frameCount: 512)
        await engine.stopRecognition()

        XCTAssertFalse(session.isActive)
        XCTAssertFalse(audioEngine.isRunning)

        for _ in 0..<200 {
            if collector.events.contains(.ended) { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertTrue(collector.events.contains(.finalTranscript("git status --short")))
        XCTAssertTrue(collector.events.contains(.ended))

        let captured = try XCTUnwrap(MockWhisperURLProtocol.lastRequest)
        XCTAssertEqual(captured.request.httpMethod, "POST")
        XCTAssertEqual(captured.request.value(forHTTPHeaderField: "Authorization"), "Bearer gsk_test_secret_key")
        let contentType = try XCTUnwrap(captured.request.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary="))

        let bodyString = String(decoding: captured.body, as: UTF8.self)
        XCTAssertTrue(bodyString.contains("name=\"file\"; filename=\"dictation.wav\""))
        XCTAssertTrue(bodyString.contains("Content-Type: audio/wav"))
        XCTAssertTrue(bodyString.contains("RIFF"))
        XCTAssertTrue(bodyString.contains("name=\"model\"\r\n\r\nwhisper-large-v3-turbo"))
        XCTAssertTrue(bodyString.contains("name=\"response_format\"\r\n\r\njson"))
        XCTAssertTrue(bodyString.contains("name=\"prompt\"\r\n\r\ntmux, herdr, agy"))
    }

    func testSelfHostedEndpointOmitsAuthorizationHeaderAndSurfacesAPIErrors() async throws {
        // 1. Self-hosted endpoint with nil API key omits Authorization header
        let localConfig = WhisperAPIVoiceConfiguration(
            endpointURLString: "http://whisper-host.ts.net:8000/v1/audio/transcriptions",
            model: "Systran/faster-whisper-small",
            apiKey: nil
        )
        let localRequest = try WhisperMultipartBuilder.makeRequest(
            configuration: localConfig,
            wavData: WhisperWAVEncoder.encodeWAV(pcm16MonoSamples: [100, -100])
        )
        XCTAssertNil(localRequest.value(forHTTPHeaderField: "Authorization"))

        // 2. HTTP 401 structured OpenAI error surfaces non-silent .failed event
        MockWhisperURLProtocol.reset { request, _ in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 401,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = Data(#"{"error":{"message":"Invalid API key provided"}}"#.utf8)
            return (response, payload)
        }

        let audioEngine = WhisperFakeAudioEngine(sampleRate: 16_000)
        let collector = WhisperEventCollector()
        let engine = WhisperAPIVoiceEngine(
            configuration: localConfig,
            dependencies: WhisperAPIVoiceEngine.Dependencies(
                requestRecordPermission: { true },
                makeAudioSession: { WhisperFakeAudioSession() },
                makeAudioEngine: { audioEngine },
                urlSession: makeMockSession()
            )
        )

        try await engine.startRecognition { collector.append($0) }
        try audioEngine.emitSampleBuffer()
        await engine.stopRecognition()

        for _ in 0..<200 {
            if collector.events.contains(.failed(.recognitionFailed("Invalid API key provided"))) { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(collector.events.contains(.failed(.recognitionFailed("Invalid API key provided"))))
    }

    func testDeveloperVocabularyMergingAndRoutingSpeechBackendSwitching() {
        let merged = DeveloperVoiceVocabulary.mergedVocabulary(customRaw: "tmux, MyCustomCLI, formviz3d ; agy")
        XCTAssertTrue(merged.contains("tmux"))
        XCTAssertTrue(merged.contains("MyCustomCLI"))
        XCTAssertTrue(merged.contains("formviz3d"))
        // Deduplicates case-insensitively
        XCTAssertEqual(merged.filter { $0.lowercased() == "tmux" }.count, 1)
        XCTAssertEqual(merged.filter { $0.lowercased() == "agy" }.count, 1)

        let apple = AppleSpeechVoiceEngine(locale: Locale(identifier: "en_US"), customVocabulary: "MyCustomCLI")
        XCTAssertTrue(apple.effectiveContextualStrings.contains("MyCustomCLI"))

        let whisper = WhisperAPIVoiceEngine()
        let router = RoutingSpeechBackend(appleBackend: apple, whisperBackend: whisper, initialRoute: .appleOnDevice)
        XCTAssertTrue(router.supportsLivePartialTranscripts)

        router.setRoute(.whisperAPI)
        XCTAssertFalse(router.supportsLivePartialTranscripts)
    }

    func testWhisperConfigurationFallsBackToDefaultsWhenBlankAndRejectsMalformedURL() {
        let blank = WhisperAPIVoiceConfiguration(endpointURLString: "   ", model: "")
        XCTAssertEqual(blank.validatedEndpointURL?.absoluteString, WhisperAPIVoiceConfiguration.defaultEndpointURLString)
        XCTAssertEqual(blank.effectiveModel, WhisperAPIVoiceConfiguration.defaultModel)

        let malformed = WhisperAPIVoiceConfiguration(endpointURLString: "ftp://invalid.example/audio", model: "custom-model")
        XCTAssertNil(malformed.validatedEndpointURL)
        XCTAssertEqual(malformed.effectiveModel, "custom-model")
    }
}
