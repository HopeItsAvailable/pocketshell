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

/// Selectable voice transcription backend exposed in `SettingsView`.
public enum VoiceEngineOption: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable, Codable {
    case appleOnDevice
    case whisperAPI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleOnDevice:
            return "Apple On-Device"
        case .whisperAPI:
            return "OpenAI-Compatible Whisper API"
        }
    }
}

/// Selectable terminal font family exposed in `SettingsView`.
public enum TerminalFontOption: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable, Codable {
    case jetBrainsMonoNerd
    case sfMono

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jetBrainsMonoNerd:
            return "JetBrainsMono Nerd Font"
        case .sfMono:
            return "SF Mono"
        }
    }

    public var postScriptName: String? {
        switch self {
        case .jetBrainsMonoNerd:
            return "JetBrainsMonoNFM-Regular"
        case .sfMono:
            return nil
        }
    }
}

/// User-configurable preferences exposed in `SettingsView`.
public struct PocketshellSettingsModel: Equatable, Hashable, Sendable, Codable {
    public static let defaultWhisperEndpointURL = "https://api.groq.com/openai/v1/audio/transcriptions"
    public static let defaultWhisperModel = "whisper-large-v3-turbo"

    public var fontSize: Double
    public var terminalFont: TerminalFontOption
    public var dialCustomSlot: CommandDialCustomSlot
    public var holdArrowEnabled: Bool
    public var holdArrowZone: HoldArrowZone
    public var trackpadHoldMilliseconds: Int
    public var trackpadStepPoints: Double
    public var voiceAutoEnter: Bool
    public var voiceAutoSendAfterPause: Bool
    public var voiceAutoSendDelaySeconds: Double
    public var voiceEngine: VoiceEngineOption
    public var voiceCustomVocabulary: String
    public var whisperEndpointURL: String
    public var whisperModel: String
    public var jpegQuality: Double
    public var maxImageDimensionPx: Int
    public var autoReconnect: Bool
    public var hapticsEnabled: Bool
    public var defaultThemeID: String

    public static let supportedImageDimensions: [Int] = [1024, 1536, 2048, 3072, 4096]

    public init(
        fontSize: Double = 14.0,
        terminalFont: TerminalFontOption = .jetBrainsMonoNerd,
        dialCustomSlot: CommandDialCustomSlot = .copyScreen,
        holdArrowEnabled: Bool = true,
        holdArrowZone: HoldArrowZone = .rightHalf,
        trackpadHoldMilliseconds: Int = 250,
        trackpadStepPoints: Double = 28.0,
        voiceAutoEnter: Bool = false,
        voiceAutoSendAfterPause: Bool = false,
        voiceAutoSendDelaySeconds: Double = 2.5,
        voiceEngine: VoiceEngineOption = .appleOnDevice,
        voiceCustomVocabulary: String = "",
        whisperEndpointURL: String = PocketshellSettingsModel.defaultWhisperEndpointURL,
        whisperModel: String = PocketshellSettingsModel.defaultWhisperModel,
        jpegQuality: Double = 0.85,
        maxImageDimensionPx: Int = 2048,
        autoReconnect: Bool = true,
        hapticsEnabled: Bool = true,
        defaultThemeID: String = TerminalThemePreset.obsidianMint.id
    ) {
        self.fontSize = min(max(fontSize, 10.0), 24.0)
        self.terminalFont = terminalFont
        self.dialCustomSlot = dialCustomSlot
        self.holdArrowEnabled = holdArrowEnabled
        self.holdArrowZone = holdArrowZone
        self.trackpadHoldMilliseconds = min(max(trackpadHoldMilliseconds, 120), 600)
        self.trackpadStepPoints = min(max(trackpadStepPoints, 12.0), 60.0)
        self.voiceAutoEnter = voiceAutoEnter
        self.voiceAutoSendAfterPause = voiceAutoSendAfterPause
        self.voiceAutoSendDelaySeconds = min(max(voiceAutoSendDelaySeconds, 1.0), 8.0)
        self.voiceEngine = voiceEngine
        self.voiceCustomVocabulary = voiceCustomVocabulary
        let trimmedEndpoint = whisperEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.whisperEndpointURL = trimmedEndpoint.isEmpty ? Self.defaultWhisperEndpointURL : trimmedEndpoint
        let trimmedModel = whisperModel.trimmingCharacters(in: .whitespacesAndNewlines)
        self.whisperModel = trimmedModel.isEmpty ? Self.defaultWhisperModel : trimmedModel
        self.jpegQuality = min(max(jpegQuality, 0.40), 1.0)
        self.maxImageDimensionPx = max(512, maxImageDimensionPx)
        self.autoReconnect = autoReconnect
        self.hapticsEnabled = hapticsEnabled
        self.defaultThemeID = defaultThemeID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            fontSize: try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? 14.0,
            terminalFont: try container.decodeIfPresent(TerminalFontOption.self, forKey: .terminalFont) ?? .jetBrainsMonoNerd,
            dialCustomSlot: try container.decodeIfPresent(CommandDialCustomSlot.self, forKey: .dialCustomSlot) ?? .copyScreen,
            holdArrowEnabled: try container.decodeIfPresent(Bool.self, forKey: .holdArrowEnabled) ?? true,
            holdArrowZone: try container.decodeIfPresent(HoldArrowZone.self, forKey: .holdArrowZone) ?? .rightHalf,
            trackpadHoldMilliseconds: try container.decodeIfPresent(Int.self, forKey: .trackpadHoldMilliseconds) ?? 250,
            trackpadStepPoints: try container.decodeIfPresent(Double.self, forKey: .trackpadStepPoints) ?? 28.0,
            voiceAutoEnter: try container.decodeIfPresent(Bool.self, forKey: .voiceAutoEnter) ?? false,
            voiceAutoSendAfterPause: try container.decodeIfPresent(Bool.self, forKey: .voiceAutoSendAfterPause) ?? false,
            voiceAutoSendDelaySeconds: try container.decodeIfPresent(Double.self, forKey: .voiceAutoSendDelaySeconds) ?? 2.5,
            voiceEngine: try container.decodeIfPresent(VoiceEngineOption.self, forKey: .voiceEngine) ?? .appleOnDevice,
            voiceCustomVocabulary: try container.decodeIfPresent(String.self, forKey: .voiceCustomVocabulary) ?? "",
            whisperEndpointURL: try container.decodeIfPresent(String.self, forKey: .whisperEndpointURL) ?? Self.defaultWhisperEndpointURL,
            whisperModel: try container.decodeIfPresent(String.self, forKey: .whisperModel) ?? Self.defaultWhisperModel,
            jpegQuality: try container.decodeIfPresent(Double.self, forKey: .jpegQuality) ?? 0.85,
            maxImageDimensionPx: try container.decodeIfPresent(Int.self, forKey: .maxImageDimensionPx) ?? 2048,
            autoReconnect: try container.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? true,
            hapticsEnabled: try container.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? true,
            defaultThemeID: try container.decodeIfPresent(String.self, forKey: .defaultThemeID) ?? TerminalThemePreset.obsidianMint.id
        )
    }

    public var trackpadHoldDurationSeconds: TimeInterval {
        TimeInterval(trackpadHoldMilliseconds) / 1000.0
    }
}
