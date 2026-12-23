import Foundation
import SwiftUI

/// Connection lifecycle state displayed in session tabs and reconnect banners.
public enum SessionConnectionStatus: Equatable, Hashable, Sendable, Codable {
    case connecting
    case connected
    case reconnecting
    case disconnected(reason: String?)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var needsReconnectBanner: Bool {
        switch self {
        case .reconnecting, .disconnected:
            return true
        case .connecting, .connected:
            return false
        }
    }

    public var statusLabel: String {
        switch self {
        case .connecting:
            return "Connecting…"
        case .connected:
            return "Connected"
        case .reconnecting:
            return "Reconnecting…"
        case .disconnected(let reason):
            if let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Disconnected · \(reason)"
            }
            return "Connection lost"
        }
    }

    public var indicatorColor: Color {
        switch self {
        case .connected:
            return ObsidianTheme.mintAccent
        case .connecting, .reconnecting:
            return ObsidianTheme.amberAccent
        case .disconnected:
            return ObsidianTheme.coralAccent
        }
    }
}

/// Active SSH session pill shown in `SessionTabStripView`.
public struct SessionTabModel: Identifiable, Equatable, Hashable, Sendable, Codable {
    public let id: UUID
    public let hostID: UUID
    public var title: String
    public var subtitle: String?
    public var status: SessionConnectionStatus
    public var hasUnreadOutput: Bool

    public init(
        id: UUID = UUID(),
        hostID: UUID,
        title: String,
        subtitle: String? = nil,
        status: SessionConnectionStatus = .connected,
        hasUnreadOutput: Bool = false
    ) {
        self.id = id
        self.hostID = hostID
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.hasUnreadOutput = hasUnreadOutput
    }

    public var displayTitle: String {
        guard let subtitle, !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return title
        }
        return "\(title) · \(subtitle)"
    }
}

/// Reusable saved shell command shown in the `{}` Snippets drawer.
public struct QuickSnippetModel: Identifiable, Equatable, Hashable, Sendable, Codable {
    public let id: UUID
    public var title: String
    public var command: String
    public var detail: String?

    public init(
        id: UUID = UUID(),
        title: String,
        command: String,
        detail: String? = nil
    ) {
        self.id = id
        self.title = title
        self.command = command
        self.detail = detail
    }

    /// Pre-seeded starter snippets matching the mobile agent workflow.
    public static let defaults: [QuickSnippetModel] = [
        QuickSnippetModel(
            id: UUID(uuidString: "A1000000-0000-0000-0000-000000000001")!,
            title: "Firstmate",
            command: "fm",
            detail: "Attach or launch Herdr + firstmate"
        ),
        QuickSnippetModel(
            id: UUID(uuidString: "A1000000-0000-0000-0000-000000000002")!,
            title: "Git Status",
            command: "git status",
            detail: "Inspect working tree state"
        ),
        QuickSnippetModel(
            id: UUID(uuidString: "A1000000-0000-0000-0000-000000000003")!,
            title: "Tmux Attach",
            command: "tmux attach || tmux",
            detail: "Reattach existing tmux session or start one"
        ),
        QuickSnippetModel(
            id: UUID(uuidString: "A1000000-0000-0000-0000-000000000004")!,
            title: "Compact Context",
            command: "/compact",
            detail: "Summarize active agent conversation"
        )
    ]

    /// Filters snippets case-insensitively across title, command, and detail.
    public static func filter(_ snippets: [QuickSnippetModel], query: String) -> [QuickSnippetModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return snippets }
        return snippets.filter { snippet in
            snippet.title.localizedCaseInsensitiveContains(trimmed)
                || snippet.command.localizedCaseInsensitiveContains(trimmed)
                || (snippet.detail?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }
}

/// Payload presented in `URLConfirmationSheet` after tapping a reconstructed terminal URL.
public struct URLConfirmationPayload: Identifiable, Equatable, Hashable, Sendable, Codable {
    public let id: UUID
    public let url: URL
    public let rawText: String
    public let isWrappedAcrossLines: Bool

    public init(
        id: UUID = UUID(),
        url: URL,
        rawText: String? = nil,
        isWrappedAcrossLines: Bool = false
    ) {
        self.id = id
        self.url = url
        self.rawText = rawText ?? url.absoluteString
        self.isWrappedAcrossLines = isWrappedAcrossLines
    }

    public static func isBrowserOpenable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    public var isBrowserOpenable: Bool {
        Self.isBrowserOpenable(url)
    }

    /// Reconstructs a browser-openable `http`/`https` URL with a non-empty host from potentially
    /// soft-wrapped terminal text by trimming outer whitespace and stripping interior line breaks.
    public init?(
        id: UUID = UUID(),
        reconstructing rawText: String,
        isWrappedAcrossLines: Bool? = nil
    ) {
        let trimmedOuter = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmedOuter
            .replacingOccurrences(of: "\r\n", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        let containsInteriorLineBreak = normalized != trimmedOuter

        guard !normalized.isEmpty,
              let parsed = URL(string: normalized, encodingInvalidCharacters: false),
              Self.isBrowserOpenable(parsed) else {
            return nil
        }

        self.id = id
        self.url = parsed
        self.rawText = rawText
        self.isWrappedAcrossLines = isWrappedAcrossLines ?? containsInteriorLineBreak
    }

    public var displayURLString: String {
        url.absoluteString
    }

    public var hostDisplay: String {
        if let host = url.host, !host.isEmpty {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        return url.absoluteString
    }

    public var schemeDisplay: String {
        (url.scheme ?? "url").uppercased()
    }
}

/// User-configurable preferences exposed in `SettingsView`.
public struct PocketshellSettingsModel: Equatable, Hashable, Sendable, Codable {
    public var fontSize: Double
    public var trackpadHoldMilliseconds: Int
    public var trackpadStepPoints: Double
    public var voiceAutoEnter: Bool
    public var jpegQuality: Double
    public var maxImageDimensionPx: Int
    public var autoReconnect: Bool
    public var hapticsEnabled: Bool
    public var defaultThemeID: String

    public static let supportedImageDimensions: [Int] = [1024, 1536, 2048, 3072, 4096]

    public init(
        fontSize: Double = 14.0,
        trackpadHoldMilliseconds: Int = 250,
        trackpadStepPoints: Double = 28.0,
        voiceAutoEnter: Bool = false,
        jpegQuality: Double = 0.85,
        maxImageDimensionPx: Int = 2048,
        autoReconnect: Bool = true,
        hapticsEnabled: Bool = true,
        defaultThemeID: String = TerminalThemePreset.obsidianMint.id
    ) {
        self.fontSize = min(max(fontSize, 10.0), 24.0)
        self.trackpadHoldMilliseconds = min(max(trackpadHoldMilliseconds, 120), 600)
        self.trackpadStepPoints = min(max(trackpadStepPoints, 12.0), 60.0)
        self.voiceAutoEnter = voiceAutoEnter
        self.jpegQuality = min(max(jpegQuality, 0.40), 1.0)
        self.maxImageDimensionPx = max(512, maxImageDimensionPx)
        self.autoReconnect = autoReconnect
        self.hapticsEnabled = hapticsEnabled
        self.defaultThemeID = defaultThemeID
    }

    public var trackpadHoldDurationSeconds: TimeInterval {
        TimeInterval(trackpadHoldMilliseconds) / 1000.0
    }
}
