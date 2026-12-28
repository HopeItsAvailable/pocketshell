import Foundation

/// A hyperlink detected from a terminal tap (either explicit OSC 8 or wrapped text reconstruction).
public struct DetectedURLMatch: Identifiable, Equatable, Hashable, Sendable {
    public enum Source: String, Codable, Equatable, Hashable, Sendable {
        case osc8
        case wrappedText
    }

    public let url: URL
    public let displayString: String
    public let source: Source
    /// True only when more than one terminal row contributed to the reconstructed URL.
    public let isMultiLine: Bool

    public var id: String {
        "\(source.rawValue):\(url.absoluteString)"
    }

    public init(
        url: URL,
        displayString: String,
        source: Source,
        isMultiLine: Bool = false
    ) {
        self.url = url
        self.displayString = displayString
        self.source = source
        self.isMultiLine = isMultiLine
    }
}
