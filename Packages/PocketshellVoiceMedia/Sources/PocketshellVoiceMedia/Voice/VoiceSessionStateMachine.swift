import CoreGraphics
import Foundation
import Observation

/// Coordinates voice dictation lifecycle, permissions, live transcript accumulation,
/// waveform audio-level history, and terminal commit semantics (`✓` insert vs `↵` insert+Enter).
@MainActor
@Observable
public final class VoiceSessionStateMachine {
    public private(set) var state: VoiceState = .idle
    public private(set) var transcript: String = ""
    public private(set) var audioLevels: [CGFloat]
    public var autoEnterEnabled: Bool
    public private(set) var isPushToTalkActive: Bool = false
    public private(set) var lastCommittedEvent: VoiceCommitEvent?

    /// Invoked whenever a non-empty transcript is committed via `✓`, `↵`, or Auto-Enter push-to-talk.
    public var onCommit: ((VoiceCommitEvent) -> Void)?

    private enum BackendStartOutcome: Sendable {
        case started
        case skipped
        case failedVoice(VoiceError)
        case failedOther(String)
    }

    private let backend: (any SpeechRecognitionBackendProtocol)?
    private let haptics: any VoiceHapticsProtocol
    private let levelHistoryCount: Int
    private var sessionGeneration: UInt64 = 0
    private var backendTask: Task<Void, Never>?

    /// Trimmed transcript ready for terminal injection.
    public var trimmedTranscript: String {
        transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when the current transcript contains non-whitespace characters that can be committed.
    public var hasCommittableTranscript: Bool {
        !trimmedTranscript.isEmpty
    }

    public init(
        backend: (any SpeechRecognitionBackendProtocol)? = nil,
        haptics: any VoiceHapticsProtocol = SystemVoiceHaptics(),
        autoEnterEnabled: Bool = false,
        levelHistoryCount: Int = 9,
        onCommit: ((VoiceCommitEvent) -> Void)? = nil
    ) {
        let safeCount = max(1, levelHistoryCount)
        self.backend = backend
        self.haptics = haptics
        self.autoEnterEnabled = autoEnterEnabled
        self.levelHistoryCount = safeCount
        self.audioLevels = Array(repeating: 0, count: safeCount)
        self.onCommit = onCommit
    }

    /// Starts a voice dictation session, requesting permissions and starting on-device capture if a backend is configured.
    public func startListening(pushToTalk: Bool = false) async {
        guard !Task.isCancelled else {
            return
        }
        guard state != .requestingPermission && state != .listening else {
            return
        }

        sessionGeneration &+= 1
        let generation = sessionGeneration
        transcript = ""
        resetAudioLevels()
        isPushToTalkActive = pushToTalk

        guard let backend else {
            state = .listening
            haptics.playStart()
            return
        }

        state = .requestingPermission
        let permission = await backend.requestPermissions()
        guard generation == sessionGeneration else {
            return
        }
        if Task.isCancelled {
            isPushToTalkActive = false
            state = .idle
            return
        }

        switch permission {
        case .microphoneDenied:
            isPushToTalkActive = false
            state = .error(.microphonePermissionDenied)
            haptics.playError()
            return
        case .speechDenied:
            isPushToTalkActive = false
            state = .error(.speechPermissionDenied)
            haptics.playError()
            return
        case .authorized:
            break
        }

        let startOutcome = await enqueueBackendStart { [weak self] in
            let shouldStart = await MainActor.run { [weak self] in
                guard let self else { return false }
                return self.sessionGeneration == generation
            }
            guard shouldStart else {
                return .skipped
            }
            do {
                try await backend.startRecognition { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.handleBackendEvent(event, generation: generation)
                    }
                }
                return .started
            } catch let voiceError as VoiceError {
                return .failedVoice(voiceError)
            } catch {
                return .failedOther(error.localizedDescription)
            }
        }

        guard generation == sessionGeneration else {
            return
        }

        if Task.isCancelled {
            if case .started = startOutcome {
                cancel()
            } else {
                isPushToTalkActive = false
                state = .idle
            }
            return
        }

        switch startOutcome {
        case .skipped:
            transcript = ""
            resetAudioLevels()
            isPushToTalkActive = false
            state = .idle
        case let .failedVoice(voiceError):
            transcript = ""
            resetAudioLevels()
            isPushToTalkActive = false
            state = .error(voiceError)
            haptics.playError()
        case let .failedOther(message):
            transcript = ""
            resetAudioLevels()
            isPushToTalkActive = false
            state = .error(.recognitionFailed(message))
            haptics.playError()
        case .started:
            state = .listening
            haptics.playStart()
        }
    }

