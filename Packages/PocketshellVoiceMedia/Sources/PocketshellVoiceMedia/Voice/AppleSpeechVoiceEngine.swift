import AVFoundation
import CoreGraphics
import Dispatch
import Foundation
import Speech

/// Production on-device speech recognition engine backed by Apple's `SFSpeechRecognizer`
/// (`requiresOnDeviceRecognition = true`) and `AVAudioEngine`.
///
/// Guarantees clean `AVAudioSession` activation/deactivation, input tap removal, and
/// `AVAudioEngine` shutdown on every stop, cancel, completion, and error path.
public final class AppleSpeechVoiceEngine: SpeechRecognitionBackendProtocol, @unchecked Sendable {
    private enum SessionPhase {
        case idle
        case listening(generation: UInt64, onEvent: @Sendable (SpeechBackendEvent) -> Void)
        case finalizing(generation: UInt64, onEvent: @Sendable (SpeechBackendEvent) -> Void)
    }

    private struct RecognitionCallbackPayload: Sendable {
        let formattedText: String?
        let isFinal: Bool
        let errorDescription: String?

        init(result: SFSpeechRecognitionResult?, error: (any Error)?) {
            self.formattedText = result?.bestTranscription.formattedString
            self.isFinal = result?.isFinal ?? false
            self.errorDescription = error?.localizedDescription
        }
    }

    private let locale: Locale
    private let lifecycleQueue = DispatchQueue(label: "com.pocketshell.voice.speech-engine")

    private var activeGeneration: UInt64 = 0
    private var sessionPhase: SessionPhase = .idle
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var hasInstalledTap: Bool = false
    private var isAudioSessionActive: Bool = false

    public init(locale: Locale = .current) {
        self.locale = locale
    }

    deinit {
        cancelAllOnQueue(cancelTask: true)
    }

    public func requestPermissions() async -> VoicePermissionStatus {
        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            return .microphoneDenied
        }

        let speechGranted = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }

        return speechGranted ? .authorized : .speechDenied
    }

    public func startRecognition(
        onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void
    ) async throws {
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
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lifecycleQueue.async {
                self.stopRecognitionOnQueue()
                continuation.resume()
            }
        }
    }

    public func cancelRecognition() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lifecycleQueue.async {
                self.cancelAllOnQueue(cancelTask: true)
                continuation.resume()
            }
        }
    }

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

        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw VoiceError.recognizerUnavailable(localeIdentifier: locale.identifier)
        }

        guard recognizer.supportsOnDeviceRecognition else {
            throw VoiceError.onDeviceRecognitionUnavailable(localeIdentifier: locale.identifier)
        }

        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.duckOthers, .defaultToSpeaker]
            )
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            throw VoiceError.audioSessionFailed(error.localizedDescription)
        }
        isAudioSessionActive = true

        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = true

        activeGeneration &+= 1
        let generation = activeGeneration
        audioEngine = engine
        recognitionRequest = request
        sessionPhase = .listening(generation: generation, onEvent: onEvent)

        let inputNode = engine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            cancelAllOnQueue(cancelTask: true)
            throw VoiceError.audioEngineFailed("No active audio input format available.")
        }

        // Install tap outside any MainActor context so CoreAudio's realtime thread executes safely.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [request, onEvent] buffer, _ in
            request.append(buffer)
            let rms = Self.computeRMS(from: buffer)
            let level = Self.normalizedAudioLevel(rms: rms)
            onEvent(.audioLevel(level))
        }
        hasInstalledTap = true

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            let payload = RecognitionCallbackPayload(result: result, error: error)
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
        _ payload: RecognitionCallbackPayload,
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
                engine.inputNode.removeTap(onBus: 0)
            }
        }
        audioEngine = nil
        hasInstalledTap = false

        if isAudioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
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
