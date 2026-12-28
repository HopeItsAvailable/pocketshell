import Foundation
import Observation
import PocketshellCore

/// Coordinates interactive Trust-On-First-Use (TOFU) host-key verification and mismatch alerts
/// across multiple concurrent SSH session tabs using a cancellation-safe FIFO queue.
@MainActor
@Observable
final class HostKeyPromptCoordinator {
    private struct PendingEntry {
        let sessionID: UUID
        let challenge: HostKeyChallenge
        let continuation: CheckedContinuation<HostKeyTrustDecision, Never>
    }

    private(set) var pendingChallenge: HostKeyChallenge?
    private var queue: [PendingEntry] = []
    @ObservationIgnored
    private var promotionTask: Task<Void, Never>?
    @ObservationIgnored
    private let promotionDelay: Duration

    init(promotionDelay: Duration = .milliseconds(350)) {
        self.promotionDelay = promotionDelay
    }

    func prompt(
        for challenge: HostKeyChallenge,
        sessionID: UUID
    ) async -> HostKeyTrustDecision {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .reject)
                    return
                }
                queue.append(
                    PendingEntry(
                        sessionID: sessionID,
                        challenge: challenge,
                        continuation: continuation
                    )
                )
                if pendingChallenge == nil && promotionTask == nil {
                    pendingChallenge = queue.first?.challenge
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolve(.reject, for: challenge.id)
            }
        }
    }

    func resolve(_ decision: HostKeyTrustDecision, for challengeID: UUID) {
        guard let index = queue.firstIndex(where: { $0.challenge.id == challengeID }) else {
            return
        }
        let entry = queue.remove(at: index)
        if pendingChallenge?.id == challengeID {
            pendingChallenge = nil
            scheduleNextPromotion()
        }
        entry.continuation.resume(returning: decision)
    }

    func cancelChallenges(for sessionID: UUID) {
        var cancelled: [PendingEntry] = []
        let activeID = pendingChallenge?.id
        var cancelledActive = false
        queue.removeAll { entry in
            if entry.sessionID == sessionID {
                if entry.challenge.id == activeID {
                    cancelledActive = true
                }
                cancelled.append(entry)
                return true
            }
            return false
        }
        if cancelledActive {
            pendingChallenge = nil
            scheduleNextPromotion()
        } else if pendingChallenge == nil && promotionTask == nil {
            pendingChallenge = queue.first?.challenge
        }
        for entry in cancelled {
            entry.continuation.resume(returning: .reject)
        }
    }

    private func scheduleNextPromotion() {
        promotionTask?.cancel()
        let delay = promotionDelay
        promotionTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            } else {
                await Task.yield()
            }
            guard let self, !Task.isCancelled else { return }
            self.promotionTask = nil
            if self.pendingChallenge == nil {
                self.pendingChallenge = self.queue.first?.challenge
            }
        }
    }

    static func challengeMessage(for challenge: HostKeyChallenge) -> String {
        switch challenge.kind {
        case .unknownHost:
            return """
            First connection to \(challenge.hostname):\(challenge.port).
            Key type: \(challenge.algorithm)
            SHA-256: \(challenge.fingerprintSHA256)

            Trust this host key and save it to Keychain?
            """
        case .hostKeyMismatch(let previousFingerprint, let previousAlgorithm):
            return """
            WARNING: The host key for \(challenge.hostname):\(challenge.port) has changed. Someone could be intercepting this connection.

            Saved (\(previousAlgorithm)):
            \(previousFingerprint)

            Presented (\(challenge.algorithm)):
            \(challenge.fingerprintSHA256)
            """
        }
    }
}
