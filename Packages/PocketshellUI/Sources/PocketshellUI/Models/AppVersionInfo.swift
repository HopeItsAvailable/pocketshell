import Foundation

/// Reads and formats the installed Pocketshell app version and build number for display
/// in the Settings screen footer.
public enum AppVersionInfo {
    /// Marketing version shown when the running bundle does not provide one
    /// (e.g., SwiftPM tests and previews).
    public static let fallbackVersion = "0.5.1"

    /// Reads the marketing version (`CFBundleShortVersionString`) from `bundle`
    /// (default `.main`). Falls back to `fallbackVersion` when absent or blank.
    public static func marketingVersion(in bundle: Bundle = .main) -> String {
        marketingVersion(from: bundle.infoDictionary)
    }

    /// Reads the raw `CFBundleShortVersionString` value from the given info dictionary,
    /// falling back to `fallbackVersion` when the key is missing or the value is blank.
    public static func marketingVersion(from infoDictionary: [String: Any]? = nil) -> String {
        let raw = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? fallbackVersion : raw
    }

    /// Reads the build number (`CFBundleVersion`) from `bundle` (default `.main`).
    /// Returns an empty string when the key is missing or the value is blank.
    public static func buildNumber(in bundle: Bundle = .main) -> String {
        buildNumber(from: bundle.infoDictionary)
    }

    /// Reads the raw `CFBundleVersion` value from the given info dictionary,
    /// returning an empty string when the key is missing or the value is blank.
    public static func buildNumber(from infoDictionary: [String: Any]? = nil) -> String {
        (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Formats version and build as `Pocketshell v0.5.1 (Build 1)`,
    /// or `Pocketshell v0.5.1` when the build is empty.
    /// An empty version falls back to `fallbackVersion`.
    public static func displayString(version: String, build: String) -> String {
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveVersion = trimmedVersion.isEmpty ? fallbackVersion : trimmedVersion
        let trimmedBuild = build.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBuild.isEmpty else {
            return "Pocketshell v\(effectiveVersion)"
        }
        return "Pocketshell v\(effectiveVersion) (Build \(trimmedBuild))"
    }

    /// The formatted version string read from `bundle` (default `.main`).
    public static func currentDisplayString(in bundle: Bundle = .main) -> String {
        displayString(
            version: marketingVersion(in: bundle),
            build: buildNumber(in: bundle)
        )
    }
}
