import Foundation

/// Lifecycle state for an SSH terminal session.
public enum SessionState: Equatable, Hashable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting
    case failed(String)

    public var isConnected: Bool {
        if case .connected = self {
            return true
        }
        return false
    }

    public var isActiveOrTransitioning: Bool {
        switch self {
        case .connecting, .connected, .reconnecting:
            return true
        case .disconnected, .failed:
            return false
        }
    }

    public var statusDescription: String {
        switch self {
        case .disconnected:
            return "Disconnected"
        case .connecting:
            return "Connecting…"
        case .connected:
            return "Connected"
        case .reconnecting:
            return "Reconnecting…"
        case .failed(let reason):
            return "Failed: \(reason)"
        }
    }
}
