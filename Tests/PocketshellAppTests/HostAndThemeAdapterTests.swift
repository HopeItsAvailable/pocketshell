import Foundation
import PocketshellCore
import PocketshellUI
import PocketshellVoiceMedia
import XCTest
@testable import Pocketshell

final class HostAndThemeAdapterTests: XCTestCase {
    func testHostProfileToCardModelAndDraftRoundTrip() throws {
        let backend = InMemoryKeychainBackend()
        let hostStore = KeychainHostStore(backend: backend)
        let keyPair = try hostStore.generateEd25519KeyPair(keyID: "k-winssh", comment: "pocketshell")

        let profile = HostProfile(
            name: "workstation (Windows SSH)",
            hostname: "workstation.ts.net",
            port: 22,
            username: "devuser",
            authMethod: .generatedEd25519(keyID: "k-winssh"),
            startupCommand: "tmux attach || tmux",
            remoteUploadDirectory: "C:/Users/alice/.term-uploads",
            pathRewriteRule: PathRewriteRule(
                sftpPrefix: "C:/Users/alice/",
                ptyPrefix: "/mnt/c/Users/alice/"
            ),
            themeID: TerminalThemePreset.tokyoNight.id,
            autoReconnect: true
        )

        let card = HostProfileAdapter.toCardModel(profile, hostStore: hostStore)
        XCTAssertEqual(card.id, profile.id)
        XCTAssertEqual(card.name, "workstation (Windows SSH)")
        XCTAssertEqual(card.hostname, "workstation.ts.net")
        XCTAssertEqual(card.port, 22)
        XCTAssertEqual(card.username, "devuser")
        XCTAssertEqual(card.authKind, .generatedEd25519)
        XCTAssertEqual(card.startupCommand, "tmux attach || tmux")
        XCTAssertEqual(card.remoteUploadDirectory, "C:/Users/alice/.term-uploads")
        XCTAssertEqual(card.sftpRewriteSourcePrefix, "C:/Users/alice/")
        XCTAssertEqual(card.sftpRewriteTargetPrefix, "/mnt/c/Users/alice/")
        XCTAssertEqual(card.themeID, TerminalThemePreset.tokyoNight.id)
        XCTAssertEqual(card.publicKey, keyPair.openSSHPublicKey)

        var draft = card.toDraft()
        draft.startupCommand = "tmux attach || tmux"
        draft.themeID = TerminalThemePreset.dracula.id

        let (updated, superseded) = try HostProfileAdapter.makeProfile(
            from: draft,
            existing: profile,
            stagedGeneratedKeyID: nil,
            hostStore: hostStore
        )

        XCTAssertNil(superseded)
        XCTAssertEqual(updated.id, profile.id)
        XCTAssertEqual(updated.authMethod, .generatedEd25519(keyID: "k-winssh"))
        XCTAssertEqual(updated.startupCommand, "tmux attach || tmux")
        XCTAssertEqual(updated.themeID, TerminalThemePreset.dracula.id)
        XCTAssertEqual(
            updated.pathRewriteRule,
            PathRewriteRule(sftpPrefix: "C:/Users/alice/", ptyPrefix: "/mnt/c/Users/alice/")
        )
    }

    func testHostProfileAdapterPasswordAndCredentialCleanup() throws {
        let backend = InMemoryKeychainBackend()
        let hostStore = KeychainHostStore(backend: backend)

        let draft = HostDraft(
            name: "dev-box",
            hostname: "dev-box.ts.net",
            port: 22,
            username: "devuser",
            authKind: .password,
            password: "initial-secret",
            remoteUploadDirectory: "~/.term-uploads",
            themeID: TerminalThemePreset.gruvboxDark.id
        )

        let (created, superseded) = try HostProfileAdapter.makeProfile(
            from: draft,
            existing: nil,
            stagedGeneratedKeyID: nil,
            hostStore: hostStore
        )
        XCTAssertNil(superseded)

        guard case .password(let secretID) = created.authMethod else {
            XCTFail("Expected password authMethod")
            return
        }
        XCTAssertEqual(try hostStore.loadPassword(secretID: secretID), "initial-secret")

        // Editing with blank password preserves existing secretID
        var editDraft = HostProfileAdapter.toCardModel(created, hostStore: hostStore).toDraft()
        editDraft.name = "dev-box-renamed"
        editDraft.password = ""
        let (edited, editSuperseded) = try HostProfileAdapter.makeProfile(
            from: editDraft,
            existing: created,
            stagedGeneratedKeyID: nil,
            hostStore: hostStore
        )
        XCTAssertNil(editSuperseded)
        XCTAssertEqual(edited.authMethod, .password(secretID: secretID))
        XCTAssertEqual(try hostStore.loadPassword(secretID: secretID), "initial-secret")

        // Reference-counted deletion keeps secret while another host references it
        var duplicate = edited
        duplicate.id = UUID()
        HostProfileAdapter.deleteCredentialIfUnreferenced(
            edited.authMethod,
            remainingHosts: [duplicate],
            hostStore: hostStore
        )
        XCTAssertEqual(try hostStore.loadPassword(secretID: secretID), "initial-secret")

        // Deleting last referencing host cleans up Keychain secret
        HostProfileAdapter.deleteCredentialIfUnreferenced(
            edited.authMethod,
            remainingHosts: [],
            hostStore: hostStore
        )
        XCTAssertNil(try hostStore.loadPassword(secretID: secretID))
    }

