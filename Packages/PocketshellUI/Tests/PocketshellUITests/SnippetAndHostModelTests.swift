import XCTest
import PocketshellUI

final class SnippetAndHostModelTests: XCTestCase {
    func testDefaultSnippetsAndCaseInsensitiveFiltering() {
        let defaults = QuickSnippetModel.defaults
        let commands = Set(defaults.map(\.command))

        XCTAssertTrue(commands.contains("fm"))
        XCTAssertTrue(commands.contains("git status"))
        XCTAssertTrue(commands.contains("tmux attach || tmux"))
        XCTAssertTrue(commands.contains("/compact"))

        // Blank query returns all
        XCTAssertEqual(QuickSnippetModel.filter(defaults, query: "   ").count, defaults.count)

        // Case-insensitive match by command
        let gitMatches = QuickSnippetModel.filter(defaults, query: "GIT STATUS")
        XCTAssertEqual(gitMatches.map(\.command), ["git status"])

        // Case-insensitive match by title
        let firstmateMatches = QuickSnippetModel.filter(defaults, query: "firstmate")
        XCTAssertEqual(firstmateMatches.map(\.command), ["fm"])

        // No match
        XCTAssertTrue(QuickSnippetModel.filter(defaults, query: "nonexistent-xyz").isEmpty)
    }

    func testHostPresetGenerationAndValidation() {
        let wslDraft = HostPreset.windows20WSL2.makeDraft(existingPublicKey: "ssh-ed25519 AAAATEST")
        XCTAssertTrue(wslDraft.isValid)
        XCTAssertEqual(wslDraft.hostname, "windows-20")
        XCTAssertEqual(wslDraft.resolvedPort, 2222)
        XCTAssertEqual(wslDraft.username, "cisco")
        XCTAssertEqual(wslDraft.startupCommand, "fm")

        let wslCard = wslDraft.toHostCardModel()
        XCTAssertEqual(wslCard.addressDisplay, "cisco@windows-20:2222")
        XCTAssertEqual(wslCard.subtitleDisplay, "Key · fm")
        XCTAssertEqual(wslCard.publicKey, "ssh-ed25519 AAAATEST")

        let winSSHDraft = HostPreset.windows20WinSSH.makeDraft()
        XCTAssertTrue(winSSHDraft.isValid)
        XCTAssertEqual(winSSHDraft.resolvedPort, 22)
        XCTAssertEqual(winSSHDraft.sftpRewriteSourcePrefix, "C:/Users/HaMik")
        XCTAssertEqual(winSSHDraft.sftpRewriteTargetPrefix, "/mnt/c/Users/HaMik")

        let macDraft = HostPreset.macbook20.makeDraft()
        XCTAssertTrue(macDraft.isValid)
        let macCard = macDraft.toHostCardModel()
        XCTAssertEqual(macCard.addressDisplay, "cisco@macbook-20:22")
        XCTAssertEqual(macCard.subtitleDisplay, "Key · Plain shell")

        // Validation catches incomplete rewrite prefixes and bad ports
        var invalidRewrite = winSSHDraft
        invalidRewrite.sftpRewriteTargetPrefix = ""
        XCTAssertFalse(invalidRewrite.isValid)

        var invalidPort = wslDraft
        invalidPort.portText = "99999"
        XCTAssertFalse(invalidPort.isValid)
    }

    func testAllTerminalThemePresetsExposeFiveSwatchColors() {
        XCTAssertEqual(TerminalThemePreset.allPresets.count, 5)
        for preset in TerminalThemePreset.allPresets {
            XCTAssertEqual(preset.swatchHexes.count, 5, "Preset \(preset.name) must expose 5 swatch colors")
            XCTAssertEqual(preset.swatchColors.count, 5)
        }
    }

    func testURLConfirmationPayloadReconstructionAndFormatting() {
        let wrapped = "https://github.com/example/pocketshell/pull/42?\nfeature=wrapped-url&\r\nmode=safe"
        let payload = URLConfirmationPayload(reconstructing: wrapped)

        XCTAssertNotNil(payload)
        XCTAssertEqual(
            payload?.displayURLString,
            "https://github.com/example/pocketshell/pull/42?feature=wrapped-url&mode=safe"
        )
        XCTAssertEqual(payload?.hostDisplay, "github.com")
        XCTAssertEqual(payload?.schemeDisplay, "HTTPS")
        XCTAssertEqual(payload?.isWrappedAcrossLines, true)

        // Single-line URL with port
        let localPayload = URLConfirmationPayload(reconstructing: "http://windows-20:8080/status")
        XCTAssertNotNil(localPayload)
        XCTAssertEqual(localPayload?.hostDisplay, "windows-20:8080")
        XCTAssertEqual(localPayload?.isWrappedAcrossLines, false)

        // Invalid string without scheme returns nil
        XCTAssertNil(URLConfirmationPayload(reconstructing: "not a valid url"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "   "))
    }

    func testSettingsModelDefaultsAndClamping() {
        let defaults = PocketshellSettingsModel()
        XCTAssertEqual(defaults.trackpadHoldMilliseconds, 250)
        XCTAssertEqual(defaults.trackpadHoldDurationSeconds, 0.25, accuracy: 0.0001)
        XCTAssertEqual(defaults.trackpadStepPoints, 28.0)
        XCTAssertFalse(defaults.voiceAutoEnter)
        XCTAssertEqual(defaults.jpegQuality, 0.85, accuracy: 0.0001)
        XCTAssertEqual(defaults.maxImageDimensionPx, 2048)
        XCTAssertTrue(defaults.autoReconnect)

        let clamped = PocketshellSettingsModel(
            fontSize: 99,
            trackpadHoldMilliseconds: 10,
            trackpadStepPoints: 200,
            jpegQuality: 0.1
        )
        XCTAssertEqual(clamped.fontSize, 24.0)
        XCTAssertEqual(clamped.trackpadHoldMilliseconds, 120)
        XCTAssertEqual(clamped.trackpadStepPoints, 60.0)
        XCTAssertEqual(clamped.jpegQuality, 0.40, accuracy: 0.0001)
    }
}
