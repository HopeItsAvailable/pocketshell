import CoreGraphics
import Foundation
import UIKit

/// User-facing errors produced by the on-device Voice Control subsystem.
public enum VoiceError: Error, Equatable, Sendable, LocalizedError {
    case microphonePermissionDenied
    case speechPermissionDenied
    case onDeviceRecognitionUnavailable(localeIdentifier: String)
    case recognizerUnavailable(localeIdentifier: String)
    case audioSessionFailed(String)
    case audioEngineFailed(String)
    case recognitionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Microphone access is denied. Enable Microphone in iOS Settings to use Voice Control."
        case .speechPermissionDenied:
            return "Speech Recognition access is denied. Enable Speech Recognition in iOS Settings to use Voice Control."
        case let .onDeviceRecognitionUnavailable(localeIdentifier):
            return "On-device speech recognition is unavailable for \(localeIdentifier). Download offline dictation in iOS Settings."
        case let .recognizerUnavailable(localeIdentifier):
            return "Speech recognizer is currently unavailable for \(localeIdentifier)."
        case let .audioSessionFailed(reason):
            return "Could not configure audio session: \(reason)"
        case let .audioEngineFailed(reason):
            return "Could not start microphone capture: \(reason)"
        case let .recognitionFailed(reason):
            return "Voice recognition failed: \(reason)"
        }
    }
}

/// Lifecycle state of a voice dictation session.
public enum VoiceState: Equatable, Sendable {
    case idle
    case requestingPermission
    case listening
    case finalizing
    case error(VoiceError)

    /// True while a voice session is in-flight (permission request, recording, or awaiting review).
    public var isActive: Bool {
        switch self {
        case .requestingPermission, .listening, .finalizing:
            return true
        case .idle, .error:
            return false
        }
    }

    public var isListening: Bool {
        self == .listening
    }

    public var error: VoiceError? {
        if case let .error(voiceError) = self {
            return voiceError
        }
        return nil
    }
}

/// Event emitted when the user commits transcribed speech to the terminal PTY.
public struct VoiceCommitEvent: Equatable, Sendable {
    public let text: String
    public let sendEnter: Bool

    public init(text: String, sendEnter: Bool) {
        self.text = text
        self.sendEnter = sendEnter
    }

    /// Exact byte string to inject into the terminal PTY (`\r` appended when `sendEnter` is true).
    public var terminalPayload: String {
        sendEnter ? text + "\r" : text
    }
}

/// Result of requesting both microphone and speech recognition permissions.
public enum VoicePermissionStatus: Equatable, Sendable {
    case authorized
    case microphoneDenied
    case speechDenied
}

/// Asynchronous events emitted by a speech recognition backend during an active session.
public enum SpeechBackendEvent: Equatable, Sendable {
    case partialTranscript(String)
    case finalTranscript(String)
    case audioLevel(CGFloat)
    case failed(VoiceError)
    case ended
}

/// Injectable speech recognition engine abstraction enabling deterministic tests without live audio hardware.
public protocol SpeechRecognitionBackendProtocol: Sendable {
    func requestPermissions() async -> VoicePermissionStatus
    func startRecognition(onEvent: @escaping @Sendable (SpeechBackendEvent) -> Void) async throws
    func stopRecognition() async
    func cancelRecognition() async
}

/// Haptic feedback interface for voice start, stop, commit, and error transitions.
public protocol VoiceHapticsProtocol: Sendable {
    @MainActor func playStart()
    @MainActor func playStop()
    @MainActor func playCommit()
    @MainActor func playError()
}

/// Default UIKit haptic feedback provider for voice control actions.
public struct SystemVoiceHaptics: VoiceHapticsProtocol {
    public init() {}

    @MainActor
    public func playStart() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred()
    }

    @MainActor
    public func playStop() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
    }

    @MainActor
    public func playCommit() {
        let generator = UIImpactFeedbackGenerator(style: .rigid)
        generator.prepare()
        generator.impactOccurred()
    }

    @MainActor
    public func playError() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.error)
    }
}

/// Silent haptic provider suitable for unit tests and previews.
public struct NoOpVoiceHaptics: VoiceHapticsProtocol {
    public init() {}

    @MainActor public func playStart() {}
    @MainActor public func playStop() {}
    @MainActor public func playCommit() {}
    @MainActor public func playError() {}
}