    func testThemeAdapterMapsAllUIPresetsToComplete16ColorPalettes() {
        func wcagContrast(_ a: RGBColor, _ b: RGBColor) -> Double {
            func linearize(_ byte: UInt8) -> Double {
                let c = Double(byte) / 255.0
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let l1 = 0.2126 * linearize(a.r) + 0.7152 * linearize(a.g) + 0.0722 * linearize(a.b)
            let l2 = 0.2126 * linearize(b.r) + 0.7152 * linearize(b.g) + 0.0722 * linearize(b.b)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }

        for uiPreset in TerminalThemePreset.allPresets {
            let palette = ThemeAdapter.terminalPalette(for: uiPreset.id)
            XCTAssertEqual(palette.id, uiPreset.id)
            XCTAssertEqual(palette.ansiColors.count, 16)
            XCTAssertEqual(palette.swatchColors.count, 5)

            // Independent WCAG 2.1 oracle: selected text must meet AA (>= 4.5:1) against its
            // selection highlight, and the selection box must stand out from the canvas (>= 1.4:1).
            let selectionTextContrast = wcagContrast(palette.selectionForeground, palette.selection)
            XCTAssertGreaterThanOrEqual(
                selectionTextContrast,
                4.5,
                "\(palette.name) selection foreground contrast \(selectionTextContrast) below WCAG AA"
            )
            let selectionBoxContrast = wcagContrast(palette.selection, palette.background)
            XCTAssertGreaterThanOrEqual(
                selectionBoxContrast,
                1.4,
                "\(palette.name) selection background contrast \(selectionBoxContrast) too faint against canvas"
            )
        }

        // Unknown theme falls back safely to Obsidian Mint
        let fallback = ThemeAdapter.terminalPalette(for: "nonexistent-theme")
        XCTAssertEqual(fallback.id, TerminalThemePalette.obsidianMint.id)
    }

    func testURLConfirmationAdapterMapsWrappedAndOSC8AndRejectsNonWebSchemes() throws {
        let wrappedURL = try XCTUnwrap(URL(string: "https://github.com/example/pocketshell/pull/42?tab=checks"))
        let wrappedMatch = DetectedURLMatch(
            url: wrappedURL,
            displayString: wrappedURL.absoluteString,
            source: .wrappedText,
            isMultiLine: true
        )
        let wrappedPayload = try XCTUnwrap(URLConfirmationAdapter.makePayload(from: wrappedMatch))
        XCTAssertEqual(wrappedPayload.url, wrappedURL)
        XCTAssertTrue(wrappedPayload.isWrappedAcrossLines)
        XCTAssertTrue(wrappedPayload.isBrowserOpenable)

        let singleLineURL = try XCTUnwrap(URL(string: "https://example.com/single-line"))
        let singleLineMatch = DetectedURLMatch(
            url: singleLineURL,
            displayString: singleLineURL.absoluteString,
            source: .wrappedText,
            isMultiLine: false
        )
        let singleLinePayload = try XCTUnwrap(URLConfirmationAdapter.makePayload(from: singleLineMatch))
        XCTAssertFalse(singleLinePayload.isWrappedAcrossLines)

        let osc8URL = try XCTUnwrap(URL(string: "https://tailscale.com/admin"))
        let osc8Match = DetectedURLMatch(
            url: osc8URL,
            displayString: osc8URL.absoluteString,
            source: .osc8,
            isMultiLine: false
        )
        let osc8Payload = try XCTUnwrap(URLConfirmationAdapter.makePayload(from: osc8Match))
        XCTAssertEqual(osc8Payload.url, osc8URL)
        XCTAssertFalse(osc8Payload.isWrappedAcrossLines)

        let badURL = try XCTUnwrap(URL(string: "javascript:alert(1)"))
        let badMatch = DetectedURLMatch(url: badURL, displayString: badURL.absoluteString, source: .osc8)
        XCTAssertNil(URLConfirmationAdapter.makePayload(from: badMatch))
    }

    func testAppPreferencesStorePersistsSettingsSnippetsAndTerminalFontSize() {
        let suiteName = "com.pocketshell.tests.prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = AppPreferencesStore(userDefaults: defaults)

        var settings = prefs.loadSettings()
        settings.fontSize = 18.0
        settings.terminalFont = .sfMono
        settings.dialCustomSlot = .arrowPad
        settings.holdArrowEnabled = true
        settings.holdArrowZone = .leftHalf
        settings.voiceAutoEnter = true
        settings.voiceAutoSendAfterPause = true
        settings.voiceAutoSendDelaySeconds = 3.5
        settings.voiceEngine = .whisperAPI
        settings.voiceCustomVocabulary = "kubectl, tailnet"
        settings.whisperEndpointURL = "http://localhost:8000/v1/audio/transcriptions"
        settings.whisperModel = "whisper-large-v3-turbo"
        settings.jpegQuality = 0.75
        settings.maxImageDimensionPx = 1536
        settings.defaultThemeID = TerminalThemePreset.dracula.id
        prefs.saveSettings(settings)

        XCTAssertEqual(TerminalFontPreferences.loadFontSize(from: defaults), 18.0)
        XCTAssertEqual(TerminalFontPreferences.loadFontFamily(from: defaults), .sfMono)

        let reloadedSettings = prefs.loadSettings()
        XCTAssertEqual(reloadedSettings, settings)

        let customSnippet = QuickSnippetModel(title: "Logs", command: "journalctl -u ssh -n 50")
        prefs.saveSnippets(QuickSnippetModel.defaults + [customSnippet])
        let reloadedSnippets = prefs.loadSnippets()
        XCTAssertEqual(reloadedSnippets.count, QuickSnippetModel.defaults.count + 1)
        XCTAssertEqual(reloadedSnippets.last?.command, "journalctl -u ssh -n 50")

        TerminalFontPreferences.saveFontSize(28.0, to: defaults)
        let clampedUpper = prefs.loadSettings()
        XCTAssertEqual(clampedUpper.fontSize, 24.0)
        XCTAssertEqual(TerminalFontPreferences.loadFontSize(from: defaults), 24.0)

        TerminalFontPreferences.saveFontSize(9.0, to: defaults)
        let clampedLower = prefs.loadSettings()
        XCTAssertEqual(clampedLower.fontSize, 10.0)
        XCTAssertEqual(TerminalFontPreferences.loadFontSize(from: defaults), 10.0)
    }

    func testResolveUploadPathForFormattingOnlyUsesTildeCandidateWhenRuleMatches() {
        let nonMatchingRule = PathRewriteConfig(
            sftpPrefix: "~/other/",
            ptyPrefix: "/mnt/c/other/"
        )
        let preserved = TerminalTabSession.resolveUploadPathForFormatting(
            remoteSFTPPath: "C:/Users/alice/.term-uploads/img.jpg",
            requestedDirectory: "~/.term-uploads",
            filename: "img.jpg",
            pathRewrite: nonMatchingRule
        )
        XCTAssertEqual(preserved, "C:/Users/alice/.term-uploads/img.jpg")

        let matchingRule = PathRewriteConfig(
            sftpPrefix: "~/.term-uploads/",
            ptyPrefix: "/mnt/c/Users/alice/.term-uploads/"
        )
        let rewrittenCandidate = TerminalTabSession.resolveUploadPathForFormatting(
            remoteSFTPPath: "C:/Users/alice/.term-uploads/img.jpg",
            requestedDirectory: "~/.term-uploads",
            filename: "img.jpg",
            pathRewrite: matchingRule
        )
        XCTAssertEqual(rewrittenCandidate, "~/.term-uploads/img.jpg")
    }
}