    /// Toggles hands-free (non-push-to-talk) voice dictation:
    /// - When idle or showing an error, starts listening (`pushToTalk: false`).
    /// - When already active (`.requestingPermission`, `.listening`, `.finalizing`), cancels and dismisses cleanly.
    public func toggleListening() async {
        if state.isActive {
            cancel()
        } else {
            await startListening(pushToTalk: false)
        }
    }

    /// Updates the live partial transcript while listening or finalizing.
    /// Ignores empty or whitespace-only updates while finalizing once a committable transcript exists.
    public func updatePartial(_ text: String) {
        guard state == .listening || state == .finalizing else {
            return
        }
        if state == .finalizing && hasCommittableTranscript && !Self.isNonEmptyTranscript(text) {
            return
        }
        transcript = text
    }

    /// Updates the finalized transcript while listening or finalizing.
    /// Ignores empty or whitespace-only updates once a committable transcript exists.
    public func updateFinal(_ text: String) {
        guard state == .listening || state == .finalizing else {
            return
        }
        if hasCommittableTranscript && !Self.isNonEmptyTranscript(text) {
            return
        }
        transcript = text
    }

    /// Appends a normalized audio meter level clamped strictly to `0...1`.
    public func updateAudioLevel(_ rawLevel: CGFloat) {
        let clamped = Self.clampLevel(rawLevel)
        var next = audioLevels
        if next.count >= levelHistoryCount {
            next.removeFirst(next.count - levelHistoryCount + 1)
        }
        next.append(clamped)
        audioLevels = next
    }

    /// Cancels voice dictation, discards any accumulated transcript, releases the microphone, and returns to `.idle`.
    public func cancel() {
        let wasActive = state.isActive
        sessionGeneration &+= 1
        transcript = ""
        resetAudioLevels()
        isPushToTalkActive = false
        state = .idle

        if wasActive {
            haptics.playStop()
        }

        if let backend {
            enqueueBackendOperation {
                await backend.cancelRecognition()
            }
        }
    }

    /// Async variant of `cancel()` that awaits full backend microphone teardown.
    public func cancelAndWait() async {
        let wasActive = state.isActive
        sessionGeneration &+= 1
        transcript = ""
        resetAudioLevels()
        isPushToTalkActive = false
        state = .idle

        if wasActive {
            haptics.playStop()
        }

        if let backend {
            let task = enqueueBackendOperation {
                await backend.cancelRecognition()
            }
            await task.value
        }
    }

    /// Commits the current transcript to the terminal WITHOUT pressing Enter (`sendEnter == false`).
    /// Returns `nil` and emits nothing if the transcript is empty or whitespace-only.
    @discardableResult
    public func commitInsertOnly() -> VoiceCommitEvent? {
        commit(sendEnter: false)
    }

    /// Commits the current transcript to the terminal AND sends Enter (`\r`, `sendEnter == true`).
    /// Returns `nil` and emits nothing if the transcript is empty or whitespace-only.
    @discardableResult
    public func commitInsertAndEnter() -> VoiceCommitEvent? {
        commit(sendEnter: true)
    }

