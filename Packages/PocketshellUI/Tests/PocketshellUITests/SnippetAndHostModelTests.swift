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
        let linuxDraft = HostPreset.linuxDevBox.makeDraft(existingPublicKey: "ssh-ed25519 AAAATEST")
        XCTAssertTrue(linuxDraft.isValid)
        XCTAssertEqual(linuxDraft.hostname, "your-tailscale-host.ts.net")
        XCTAssertEqual(linuxDraft.resolvedPort, 22)
        XCTAssertEqual(linuxDraft.username, "user")
        XCTAssertEqual(linuxDraft.startupCommand, "tmux attach || tmux")

        let linuxCard = linuxDraft.toHostCardModel()
        XCTAssertEqual(linuxCard.addressDisplay, "user@your-tailscale-host.ts.net:22")
        XCTAssertEqual(linuxCard.subtitleDisplay, "Key · tmux")
        XCTAssertEqual(linuxCard.publicKey, "ssh-ed25519 AAAATEST")

        let winSSHDraft = HostPreset.windowsOpenSSH.makeDraft()
        XCTAssertTrue(winSSHDraft.isValid)
        XCTAssertEqual(winSSHDraft.resolvedPort, 22)
        XCTAssertEqual(winSSHDraft.username, "user")
        XCTAssertEqual(winSSHDraft.remoteUploadDirectory, "C:/Users/user/.term-uploads")
        XCTAssertEqual(winSSHDraft.sftpRewriteSourcePrefix, "C:/Users/user")
        XCTAssertEqual(winSSHDraft.sftpRewriteTargetPrefix, "/mnt/c/Users/user")
        XCTAssertEqual(winSSHDraft.toHostCardModel().addressDisplay, "user@your-workstation.ts.net:22")

        let wslDraft = HostPreset.windowsWSL2.makeDraft()
        XCTAssertTrue(wslDraft.isValid)
        XCTAssertEqual(wslDraft.remoteUploadDirectory, "~/.term-uploads")
        let wslCard = wslDraft.toHostCardModel()
        XCTAssertEqual(wslCard.addressDisplay, "user@your-workstation.ts.net:2222")
        XCTAssertEqual(wslCard.subtitleDisplay, "Key · tmux")

        // Validation catches incomplete rewrite prefixes and bad ports
        var invalidRewrite = winSSHDraft
        invalidRewrite.sftpRewriteTargetPrefix = ""
        XCTAssertFalse(invalidRewrite.isValid)

        var invalidPort = linuxDraft
        invalidPort.portText = "99999"
        XCTAssertFalse(invalidPort.isValid)
    }

    func testHostDraftCredentialValidationForCreateAndEdit() {
        var newKeyDraft = HostDraft(
            hostname: "dev-box.ts.net",
            port: 2222,
            username: "devuser",
            authKind: .importedKey
        )
        XCTAssertFalse(newKeyDraft.isValid)
        XCTAssertNotNil(newKeyDraft.validationError)
        XCTAssertFalse(newKeyDraft.preservesSavedCredentialWhenBlank)

        newKeyDraft.importedPrivateKey = "-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----"
        XCTAssertTrue(newKeyDraft.isValid)

        var newPasswordDraft = HostDraft(
            hostname: "dev-box.ts.net",
            port: 22,
            username: "devuser",
            authKind: .password
        )
        XCTAssertFalse(newPasswordDraft.isValid)
        newPasswordDraft.password = "   "
        XCTAssertFalse(newPasswordDraft.isValid)
        newPasswordDraft.password = "s3cr3t"
        XCTAssertTrue(newPasswordDraft.isValid)

        let savedPasswordHost = HostCardModel(
            name: "win",
            hostname: "workstation.ts.net",
            port: 22,
            username: "devuser",
            authKind: .password
        )
        var editPasswordDraft = savedPasswordHost.toDraft()
        XCTAssertTrue(editPasswordDraft.preservesSavedCredentialWhenBlank)
        XCTAssertTrue(editPasswordDraft.isValid)

        editPasswordDraft.authKind = .importedKey
        XCTAssertFalse(editPasswordDraft.preservesSavedCredentialWhenBlank)
        XCTAssertFalse(editPasswordDraft.isValid)

        editPasswordDraft.authKind = .password
        XCTAssertTrue(editPasswordDraft.preservesSavedCredentialWhenBlank)
        XCTAssertTrue(editPasswordDraft.isValid)

        let savedKeyHost = HostCardModel(
            name: "wsl",
            hostname: "workstation.ts.net",
            port: 2222,
            username: "devuser",
            authKind: .importedKey
        )
        let editKeyDraft = savedKeyHost.toDraft()
        XCTAssertTrue(editKeyDraft.preservesSavedCredentialWhenBlank)
        XCTAssertTrue(editKeyDraft.isValid)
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
        let localPayload = URLConfirmationPayload(reconstructing: "http://dev-box:8080/status")
        XCTAssertNotNil(localPayload)
        XCTAssertEqual(localPayload?.hostDisplay, "dev-box:8080")
        XCTAssertEqual(localPayload?.isWrappedAcrossLines, false)
        XCTAssertEqual(localPayload?.isBrowserOpenable, true)

        let crlfWrapped = URLConfirmationPayload(reconstructing: "https://example.com/pull/42\r\n?tab=files")
        XCTAssertNotNil(crlfWrapped)
        XCTAssertEqual(crlfWrapped?.displayURLString, "https://example.com/pull/42?tab=files")
        XCTAssertEqual(crlfWrapped?.isWrappedAcrossLines, true)

        let trailingNewlinePayload = URLConfirmationPayload(reconstructing: "\nhttps://example.com/status\n")
        XCTAssertNotNil(trailingNewlinePayload)
        XCTAssertEqual(trailingNewlinePayload?.displayURLString, "https://example.com/status")
        XCTAssertEqual(trailingNewlinePayload?.isWrappedAcrossLines, false)

        let trailingCRLFPayload = URLConfirmationPayload(reconstructing: "\r\nhttps://example.com/status\r\n")
        XCTAssertNotNil(trailingCRLFPayload)
        XCTAssertEqual(trailingCRLFPayload?.displayURLString, "https://example.com/status")
        XCTAssertEqual(trailingCRLFPayload?.isWrappedAcrossLines, false)

        XCTAssertNil(URLConfirmationPayload(reconstructing: "tel:911"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "sms:+15551234567"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "facetime:user@example.com"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "itms-services://?action=download-manifest"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "file:///etc/passwd"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "javascript:alert(1)"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "error: connection refused"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "C:/Users/alice/file.txt"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "dev-box:8080/status"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "https://"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "https:///only-path"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "https://example.com/has spaces"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "not a valid url"))
        XCTAssertNil(URLConfirmationPayload(reconstructing: "   "))

        let telPayload = URLConfirmationPayload(url: URL(string: "tel:911")!)
        XCTAssertFalse(telPayload.isBrowserOpenable)
    }

    func testSettingsModelDefaultsClampingAndLegacyDecoding() throws {
        let defaults = PocketshellSettingsModel()
        XCTAssertEqual(defaults.terminalFont, .jetBrainsMonoNerd)
        XCTAssertEqual(defaults.dialCustomSlot, .tmux)
        XCTAssertTrue(defaults.holdArrowEnabled)
        XCTAssertEqual(defaults.holdArrowZone, .rightHalf)
        XCTAssertEqual(defaults.trackpadHoldMilliseconds, 250)
        XCTAssertEqual(defaults.trackpadHoldDurationSeconds, 0.25, accuracy: 0.0001)
        XCTAssertEqual(defaults.trackpadStepPoints, 28.0)
        XCTAssertFalse(defaults.voiceAutoEnter)
        XCTAssertFalse(defaults.voiceAutoSendAfterPause)
        XCTAssertEqual(defaults.voiceAutoSendDelaySeconds, 2.5, accuracy: 0.0001)
        XCTAssertEqual(defaults.voiceEngine, .appleOnDevice)
        XCTAssertEqual(defaults.whisperModel, PocketshellSettingsModel.defaultWhisperModel)
        XCTAssertEqual(defaults.jpegQuality, 0.85, accuracy: 0.0001)
        XCTAssertEqual(defaults.maxImageDimensionPx, 2048)
        XCTAssertTrue(defaults.autoReconnect)

        let clamped = PocketshellSettingsModel(
            fontSize: 99,
            trackpadHoldMilliseconds: 10,
            trackpadStepPoints: 200,
            voiceAutoSendDelaySeconds: 99,
            jpegQuality: 0.1
        )
        XCTAssertEqual(clamped.fontSize, 24.0)
        XCTAssertEqual(clamped.trackpadHoldMilliseconds, 120)
        XCTAssertEqual(clamped.trackpadStepPoints, 60.0)
        XCTAssertEqual(clamped.voiceAutoSendDelaySeconds, 8.0, accuracy: 0.0001)
        XCTAssertEqual(clamped.jpegQuality, 0.40, accuracy: 0.0001)

        // Legacy v1 settings JSON missing new keys decodes cleanly with safe defaults.
        let legacyJSON = """
        {
          "fontSize": 16,
          "trackpadHoldMilliseconds": 300,
          "trackpadStepPoints": 24,
          "voiceAutoEnter": true,
          "jpegQuality": 0.9,
          "maxImageDimensionPx": 1536,
          "autoReconnect": false,
          "hapticsEnabled": true,
          "defaultThemeID": "dracula"
        }
        """
        let decoded = try JSONDecoder().decode(PocketshellSettingsModel.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.fontSize, 16)
        XCTAssertEqual(decoded.voiceAutoEnter, true)
        XCTAssertEqual(decoded.terminalFont, .jetBrainsMonoNerd)
        XCTAssertEqual(decoded.dialCustomSlot, .tmux)
        XCTAssertEqual(decoded.holdArrowZone, .rightHalf)
        XCTAssertFalse(decoded.voiceAutoSendAfterPause)
        XCTAssertEqual(decoded.voiceEngine, .appleOnDevice)

        // Persisted settings with removed `copyScreen` or `selectMode` dial slot decode safely to `.tmux`.
        for removedSlot in ["copyScreen", "selectMode"] {
            let removedSlotJSON = """
            {
              "fontSize": 15,
              "dialCustomSlot": "\(removedSlot)"
            }
            """
            let migrated = try JSONDecoder().decode(PocketshellSettingsModel.self, from: Data(removedSlotJSON.utf8))
            XCTAssertEqual(migrated.fontSize, 15)
            XCTAssertEqual(migrated.dialCustomSlot, .tmux)
        }

        let cleared = PocketshellSettingsModel(
            whisperEndpointURL: "",
            whisperModel: "  "
        )
        XCTAssertEqual(cleared.whisperEndpointURL, "")
        XCTAssertEqual(cleared.whisperModel, "  ")
    }
}
