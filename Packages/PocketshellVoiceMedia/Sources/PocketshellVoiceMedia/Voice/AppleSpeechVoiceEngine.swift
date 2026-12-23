import AVFoundation
import CoreGraphics
import Foundation
import Speech

/// Production on-device speech recognition engine backed by Apple's `SFSpeechRecognizer`
/// (`requiresOnDeviceRecognition = true`) and `AVAudioEngine`.
///
/// Guarantees clean `AVAudioSession` activation/deactivation, input tap removal, and
/// `AVAudioEngine` shutdown on every stop, cancel, completion, and error path.
public final class AppleSpeechVoiceEngine: SpeechRecognitionBackendProtocol, @unchecked Sendable {
    private let locale: Locale
    private let requireOnDevice: Bool
    private let lock = NSLock()

    // Protected by `lock`.
    private var activeGeneration: UInt64 = 0
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var hasInstalledTap: Bool = false
    private var isAudioSessionActive: Bool = false

    public init(locale: Locale = .current, requireOnDevice: Bool = true) {
        self.locale = locale
        self.requireOnDevice = requireOnDevice
    }

    deinit {
        teardownResources(cancelTask: true, expectedGeneration: nil)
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
        // Ensure any previous session is cleanly torn down before starting a new one.
        teardownResources(cancelTask: true, expectedGeneration: nil)

        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw VoiceError.recognizerUnavailable(localeIdentifier: locale.identifier)
        }

        if requireOnDevice && !recognizer.supportsOnDeviceRecognition {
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

        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition

        let generation: UInt64 = withLock {
            activeGeneration &+= 1
            audioEngine = engine
            recognitionRequest = request
            isAudioSessionActive = true
            return activeGeneration
        }

        let inputNode = engine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            teardownResources(cancelTask: true, expectedGeneration: generation)
            throw VoiceError.audioEngineFailed("No active audio input format available.")
        }

        // Install tap outside any MainActor context so CoreAudio's realtime thread executes safely.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [request, onEvent] buffer, _ in
            request.append(buffer)
            let rms = Self.computeRMS(from: buffer)
            let level = Self.normalizedAudioLevel(rms: rms)
            onEvent(.audioLevel(level))
        }

        withLock {
            if activeGeneration == generation {
                hasInstalledTap = true
            }
        }

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            guard self.isCurrentGeneration(generation) else { return }

            if let result {
                let text = result.bestTranscription.formattedString
                if result.isFinal {
                    onEvent(.finalTranscript(text))
                    self.teardownResources(cancelTask: false, expectedGeneration: generation)
                    onEvent(.ended)
                    return
                } else {
                    onEvent(.partialTranscript(text))
                }
            }

            if let error {
                guard self.isCurrentGeneration(generation) else { return }
                self.teardownResources(cancelTask: true, expectedGeneration: generation)
                onEvent(.failed(.recognitionFailed(error.localizedDescription)))
            }
        }

        withLock {
            if activeGeneration == generation {
                recognitionTask = task
            } else {
                task.cancel()
            }
        }

        guard isCurrentGeneration(generation) else {
            teardownResources(cancelTask: true, expectedGeneration: nil)
            return
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            teardownResources(cancelTask: true, expectedGeneration: generation)
            throw VoiceError.audioEngineFailed(error.localizedDescription)
        }
    }

    public func stopRecognition() async {
        teardownResources(cancelTask: false, expectedGeneration: nil)
    }

    public func cancelRecognition() async {
        teardownResources(cancelTask: true, expectedGeneration: nil)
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

    // MARK: - Synchronized Teardown

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        withLock { activeGeneration == generation }
    }

    private func teardownResources(cancelTask: Bool, expectedGeneration: UInt64?) {
        let captured: (
            engine: AVAudioEngine?,
            request: SFSpeechAudioBufferRecognitionRequest?,
            task: SFSpeechRecognitionTask?,
            hadTap: Bool,
            shouldDeactivateSession: Bool
        )? = withLock {
            if let expectedGeneration, activeGeneration != expectedGeneration {
                return nil
            }
            activeGeneration &+= 1
            let result = (
                engine: audioEngine,
                request: recognitionRequest,
                task: recognitionTask,
                hadTap: hasInstalledTap,
                shouldDeactivateSession: isAudioSessionActive
            )
            audioEngine = nil
            recognitionRequest = nil
            recognitionTask = nil
            hasInstalledTap = false
            isAudioSessionActive = false
            return result
        }

        guard let captured else { return }

        if let engine = captured.engine {
            if captured.hadTap {
                engine.inputNode.removeTap(onBus: 0)
            }
            if engine.isRunning {
                engine.stop()
            }
        }

        captured.request?.endAudio()

        if cancelTask {
            captured.task?.cancel()
        } else {
            captured.task?.finish()
        }

        if captured.shouldDeactivateSession {
            try? AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
