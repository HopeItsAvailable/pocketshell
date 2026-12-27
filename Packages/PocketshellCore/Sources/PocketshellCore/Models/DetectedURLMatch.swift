import Foundation

/// A hyperlink detected from a terminal tap (either explicit OSC 8 or soft-wrapped text reconstruction).
public struct DetectedURLMatch: Identifiable, Equatable, Hashable, Sendable {
    public enum Source: String, Codable, Equatable, Hashable, Sendable {
        case osc8
        case wrappedText
    }

    public let url: URL
    public let displayString: String
    public let source: Source

    public var id: String {
        "\(source.rawValue):\(url.absoluteString)"
    }

    public init(url: URL, displayString: String, source: Source) {
        self.url = url
        self.displayString = displayString
        self.source = source
    }
}
