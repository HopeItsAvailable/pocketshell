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
    public var isTranscriptExpanded: Bool = false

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
    private let pauseResetThresholdSeconds: TimeInterval
    private let now: @Sendable () -> Date
    private var sessionGeneration: UInt64 = 0
    private var backendTask: Task<Void, Never>?
    private var autoSendTask: Task<Void, Never>?

    /// Pause-safe segment buffer: previously completed/reset segments stay preserved across pauses
    /// and resume cycles until explicitly cancelled (`✕`) or committed (`✓` / `↵`).
    private var committedSegments: [String] = []
    private var currentSegment: String = ""
    private var lastTranscriptUpdateTime: Date?
    private var lastRawIncomingText: String?
    private var lastAutoCommittedByEmptyPartial: Bool = false
    private var strippedPrefixAnchorWords: [String] = []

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
        pauseResetThresholdSeconds: TimeInterval = 1.5,
        now: @escaping @Sendable () -> Date = Date.init,
        onCommit: ((VoiceCommitEvent) -> Void)? = nil
    ) {
        let safeCount = max(1, levelHistoryCount)
        self.backend = backend
        self.haptics = haptics
        self.autoEnterEnabled = autoEnterEnabled
        self.autoSendAfterPauseEnabled = autoSendAfterPauseEnabled
        self.autoSendPauseDelaySeconds = Self.clampAutoSendDelay(autoSendPauseDelaySeconds)
        self.levelHistoryCount = safeCount
        self.pauseResetThresholdSeconds = max(0.1, pauseResetThresholdSeconds)
        self.now = now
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
        resetSegmentTrackingState()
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
        resetSegmentTrackingState()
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

    /// Classification of an incoming partial or final transcription update relative to the active
    /// `currentSegment`, ensuring previously dictated words are never overwritten after a pause.
    internal enum SegmentTransition: Equatable, Sendable {
        /// Normal incremental growth or minor live self-correction; safe to replace `currentSegment`.
        case replace
        /// Recognizer reset to a fresh utterance; commit `currentSegment` and start anew with `incoming`.
        case fullReset
        /// Recognizer retained a long leading clause (`sharedWordCount` words) while dropping a large
        /// tail and replacing it with new words; commit `currentSegment` and track only the new suffix.
        case prefixPreservingReset(sharedWordCount: Int)
        /// Transient pure prefix truncation with no new diverging words; keep `currentSegment` intact.
        case ignoreTruncation
    }

    /// Pure heuristic detecting when Apple `SFSpeechRecognizer` reset its hypothesis after a pause
    /// and started emitting a fresh utterance (or wiped a long tail) rather than refining `previous`.
    public nonisolated static func isSegmentReset(previous: String, incoming: String) -> Bool {
        isSegmentReset(previous: previous, incoming: incoming, afterPause: false)
    }

    /// Pause-aware variant of `isSegmentReset(previous:incoming:)`.
    internal nonisolated static func isSegmentReset(
        previous: String,
        incoming: String,
        afterPause: Bool
    ) -> Bool {
        switch classifyTransition(previous: previous, incoming: incoming, afterPause: afterPause) {
        case .fullReset, .prefixPreservingReset:
            return true
        case .replace, .ignoreTruncation:
            return false
        }
    }

    /// Classifies how an incoming transcription hypothesis relates to `previous`, measuring ordered
    /// retention (recall) of `previous` words in `incoming` rather than precision of `incoming` in
    /// `previous`, so short post-pause starts using common words ("And", "We", "The", "So we") never
    /// overwrite multi-line prior speech.
    internal nonisolated static func classifyTransition(
        previous: String,
        incoming: String,
        afterPause: Bool
    ) -> SegmentTransition {
        let prevWords = normalizedWords(in: previous)
        let nextWords = normalizedWords(in: incoming)

        guard !prevWords.isEmpty, !nextWords.isEmpty else {
            return .replace
        }

        let prevCount = prevWords.count
        let nextCount = nextWords.count

        // Compound word merge/split equality ("my sql" <-> "mysql", "her der" <-> "herdr").
        let prevJoined = prevWords.joined()
        let nextJoined = nextWords.joined()
        if prevJoined == nextJoined {
            return .replace
        }
        if !afterPause, prevCount <= 2, nextCount <= 2,
           prevJoined.count >= 4, nextJoined.count >= 4,
           prevJoined.prefix(2) == nextJoined.prefix(2),
           editDistanceAtMost(prevJoined, nextJoined, limit: 2) {
            return .replace
        }

        // Single-word previous: allow live phonetic correction without pause, but preserve after a pause.
        if prevCount == 1 {
            let p0 = prevWords[0]
            let n0 = nextWords[0]
            if p0 == n0 || n0.hasPrefix(p0) || p0.hasPrefix(n0) {
                return .replace
            }
            return afterPause ? .fullReset : .replace
        }

        // Compute leading common prefix (including mid-word growth on the final word of `previous`).
        let minCount = min(prevCount, nextCount)
        var prefixLen = 0
        while prefixLen < minCount, prevWords[prefixLen] == nextWords[prefixLen] {
            prefixLen += 1
        }
        if prefixLen == prevCount - 1, prefixLen < nextCount {
            let lastPrev = prevWords[prefixLen]
            let currNext = nextWords[prefixLen]
            if lastPrev.count >= 2, currNext.hasPrefix(lastPrev) {
                prefixLen += 1
            }
        }
        if prefixLen == prevCount {
            return .replace
        }

        // Compute trailing common suffix outside the matched prefix.
        var prevRemEnd = prevCount
        var nextRemEnd = nextCount
        var suffixLen = 0
        while prevRemEnd > prefixLen, nextRemEnd > prefixLen,
              prevWords[prevRemEnd - 1] == nextWords[nextRemEnd - 1] {
            prevRemEnd -= 1
            nextRemEnd -= 1
            suffixLen += 1
        }

        // Ordered LCS retention of the remaining middle slice.
        let prevMid = Array(prevWords[prefixLen..<prevRemEnd])
        let nextMid = Array(nextWords[prefixLen..<nextRemEnd])
        let midLCS = longestCommonSubsequenceLength(prevMid, nextMid)

        let retainedPrev = prefixLen + suffixLen + midLCS
        let lostPrev = prevCount - retainedPrev
        let retentionRatio = Double(retainedPrev) / Double(prevCount)

        // Allow live numeric/currency/date normalization ("twenty five hundred dollars" -> "$2500",
        // "in two thousand twenty six" -> "in 2026") when not separated by a pause.
        if !afterPause,
           incoming.contains(where: \.isNumber),
           prevCount <= 6,
           lostPrev <= 4,
           prevMid.contains(where: { spokenNumberWords.contains($0) }),
           (prefixLen >= 1 || suffixLen >= 1 || prevCount <= 4) {
            return .replace
        }

        // Prefix-preserving tail wipe or transient pure prefix truncation:
        // recognizer kept >= 4 leading words of `previous`, dropped >= 4 words after them.
        if prefixLen >= 4, lostPrev >= 4 {
            if nextCount > prefixLen {
                return .prefixPreservingReset(sharedWordCount: prefixLen)
            }
            return .ignoreTruncation
        }

        // Zero words of `previous` survived in `incoming`.
        if retainedPrev == 0 {
            return .fullReset
        }

        // Substantial word loss relative to `previous` (catches 1–4 word post-pause resets even when
        // every incoming word happens to be a common word already present in `previous`).
        if lostPrev >= 3, retentionRatio < 0.6 {
            return .fullReset
        }

        // Large absolute drop on a long segment without a matching prefix.
        if lostPrev >= 5, prefixLen < 4, retentionRatio < 0.75 {
            return .fullReset
        }

        // Drastic collapse of a 3-word phrase down to 1 non-numeric word ("Check the logs" -> "Check").
        if prevCount == 3, nextCount == 1, lostPrev >= 2 {
            return .fullReset
        }

        // Post-pause shrinkage or non-prefix divergence on short segments ("Hello world" -> pause -> "Hello").
        if afterPause, nextCount < prevCount, lostPrev >= 1, (prevCount <= 4 || retentionRatio <= 0.6) {
            return .fullReset
        }
        if afterPause, prefixLen == 0, retentionRatio <= 0.5 {
            return .fullReset
        }

        return .replace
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
            resetSegmentTrackingState()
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
                lastAutoCommittedByEmptyPartial = true
                strippedPrefixAnchorWords = []
                lastRawIncomingText = nil
                rebuildTranscript()
                return
            }
            if committedSegments.isEmpty {
                currentSegment = text
                rebuildTranscript()
            }
            return
        }

        let currentTime = now()
        let isDuplicateCallback = (lastRawIncomingText == newTrimmed)
        let afterPause: Bool
        if let lastTime = lastTranscriptUpdateTime,
           currentTime.timeIntervalSince(lastTime) >= pauseResetThresholdSeconds {
            afterPause = true
        } else {
            afterPause = false
        }
        if !isDuplicateCallback {
            lastRawIncomingText = newTrimmed
            lastTranscriptUpdateTime = currentTime
        }

        // If a transient empty partial just auto-committed `committedSegments.last` and the recognizer
        // actually continued the exact same hypothesis, reclaim that segment instead of duplicating it.
        if currentSegment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           lastAutoCommittedByEmptyPartial,
           let lastCommitted = committedSegments.last {
            lastAutoCommittedByEmptyPartial = false
            let lastWords = Self.normalizedWords(in: lastCommitted)
            let nextWords = Self.normalizedWords(in: newTrimmed)
            if lastWords.count >= 2,
               nextWords.count >= lastWords.count,
               Array(nextWords.prefix(lastWords.count)) == lastWords {
                committedSegments.removeLast()
                currentSegment = committedSegments.isEmpty ? text : newTrimmed
                rebuildTranscript()
                rescheduleAutoSendTimerIfNeeded()
                return
            }
        } else {
            lastAutoCommittedByEmptyPartial = false
        }

        // If a prior prefix-preserving tail wipe anchored a shared prefix, strip it while the
        // recognizer continues emitting partials that carry that same leading prefix.
        var effectiveIncoming = newTrimmed
        var preserveRawFormatting = committedSegments.isEmpty
        if !strippedPrefixAnchorWords.isEmpty {
            let incomingWords = Self.normalizedWords(in: newTrimmed)
            if incomingWords.count >= strippedPrefixAnchorWords.count,
               Array(incomingWords.prefix(strippedPrefixAnchorWords.count)) == strippedPrefixAnchorWords {
                let stripped = Self.droppingLeadingNormalizedWords(
                    strippedPrefixAnchorWords.count,
                    from: newTrimmed
                )
                if stripped.isEmpty {
                    // Pure anchor prefix with no new tail yet; keep currentSegment intact.
                    return
                }
                effectiveIncoming = stripped
                preserveRawFormatting = false
            } else {
                strippedPrefixAnchorWords = []
            }
        }

        let oldTrimmed = currentSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !oldTrimmed.isEmpty {
            let transition = Self.classifyTransition(
                previous: oldTrimmed,
                incoming: effectiveIncoming,
                afterPause: afterPause
            )
            switch transition {
            case .fullReset:
                committedSegments.append(oldTrimmed)
                strippedPrefixAnchorWords = []
                currentSegment = effectiveIncoming
            case let .prefixPreservingReset(sharedWordCount):
                committedSegments.append(oldTrimmed)
                let oldWords = Self.normalizedWords(in: oldTrimmed)
                strippedPrefixAnchorWords.append(contentsOf: oldWords.prefix(sharedWordCount))
                let divergingSuffix = Self.droppingLeadingNormalizedWords(
                    sharedWordCount,
                    from: effectiveIncoming
                )
                currentSegment = divergingSuffix.isEmpty ? effectiveIncoming : divergingSuffix
            case .ignoreTruncation:
                return
            case .replace:
                currentSegment = preserveRawFormatting ? text : effectiveIncoming
            }
        } else {
            currentSegment = preserveRawFormatting ? text : effectiveIncoming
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
            resetSegmentTrackingState()
            return
        }

        let currentTime = now()
        let afterPause: Bool
        if let lastTime = lastTranscriptUpdateTime,
           currentTime.timeIntervalSince(lastTime) >= pauseResetThresholdSeconds {
            afterPause = true
        } else {
            afterPause = false
        }
        lastRawIncomingText = newTrimmed
        lastTranscriptUpdateTime = currentTime

        // Deduplicate if a transient empty partial already committed the exact prefix right before final.
        if currentSegment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           lastAutoCommittedByEmptyPartial,
           let lastCommitted = committedSegments.last {
            lastAutoCommittedByEmptyPartial = false
            let lastWords = Self.normalizedWords(in: lastCommitted)
            let nextWords = Self.normalizedWords(in: newTrimmed)
            if lastWords.count >= 2,
               nextWords.count >= lastWords.count,
               Array(nextWords.prefix(lastWords.count)) == lastWords {
                committedSegments[committedSegments.count - 1] = newTrimmed
                strippedPrefixAnchorWords = []
                rebuildTranscript()
                rescheduleAutoSendTimerIfNeeded()
                return
            }
        } else {
            lastAutoCommittedByEmptyPartial = false
        }

        var effectiveFinal = newTrimmed
        if !strippedPrefixAnchorWords.isEmpty {
            let finalWords = Self.normalizedWords(in: newTrimmed)
            if finalWords.count >= strippedPrefixAnchorWords.count,
               Array(finalWords.prefix(strippedPrefixAnchorWords.count)) == strippedPrefixAnchorWords {
                let stripped = Self.droppingLeadingNormalizedWords(
                    strippedPrefixAnchorWords.count,
                    from: newTrimmed
                )
                if stripped.isEmpty {
                    strippedPrefixAnchorWords = []
                    commitCurrentSegmentIfNonEmpty()
                    rebuildTranscript()
                    rescheduleAutoSendTimerIfNeeded()
                    return
                }
                effectiveFinal = stripped
            }
            strippedPrefixAnchorWords = []
        }

        let oldTrimmed = currentSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !oldTrimmed.isEmpty {
            let oldWords = Self.normalizedWords(in: oldTrimmed)
            let finalWords = Self.normalizedWords(in: effectiveFinal)

            // If `isFinal` finalizes a leading prefix of `currentSegment` (e.g. SpeechTranscriber
            // finalizing sentence 1 while sentence 2 is already volatile, or a truncated final),
            // commit the finalized prefix and retain the remaining suffix in `currentSegment`.
            if !finalWords.isEmpty,
               oldWords.count - finalWords.count >= 2,
               Array(oldWords.prefix(finalWords.count)) == finalWords {
                committedSegments.append(effectiveFinal)
                currentSegment = Self.droppingLeadingNormalizedWords(finalWords.count, from: oldTrimmed)
                rebuildTranscript()
                rescheduleAutoSendTimerIfNeeded()
                return
            }

            let transition = Self.classifyTransition(
                previous: oldTrimmed,
                incoming: effectiveFinal,
                afterPause: afterPause
            )
            switch transition {
            case .fullReset:
                committedSegments.append(oldTrimmed)
                committedSegments.append(effectiveFinal)
                currentSegment = ""
            case let .prefixPreservingReset(sharedWordCount):
                committedSegments.append(oldTrimmed)
                let divergingSuffix = Self.droppingLeadingNormalizedWords(
                    sharedWordCount,
                    from: effectiveFinal
                )
                if !divergingSuffix.isEmpty {
                    committedSegments.append(divergingSuffix)
                }
                currentSegment = ""
            case .ignoreTruncation:
                committedSegments.append(oldTrimmed)
                currentSegment = ""
            case .replace:
                committedSegments.append(effectiveFinal)
                currentSegment = ""
            }
        } else {
            committedSegments.append(effectiveFinal)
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

    private func resetSegmentTrackingState() {
        lastTranscriptUpdateTime = nil
        lastRawIncomingText = nil
        lastAutoCommittedByEmptyPartial = false
        strippedPrefixAnchorWords = []
    }

    private func clearAccumulatedTranscript() {
        committedSegments.removeAll()
        currentSegment = ""
        transcript = ""
        isTranscriptExpanded = false
        resetSegmentTrackingState()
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
            pendingCommitAfterTranscription = nil
            pauseAfterTranscription = false
            isPushToTalkActive = false
            resetAudioLevels()

            // If a live streaming recognizer (Apple Speech) encounters a mid-session silence timeout
            // or interruption AFTER the user has already dictated text, preserve all accumulated words
            // in `.paused` so the user can send or resume instead of losing their dictation.
            if supportsLivePartialTranscripts && hasCommittableTranscript {
                commitCurrentSegmentIfNonEmpty()
                resetSegmentTrackingState()
                rebuildTranscript()
                state = .paused
                haptics.playStop()
                return
            }

            clearAccumulatedTranscript()
            state = .error(voiceError)
            haptics.playError()
        case .ended:
            cancelAutoSendTimer()
            sessionGeneration &+= 1
            commitCurrentSegmentIfNonEmpty()
            resetSegmentTrackingState()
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

    private nonisolated static let spokenNumberWords: Set<String> = [
        "zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
        "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy",
        "eighty", "ninety", "hundred", "thousand", "million", "billion", "first", "second",
        "third", "fourth", "fifth", "point", "dot", "percent", "dollar", "dollars", "cent",
        "cents", "am", "pm", "clock", "a", "an", "and"
    ]

    private nonisolated static func normalizedWords(in text: String) -> [String] {
        text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private nonisolated static func longestCommonSubsequenceLength(
        _ lhs: [String],
        _ rhs: [String]
    ) -> Int {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }

        // Guard against pathological O(N*M) inputs while preserving an upper bound on retention.
        if lhs.count * rhs.count > 25_000 {
            var counts: [String: Int] = [:]
            counts.reserveCapacity(lhs.count)
            for word in lhs {
                counts[word, default: 0] += 1
            }
            var matched = 0
            for word in rhs {
                if let remaining = counts[word], remaining > 0 {
                    counts[word] = remaining - 1
                    matched += 1
                }
            }
            return matched
        }

        var previousRow = Array(repeating: 0, count: rhs.count + 1)
        var currentRow = Array(repeating: 0, count: rhs.count + 1)
        for lhsWord in lhs {
            currentRow[0] = 0
            for j in 0..<rhs.count {
                if lhsWord == rhs[j] {
                    currentRow[j + 1] = previousRow[j] + 1
                } else {
                    currentRow[j + 1] = max(previousRow[j + 1], currentRow[j])
                }
            }
            swap(&previousRow, &currentRow)
        }
        return previousRow[rhs.count]
    }

    private nonisolated static func editDistanceAtMost(
        _ lhs: String,
        _ rhs: String,
        limit: Int
    ) -> Bool {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count <= limit }
        if b.isEmpty { return a.count <= limit }
        if abs(a.count - b.count) > limit {
            return false
        }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var rowMin = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                let value = min(
                    previous[j] + 1,
                    min(current[j - 1] + 1, previous[j - 1] + cost)
                )
                current[j] = value
                if value < rowMin {
                    rowMin = value
                }
            }
            if rowMin > limit {
                return false
            }
            swap(&previous, &current)
        }
        return previous[b.count] <= limit
    }

    private nonisolated static func droppingLeadingNormalizedWords(
        _ wordCount: Int,
        from text: String
    ) -> String {
        guard wordCount > 0 else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let scalars = text.unicodeScalars
        let alphanumerics = CharacterSet.alphanumerics
        var index = scalars.startIndex
        var wordsSeen = 0
        var inWord = false

        while index < scalars.endIndex {
            let isAlphaNum = alphanumerics.contains(scalars[index])
            if isAlphaNum {
                if !inWord {
                    inWord = true
                    wordsSeen += 1
                }
            } else if inWord {
                inWord = false
                if wordsSeen == wordCount {
                    break
                }
            }
            index = scalars.index(after: index)
        }

        if wordsSeen < wordCount || (inWord && wordsSeen == wordCount) {
            return ""
        }

        let anchorTrailingPunctuation = CharacterSet(charactersIn: ".,;:!?")
        while index < scalars.endIndex, anchorTrailingPunctuation.contains(scalars[index]) {
            index = scalars.index(after: index)
        }
        while index < scalars.endIndex, CharacterSet.whitespacesAndNewlines.contains(scalars[index]) {
            index = scalars.index(after: index)
        }

        return String(scalars[index...]).trimmingCharacters(in: .whitespacesAndNewlines)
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
