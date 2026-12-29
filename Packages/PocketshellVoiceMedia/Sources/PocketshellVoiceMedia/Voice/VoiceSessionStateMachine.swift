import CoreGraphics
import Foundation
import Observation

/// Coordinates voice dictation lifecycle, permissions, pause-safe multi-segment transcript
/// accumulation, optional auto-send after pause delay, waveform audio-level history, and
/// terminal commit semantics (`✓` insert vs `↵` insert+Enter).
@MainActor
@Observable
public final class VoiceSessionStateMachine {
    public private(set) var state: VoiceState = .idle
    public private(set) var transcript: String = ""
    public private(set) var audioLevels: [CGFloat]
    public var autoEnterEnabled: Bool
    public var autoSendAfterPauseEnabled: Bool {
        didSet {
            if !autoSendAfterPauseEnabled {
                cancelAutoSendTimer()
            } else {
                rescheduleAutoSendTimerIfNeeded()
            }
        }
    }
    public var autoSendPauseDelaySeconds: Double {
        didSet {
            let clamped = Self.clampAutoSendDelay(autoSendPauseDelaySeconds)
            if clamped != autoSendPauseDelaySeconds {
                autoSendPauseDelaySeconds = clamped
            }
        }
    }
    public private(set) var isPushToTalkActive: Bool = false
    public private(set) var lastCommittedEvent: VoiceCommitEvent?

    /// Invoked whenever a non-empty transcript is committed via `✓`, `↵`, Auto-Enter push-to-talk,
    /// or Auto-Send after pause delay.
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
    private var autoSendTask: Task<Void, Never>?

    /// Pause-safe segment buffer: previously completed/reset segments stay preserved across pauses
    /// and resume cycles until explicitly cancelled (`✕`) or committed (`✓` / `↵`).
    private var committedSegments: [String] = []
    private var currentSegment: String = ""

    /// Deferred commit intent used by batch backends (e.g. Whisper API) when the user taps `✓` or `↵`
    /// while audio capture is still active.
    private var pendingCommitAfterTranscription: Bool?
    private var pauseAfterTranscription: Bool = false

