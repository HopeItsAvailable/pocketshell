import Foundation

/// Optional SFTP-to-PTY path prefix rewrite rule (e.g., Windows OpenSSH `C:/Users/HaMik/` -> WSL2 `/mnt/c/Users/HaMik/`).
public struct PathRewriteConfig: Equatable, Sendable, Codable {
    public let sftpPrefix: String
    public let ptyPrefix: String

    public init(sftpPrefix: String, ptyPrefix: String) {
        self.sftpPrefix = sftpPrefix
        self.ptyPrefix = ptyPrefix
    }
}

/// Formats uploaded SFTP remote paths for safe terminal PTY injection with optional prefix rewriting
/// and POSIX shell escaping.
public enum RemotePathFormatter {
    /// Rewrites `remotePath` when it matches `config.sftpPrefix`, normalizing Windows backslashes
    /// to forward slashes and matching Windows drive prefixes case-insensitively on clean path boundaries.
    /// Returns `remotePath` untouched when `config.sftpPrefix` does not match.
    public static func rewrite(_ remotePath: String, config: PathRewriteConfig) -> String {
        guard !config.sftpPrefix.isEmpty else {
            return remotePath
        }

        let normalizedPath = remotePath.replacingOccurrences(of: "\\", with: "/")
        let normalizedSftpPrefix = config.sftpPrefix.replacingOccurrences(of: "\\", with: "/")
        let normalizedPtyPrefix = config.ptyPrefix.replacingOccurrences(of: "\\", with: "/")

        let cleanSftpPrefix = trimTrailingSlashesPreservingRoot(normalizedSftpPrefix)
        let cleanPtyPrefix = trimTrailingSlashesPreservingRoot(normalizedPtyPrefix)

        let caseInsensitive = isWindowsDrivePath(cleanSftpPrefix)

        if cleanSftpPrefix == "/" {
            guard normalizedPath.hasPrefix("/") else {
                return remotePath
            }
            if cleanPtyPrefix == "/" {
                return normalizedPath
            }
            return cleanPtyPrefix + normalizedPath
        }

        if stringsEqual(normalizedPath, cleanSftpPrefix, caseInsensitive: caseInsensitive) {
            return cleanPtyPrefix
        }

        let prefixWithSlash = cleanSftpPrefix + "/"
        if hasPrefix(normalizedPath, prefix: prefixWithSlash, caseInsensitive: caseInsensitive) {
            let remainderStart = normalizedPath.index(
                normalizedPath.startIndex,
                offsetBy: cleanSftpPrefix.count
            )
            let remainder = String(normalizedPath[remainderStart...]) // starts with "/"
            if cleanPtyPrefix == "/" {
                return remainder
            }
            return cleanPtyPrefix + remainder
        }

        return remotePath
    }

    /// Escapes a path for POSIX shells while preserving a leading `~/` (or standalone `~`) unquoted
    /// for tilde expansion and encoding ASCII/C1 control characters using ANSI-C `$'...'` quoting.
    public static func posixShellEscape(_ path: String) -> String {
        guard !path.isEmpty else {
            return "''"
        }

        if path == "~" {
            return "~"
        }

        let scalars = path.unicodeScalars
        let firstIndex = scalars.startIndex
        if scalars[firstIndex] == "~" {
            let secondIndex = scalars.index(after: firstIndex)
            if secondIndex < scalars.endIndex, scalars[secondIndex] == "/" {
                let remainderStart = scalars.index(after: secondIndex)
                guard remainderStart < scalars.endIndex else {
                    return "~/"
                }
                let remainder = String(scalars[remainderStart...])
                return "~/" + escapePathSegment(remainder)
            }
        }

        return escapePathSegment(path)
    }

    /// Applies optional SFTP-to-PTY prefix rewriting, POSIX shell escaping, and optional trailing space.
    public static func formatForTerminal(
        remotePath: String,
        rewrite: PathRewriteConfig? = nil,
        appendTrailingSpace: Bool = true
    ) -> String {
        let effectivePath = rewrite.map { Self.rewrite(remotePath, config: $0) } ?? remotePath
        let escaped = posixShellEscape(effectivePath)
        return appendTrailingSpace ? escaped + " " : escaped
    }

    // MARK: - Helpers

    private static func trimTrailingSlashesPreservingRoot(_ path: String) -> String {
        guard path.count > 1 else {
            return path
        }
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private static func isWindowsDrivePath(_ path: String) -> Bool {
        let scalars = path.unicodeScalars
        guard scalars.count >= 2 else {
            return false
        }
        let first = scalars[scalars.startIndex]
        let second = scalars[scalars.index(after: scalars.startIndex)]
        let isAsciiLetter = (first >= "A" && first <= "Z") || (first >= "a" && first <= "z")
        return isAsciiLetter && second == ":"
    }

    private static func stringsEqual(_ lhs: String, _ rhs: String, caseInsensitive: Bool) -> Bool {
        if caseInsensitive {
            return lhs.caseInsensitiveCompare(rhs) == .orderedSame
        }
        return lhs == rhs
    }

    private static func hasPrefix(_ value: String, prefix: String, caseInsensitive: Bool) -> Bool {
        guard value.count >= prefix.count else {
            return false
        }
        let endIndex = value.index(value.startIndex, offsetBy: prefix.count)
        let candidate = value[..<endIndex]
        if caseInsensitive {
            return candidate.caseInsensitiveCompare(prefix) == .orderedSame
        }
        return candidate == prefix
    }

    private static func escapePathSegment(_ value: String) -> String {
        if value.unicodeScalars.allSatisfy(isSafeUnquotedScalar) {
            return value
        }

        if value.unicodeScalars.contains(where: isControlScalar) {
            return ansiCQuote(value)
        }

        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    private static func ansiCQuote(_ value: String) -> String {
        let hexDigits: [Unicode.Scalar] = Array("0123456789abcdef".unicodeScalars)
        var result = "$'"
        result.reserveCapacity(value.count + 8)

        for scalar in value.unicodeScalars {
            switch scalar {
            case "'":
                result.append("\\'")
            case "\\":
                result.append("\\\\")
            default:
                if isControlScalar(scalar) {
                    for byte in scalar.utf8 {
                        result.append("\\x")
                        result.unicodeScalars.append(hexDigits[Int(byte >> 4)])
                        result.unicodeScalars.append(hexDigits[Int(byte & 0x0F)])
                    }
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }

        result.append("'")
        return result
    }

    private static func isControlScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F, 0x80...0x9F:
            return true
        default:
            return false
        }
    }

    private static func isSafeUnquotedScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, // 0-9
             0x41...0x5A, // A-Z
             0x61...0x7A, // a-z
             0x2E,        // .
             0x5F,        // _
             0x2F,        // /
             0x40,        // @
             0x3A,        // :
             0x2B,        // +
             0x2D:        // -
            return true
        default:
            return false
        }
    }
}