    /// Handles release of a push-to-talk gesture.
    /// - When `autoEnterEnabled` is true and the transcript is non-empty, commits immediately with `sendEnter: true`.
    /// - When `autoEnterEnabled` is false and the transcript is non-empty, releases the microphone and transitions to `.finalizing` so the user can tap `✓`, `↵`, or `✕`.
    /// - When released during permission/start setup or when the transcript is empty/whitespace-only, cancels recognition, releases the microphone, and returns cleanly to `.idle`.
    @discardableResult
    public func endPushToTalk() -> VoiceCommitEvent? {
        if state == .requestingPermission {
            cancel()
            return nil
        }

        guard state == .listening || state == .finalizing else {
            isPushToTalkActive = false
            return nil
        }

        isPushToTalkActive = false

        if autoEnterEnabled {
            if hasCommittableTranscript {
                return commit(sendEnter: true)
            } else {
                cancel()
                return nil
            }
        }

        if hasCommittableTranscript {
            state = .finalizing
            resetAudioLevels()
            haptics.playStop()
            if let backend {
                enqueueBackendOperation {
                    await backend.stopRecognition()
                }
            }
            return nil
        } else {
            cancel()
            return nil
        }
    }

    /// Clears a surfaced error banner and returns to `.idle`.
    public func dismissError() {
        if case .error = state {
            state = .idle
        }
    }

    // MARK: - Private

    @discardableResult
    private func commit(sendEnter: Bool) -> VoiceCommitEvent? {
        guard state == .listening || state == .finalizing else {
            return nil
        }

        let cleanText = trimmedTranscript
        guard !cleanText.isEmpty else {
            if state == .finalizing {
                cancel()
            }
            return nil
        }

        let event = VoiceCommitEvent(text: cleanText, sendEnter: sendEnter)
        sessionGeneration &+= 1
        transcript = ""
        resetAudioLevels()
        isPushToTalkActive = false
        state = .idle
        lastCommittedEvent = event
        haptics.playCommit()

        if let backend {
            enqueueBackendOperation {
                await backend.stopRecognition()
            }
        }

        onCommit?(event)
        return event
    }

    @discardableResult
    private func enqueueBackendOperation(
        _ operation: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never> {
        let previous = backendTask
        let next = Task.detached(priority: .userInitiated) {
            await previous?.value
            await operation()
        }
        backendTask = next
        return next
    }

    private func enqueueBackendStart(
        _ operation: @escaping @Sendable () async -> BackendStartOutcome
    ) async -> BackendStartOutcome {
        let previous = backendTask
        let startTask = Task.detached(priority: .userInitiated) {
            await previous?.value
            return await operation()
        }
        backendTask = Task.detached(priority: .userInitiated) {
            _ = await startTask.value
        }
        return await startTask.value
    }

    private func handleBackendEvent(_ event: SpeechBackendEvent, generation: UInt64) {
        guard generation == sessionGeneration else {
            return
        }

        switch event {
        case let .partialTranscript(text):
            if state == .requestingPermission || state == .listening || state == .finalizing {
                if state == .finalizing && hasCommittableTranscript && !Self.isNonEmptyTranscript(text) {
                    return
                }
                transcript = text
            }
        case let .finalTranscript(text):
            if state == .requestingPermission || state == .listening || state == .finalizing {
                if hasCommittableTranscript && !Self.isNonEmptyTranscript(text) {
                    return
                }
                transcript = text
            }
        case let .audioLevel(level):
            if state == .listening {
                updateAudioLevel(level)
            }
        case let .failed(voiceError):
            sessionGeneration &+= 1
            transcript = ""
            isPushToTalkActive = false
            resetAudioLevels()
            state = .error(voiceError)
            haptics.playError()
        case .ended:
            sessionGeneration &+= 1
            if state == .requestingPermission || state == .listening {
                resetAudioLevels()
                if hasCommittableTranscript {
                    state = .finalizing
                } else {
                    isPushToTalkActive = false
                    state = .idle
                }
            }
        }
    }

    private func resetAudioLevels() {
        audioLevels = Array(repeating: 0, count: levelHistoryCount)
    }

    private static func isNonEmptyTranscript(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public nonisolated static func clampLevel(_ rawLevel: CGFloat) -> CGFloat {
        guard rawLevel.isFinite else {
            return 0
        }
        return min(max(rawLevel, 0), 1)
    }
}