    /// Trimmed transcript ready for terminal injection.
    public var trimmedTranscript: String {
        transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when the current transcript contains non-whitespace characters that can be committed.
    public var hasCommittableTranscript: Bool {
        !trimmedTranscript.isEmpty
    }

    /// True when the active backend streams live partial transcripts (Apple Speech) vs batch upload (Whisper).
    public var supportsLivePartialTranscripts: Bool {
        backend?.supportsLivePartialTranscripts ?? true
    }

    /// True when `✓` and `↵` controls should be enabled (either we already have text, or a batch
    /// recording backend like Whisper is actively capturing audio ready to transcribe & commit).
    public var canCommitNow: Bool {
        if hasCommittableTranscript {
            return state == .listening || state == .paused || state == .finalizing
        }
        return state == .listening && !supportsLivePartialTranscripts
    }

    public init(
        backend: (any SpeechRecognitionBackendProtocol)? = nil,
        haptics: any VoiceHapticsProtocol = SystemVoiceHaptics(),
        autoEnterEnabled: Bool = false,
        autoSendAfterPauseEnabled: Bool = false,
        autoSendPauseDelaySeconds: Double = 2.5,
        levelHistoryCount: Int = 9,
        onCommit: ((VoiceCommitEvent) -> Void)? = nil
    ) {
        let safeCount = max(1, levelHistoryCount)
        self.backend = backend
        self.haptics = haptics
        self.autoEnterEnabled = autoEnterEnabled
        self.autoSendAfterPauseEnabled = autoSendAfterPauseEnabled
        self.autoSendPauseDelaySeconds = Self.clampAutoSendDelay(autoSendPauseDelaySeconds)
        self.levelHistoryCount = safeCount
        self.audioLevels = Array(repeating: 0, count: safeCount)
        self.onCommit = onCommit
    }

    /// Starts a fresh voice dictation session, requesting permissions and starting capture if a backend is configured.
    public func startListening(pushToTalk: Bool = false) async {
        await startRecognitionSession(pushToTalk: pushToTalk, preserveTranscript: false)
    }

    /// Pauses active listening without clearing accumulated text, releasing the microphone so the
    /// user can scroll, review, or resume dictating into the same prompt later.
    public func pauseListening() {
        guard state == .listening else { return }

        cancelAutoSendTimer()
        commitCurrentSegmentIfNonEmpty()
        resetAudioLevels()
        isPushToTalkActive = false
        haptics.playStop()

        if let backend {
            if !backend.supportsLivePartialTranscripts {
                // Batch backend (e.g. Whisper API): stop capture and transcribe what was recorded so far,
                // then settle into `.paused` so the user can review or resume speaking.
                pauseAfterTranscription = true
                state = .transcribing
                enqueueBackendOperation {
                    await backend.stopRecognition()
                }
            } else {
                // Keep generation active briefly only if finalizing? No: we already preserved currentSegment
                // into committedSegments, so advance generation to ignore any empty reset callbacks on stop.
                sessionGeneration &+= 1
                state = .paused
                enqueueBackendOperation {
                    await backend.stopRecognition()
                }
            }
        } else {
            state = .paused
        }
    }

    /// Resumes listening from `.paused` or `.finalizing`, preserving all previously dictated segments
    /// and appending newly recognized speech seamlessly.
    public func resumeListening() async {
        guard state == .paused || state == .finalizing else { return }
        commitCurrentSegmentIfNonEmpty()
        await startRecognitionSession(pushToTalk: false, preserveTranscript: true)
    }

    /// Updates the live partial transcript while listening or finalizing without wiping prior segments.
    /// Detects post-pause recognizer resets and promotes the prior utterance into `committedSegments`.
    public func updatePartial(_ text: String) {
        guard state == .listening || state == .finalizing else {
            return
        }
        applyIncomingPartial(text)
    }

    /// Updates the finalized transcript while listening, transcribing, or finalizing without wiping prior segments.
    public func updateFinal(_ text: String) {
        guard state == .listening || state == .transcribing || state == .finalizing else {
            return
        }
        applyIncomingFinal(text)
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
        cancelAutoSendTimer()
        sessionGeneration &+= 1
        clearAccumulatedTranscript()
        pendingCommitAfterTranscription = nil
        pauseAfterTranscription = false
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
        cancelAutoSendTimer()
        sessionGeneration &+= 1
        clearAccumulatedTranscript()
        pendingCommitAfterTranscription = nil
        pauseAfterTranscription = false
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
    /// For batch backends (Whisper API) currently listening, triggers transcription and auto-commits upon completion.
    @discardableResult
    public func commitInsertOnly() -> VoiceCommitEvent? {
        commit(sendEnter: false)
    }

    /// Commits the current transcript to the terminal AND sends Enter (`\r`, `sendEnter == true`).
    /// For batch backends (Whisper API) currently listening, triggers transcription and auto-commits upon completion.
    @discardableResult
    public func commitInsertAndEnter() -> VoiceCommitEvent? {
        commit(sendEnter: true)
    }

    /// Handles release of a push-to-talk gesture.
    /// - When `autoEnterEnabled` is true and the transcript is non-empty (or batch backend is recording), commits with `sendEnter: true`.
    /// - When `autoEnterEnabled` is false and the transcript is non-empty (or batch backend is recording), releases the microphone and transitions to `.finalizing` / `.transcribing` for review.
    /// - When released during permission/start setup or when a live backend has an empty transcript, cancels recognition and returns cleanly to `.idle`.
    @discardableResult
    public func endPushToTalk() -> VoiceCommitEvent? {
        cancelAutoSendTimer()
        if state == .requestingPermission {
            cancel()
            return nil
        }

        guard state == .listening || state == .finalizing || state == .paused else {
            isPushToTalkActive = false
            return nil
        }

        isPushToTalkActive = false

        if !supportsLivePartialTranscripts && state == .listening {
            if autoEnterEnabled {
                return commit(sendEnter: true)
            }
            state = .transcribing
            resetAudioLevels()
            haptics.playStop()
            if let backend {
                enqueueBackendOperation {
                    await backend.stopRecognition()
                }
            }
            return nil
        }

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

    /// Pure heuristic detecting when Apple `SFSpeechRecognizer` reset its hypothesis after a pause
    /// and started emitting a fresh unrelated utterance rather than refining the previous phrase.
    public nonisolated static func isSegmentReset(previous: String, incoming: String) -> Bool {
        let prevWords = normalizedWords(in: previous)
        let nextWords = normalizedWords(in: incoming)

        guard prevWords.count >= 2, !nextWords.isEmpty else {
            return false
        }

        // Direct first-word or leading-prefix continuation is a normal refinement.
        if prevWords[0] == nextWords[0] {
            return false
        }
        let prevFirst = prevWords[0]
        let nextFirst = nextWords[0]
        if prevFirst.count >= 3 && nextFirst.hasPrefix(String(prevFirst.prefix(3))) {
            return false
        }
        if nextFirst.count >= 3 && prevFirst.hasPrefix(String(nextFirst.prefix(3))) {
            return false
        }

        // If any of the first 2 words of `incoming` appear in the first 3 words of `previous`,
        // the recognizer likely revised an early word rather than resetting.
        let prevHead = Set(prevWords.prefix(3))
        if nextWords.prefix(2).contains(where: { prevHead.contains($0) }) {
            return false
        }

        // Significant overall word overlap also indicates revision rather than a brand-new segment.
        let prevSet = Set(prevWords)
        let overlapCount = nextWords.filter { prevSet.contains($0) }.count
        if Double(overlapCount) / Double(nextWords.count) >= 0.4 {
            return false
        }

        return true
    }

    // MARK: - Private

    private func startRecognitionSession(pushToTalk: Bool, preserveTranscript: Bool) async {
        guard !Task.isCancelled else {
            return
        }
        guard state != .requestingPermission && state != .listening && state != .transcribing else {
            return
        }

        cancelAutoSendTimer()
        sessionGeneration &+= 1
        let generation = sessionGeneration
        if !preserveTranscript {
            clearAccumulatedTranscript()
        } else {
            currentSegment = ""
            rebuildTranscript()
        }
        pendingCommitAfterTranscription = nil
        pauseAfterTranscription = false
        resetAudioLevels()
        isPushToTalkActive = pushToTalk

        guard let backend else {
            state = .listening
            haptics.playStart()
            rescheduleAutoSendTimerIfNeeded()
            return
        }

        state = .requestingPermission
        let permission = await backend.requestPermissions()
        guard generation == sessionGeneration else {
            return
        }
        if Task.isCancelled {
            isPushToTalkActive = false
            state = preserveTranscript && hasCommittableTranscript ? .paused : .idle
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
                state = preserveTranscript && hasCommittableTranscript ? .paused : .idle
            }
            return
        }

        switch startOutcome {
        case .skipped:
            if !preserveTranscript {
                clearAccumulatedTranscript()
            }
            resetAudioLevels()
            isPushToTalkActive = false
            state = preserveTranscript && hasCommittableTranscript ? .paused : .idle
        case let .failedVoice(voiceError):
            if !preserveTranscript {
                clearAccumulatedTranscript()
            }
            resetAudioLevels()
            isPushToTalkActive = false
            state = .error(voiceError)
            haptics.playError()
        case let .failedOther(message):
            if !preserveTranscript {
                clearAccumulatedTranscript()
            }
            resetAudioLevels()
            isPushToTalkActive = false
            state = .error(.recognitionFailed(message))
            haptics.playError()
        case .started:
            state = .listening
            haptics.playStart()
            rescheduleAutoSendTimerIfNeeded()
        }
    }

    @discardableResult
    private func commit(sendEnter: Bool) -> VoiceCommitEvent? {
        guard state == .listening || state == .paused || state == .finalizing else {
            return nil
        }

        cancelAutoSendTimer()

        // Batch backend (e.g. Whisper API) actively capturing audio: stop mic, upload WAV,
        // and automatically emit the commit once transcription completes.
        if state == .listening, let backend, !backend.supportsLivePartialTranscripts {
            pendingCommitAfterTranscription = sendEnter
            pauseAfterTranscription = false
            state = .transcribing
            resetAudioLevels()
            isPushToTalkActive = false
            haptics.playStop()
            enqueueBackendOperation {
                await backend.stopRecognition()
            }
            return nil
        }

        let cleanText = trimmedTranscript
        guard !cleanText.isEmpty else {
            if state == .finalizing || state == .paused {
                cancel()
            }
            return nil
        }

        let event = VoiceCommitEvent(text: cleanText, sendEnter: sendEnter)
        sessionGeneration &+= 1
        clearAccumulatedTranscript()
        pendingCommitAfterTranscription = nil
        pauseAfterTranscription = false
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

    private func applyIncomingPartial(_ text: String) {
        let newTrimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if newTrimmed.isEmpty {
            if state == .finalizing && hasCommittableTranscript {
                return
            }
            if Self.isNonEmptyTranscript(currentSegment) {
                // Recognizer emitted an empty reset partial after a pause: preserve prior segment!
                commitCurrentSegmentIfNonEmpty()
                rebuildTranscript()
                return
            }
            if committedSegments.isEmpty {
                currentSegment = text
                rebuildTranscript()
            }
            return
        }

        let oldTrimmed = currentSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !oldTrimmed.isEmpty && Self.isSegmentReset(previous: oldTrimmed, incoming: newTrimmed) {
            committedSegments.append(oldTrimmed)
            currentSegment = newTrimmed
        } else {
            currentSegment = committedSegments.isEmpty ? text : newTrimmed
        }

        rebuildTranscript()
        rescheduleAutoSendTimerIfNeeded()
    }

    private func applyIncomingFinal(_ text: String) {
        let newTrimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if newTrimmed.isEmpty {
            if Self.isNonEmptyTranscript(currentSegment) {
                commitCurrentSegmentIfNonEmpty()
                rebuildTranscript()
            }
            return
        }

        let oldTrimmed = currentSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !oldTrimmed.isEmpty && Self.isSegmentReset(previous: oldTrimmed, incoming: newTrimmed) {
            committedSegments.append(oldTrimmed)
            committedSegments.append(newTrimmed)
            currentSegment = ""
        } else {
            committedSegments.append(newTrimmed)
            currentSegment = ""
        }

        rebuildTranscript()
        rescheduleAutoSendTimerIfNeeded()
    }

    private func commitCurrentSegmentIfNonEmpty() {
        let trimmed = currentSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            committedSegments.append(trimmed)
        }
        currentSegment = ""
    }

    private func clearAccumulatedTranscript() {
        committedSegments.removeAll()
        currentSegment = ""
        transcript = ""
    }

    private func rebuildTranscript() {
        if committedSegments.isEmpty {
            transcript = currentSegment
            return
        }
        let trimmedCurrent = currentSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCurrent.isEmpty {
            transcript = committedSegments.joined(separator: " ")
        } else {
            transcript = (committedSegments + [trimmedCurrent]).joined(separator: " ")
        }
    }

    private func rescheduleAutoSendTimerIfNeeded() {
        cancelAutoSendTimer()
        guard autoSendAfterPauseEnabled,
              state == .listening,
              !isPushToTalkActive,
              supportsLivePartialTranscripts,
              hasCommittableTranscript else {
            return
        }

        let generation = sessionGeneration
        let snapshotTranscript = trimmedTranscript
        let delayNanoseconds = UInt64(Self.clampAutoSendDelay(autoSendPauseDelaySeconds) * 1_000_000_000)

        autoSendTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.sessionGeneration == generation,
                  self.autoSendAfterPauseEnabled,
                  self.state == .listening,
                  !self.isPushToTalkActive,
                  self.trimmedTranscript == snapshotTranscript,
                  self.hasCommittableTranscript else {
                return
            }
            _ = self.commit(sendEnter: self.autoEnterEnabled)
        }
    }

    private func cancelAutoSendTimer() {
        autoSendTask?.cancel()
        autoSendTask = nil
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
                applyIncomingPartial(text)
            }
        case let .finalTranscript(text):
            if state == .requestingPermission || state == .listening || state == .transcribing || state == .finalizing {
                applyIncomingFinal(text)
            }
        case let .audioLevel(level):
            if state == .listening {
                updateAudioLevel(level)
            }
        case let .failed(voiceError):
            cancelAutoSendTimer()
            sessionGeneration &+= 1
            clearAccumulatedTranscript()
            pendingCommitAfterTranscription = nil
            pauseAfterTranscription = false
            isPushToTalkActive = false
            resetAudioLevels()
            state = .error(voiceError)
            haptics.playError()
        case .ended:
            cancelAutoSendTimer()
            sessionGeneration &+= 1
            commitCurrentSegmentIfNonEmpty()
            rebuildTranscript()

            if let pendingSendEnter = pendingCommitAfterTranscription {
                pendingCommitAfterTranscription = nil
                pauseAfterTranscription = false
                resetAudioLevels()
                isPushToTalkActive = false
                let cleanText = trimmedTranscript
                if !cleanText.isEmpty {
                    let commitEvent = VoiceCommitEvent(text: cleanText, sendEnter: pendingSendEnter)
                    clearAccumulatedTranscript()
                    state = .idle
                    lastCommittedEvent = commitEvent
                    haptics.playCommit()
                    onCommit?(commitEvent)
                } else {
                    state = .idle
                }
                return
            }

            let shouldPause = pauseAfterTranscription
            pauseAfterTranscription = false

            if state == .requestingPermission || state == .listening || state == .transcribing {
                resetAudioLevels()
                if hasCommittableTranscript {
                    state = shouldPause ? .paused : .finalizing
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

    private nonisolated static func normalizedWords(in text: String) -> [String] {
        text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private nonisolated static func clampAutoSendDelay(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 2.5 }
        return min(max(seconds, 0.05), 10.0)
    }

    public nonisolated static func clampLevel(_ rawLevel: CGFloat) -> CGFloat {
        guard rawLevel.isFinite else {
            return 0
        }
        return min(max(rawLevel, 0), 1)
    }
}
