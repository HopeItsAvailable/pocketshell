import Foundation
import PocketshellCore
import PocketshellUI

/// Maps `PocketshellCore.SessionState` into `PocketshellUI.SessionConnectionStatus`.
enum SessionStatusAdapter {
    static func toConnectionStatus(
        _ state: SessionState,
        fallbackError: String? = nil
    ) -> SessionConnectionStatus {
        switch state {
        case .connecting:
            return .connecting
        case .connected:
            return .connected
        case .reconnecting:
            return .reconnecting
        case .disconnected:
            return .disconnected(reason: fallbackError)
        case .failed(let reason):
            return .disconnected(reason: reason)
        }
    }
}

/// Maps `PocketshellCore.DetectedURLMatch` into `PocketshellUI.URLConfirmationPayload`
/// for explicit confirmation in `URLConfirmationSheet` (never auto-opening Safari).
enum URLConfirmationAdapter {
    static func makePayload(from match: DetectedURLMatch) -> URLConfirmationPayload? {
        guard URLConfirmationPayload.isBrowserOpenable(match.url) else {
            return nil
        }
        return URLConfirmationPayload(
            url: match.url,
            rawText: match.displayString,
            isWrappedAcrossLines: match.source == .wrappedText
        )
    }
}
