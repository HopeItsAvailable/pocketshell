import Foundation

/// Translates an SFTP remote path prefix into the corresponding shell/PTY path prefix.
///
/// Primary use case: uploading via Windows OpenSSH SFTP (`C:/Users/HaMik/...`) while the
/// interactive terminal runs inside WSL2 Ubuntu (`/mnt/c/Users/HaMik/...`).
public struct PathRewriteRule: Codable, Hashable, Sendable {
    public var sftpPrefix: String
    public var ptyPrefix: String

    public init(sftpPrefix: String, ptyPrefix: String) {
        self.sftpPrefix = sftpPrefix
        self.ptyPrefix = ptyPrefix
    }

    /// Rewrites `remotePath` if it starts with `sftpPrefix` after normalizing `\` to `/`.
    /// Windows drive-letter prefixes (e.g. `C:/...` vs `c:/...`) are matched case-insensitively.
    /// Non-matching paths are returned untouched.
    public func rewrite(_ remotePath: String) -> String {
        let normalizedPrefix = Self.normalizeSlashes(sftpPrefix)
        guard !normalizedPrefix.isEmpty else {
            return remotePath
        }

        let normalizedPath = Self.normalizeSlashes(remotePath)
        let prefixWithoutTrailingSlash = Self.trimmingTrailingSlashes(normalizedPrefix)
        guard !prefixWithoutTrailingSlash.isEmpty else {
            return remotePath
        }

        let isWindowsDrivePrefix = Self.startsWithWindowsDrive(prefixWithoutTrailingSlash)

        guard let remainder = Self.stripPrefix(
            prefixWithoutTrailingSlash,
            from: normalizedPath,
            caseInsensitiveDriveAndPrefix: isWindowsDrivePrefix
        ) else {
            return remotePath
        }

        let normalizedPTYPrefix = Self.trimmingTrailingSlashes(Self.normalizeSlashes(ptyPrefix))
        if remainder.isEmpty {
            return normalizedPTYPrefix.isEmpty ? "/" : normalizedPTYPrefix
        }

        let cleanRemainder = String(remainder.drop(while: { $0 == "/" }))
        if cleanRemainder.isEmpty {
            return normalizedPTYPrefix.isEmpty ? "/" : normalizedPTYPrefix
        }
        if normalizedPTYPrefix.isEmpty || normalizedPTYPrefix == "/" {
            return "/" + cleanRemainder
        }
        return normalizedPTYPrefix + "/" + cleanRemainder
    }

    private static func normalizeSlashes(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/")
    }

    private static func trimmingTrailingSlashes(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func startsWithWindowsDrive(_ path: String) -> Bool {
        let chars = Array(path)
        guard chars.count >= 2 else { return false }
        return chars[0].isLetter && chars[0].isASCII && chars[1] == ":"
    }

    /// Strips `prefix` from `path` only on a clean path boundary (exact match or followed by `/`).
    private static func stripPrefix(
        _ prefix: String,
        from path: String,
        caseInsensitiveDriveAndPrefix: Bool
    ) -> String? {
        guard path.count >= prefix.count else { return nil }
        let splitIndex = path.index(path.startIndex, offsetBy: prefix.count)
        let head = String(path[..<splitIndex])
        let tail = String(path[splitIndex...])

        let matches: Bool
        if caseInsensitiveDriveAndPrefix {
            matches = head.compare(prefix, options: [.caseInsensitive, .literal]) == .orderedSame
        } else {
            matches = head == prefix
        }

        guard matches else { return nil }
        if prefix == "/" || tail.isEmpty || tail.hasPrefix("/") {
            return tail
        }
        return nil
    }
}

/// Escapes file paths for safe insertion into POSIX shells (`bash`, `zsh`, `sh`).
public enum POSIXShellEscaper {
    private static let safeASCII: Set<UInt8> = {
        var set = Set<UInt8>()
        for byte in UInt8(ascii: "a")...UInt8(ascii: "z") { set.insert(byte) }
        for byte in UInt8(ascii: "A")...UInt8(ascii: "Z") { set.insert(byte) }
        for byte in UInt8(ascii: "0")...UInt8(ascii: "9") { set.insert(byte) }
        for ch in [".", "_", "-", "/", ":", "@", "+", "=", ",", "%"] {
            if let b = ch.utf8.first { set.insert(b) }
        }
        return set
    }()

    /// Escapes `path` for a POSIX shell and optionally appends a trailing space so the user
    /// can continue typing immediately after auto-insertion.
    public static func escape(_ path: String, trailingSpace: Bool = true) -> String {
        let suffix = trailingSpace ? " " : ""
        guard !path.isEmpty else {
            return "''" + suffix
        }

        let isStrictlySafe = path.utf8.allSatisfy { safeASCII.contains($0) }
        if isStrictlySafe {
            return path + suffix
        }

        let containsControl = path.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || (0x7F...0x9F).contains(v) || v == 0x2028 || v == 0x2029
        }
        if containsControl {
            var out = "$'"
            for scalar in path.unicodeScalars {
                let v = scalar.value
                switch v {
                case 0x07: out.append("\\a")
                case 0x08: out.append("\\b")
                case 0x09: out.append("\\t")
                case 0x0A: out.append("\\n")
                case 0x0B: out.append("\\v")
                case 0x0C: out.append("\\f")
                case 0x0D: out.append("\\r")
                case 0x27: out.append("\\'")
                case 0x5C: out.append("\\\\")
                default:
                    if v < 0x20 || (0x7F...0x9F).contains(v) || v == 0x2028 || v == 0x2029 {
                        for byte in String(scalar).utf8 {
                            let d2 = (byte >> 6) & 7
                            let d1 = (byte >> 3) & 7
                            let d0 = byte & 7
                            out.append("\\\(d2)\(d1)\(d0)")
                        }
                    } else {
                        out.unicodeScalars.append(scalar)
                    }
                }
            }
            out.append("'")
            return out + suffix
        }

        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'" + suffix
    }
}
