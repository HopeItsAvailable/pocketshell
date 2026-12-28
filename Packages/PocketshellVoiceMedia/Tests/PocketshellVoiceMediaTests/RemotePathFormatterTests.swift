import XCTest
@testable import PocketshellVoiceMedia

final class RemotePathFormatterTests: XCTestCase {
    func testStandardLinuxPathUnquotedWithTrailingSpace() {
        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: "/home/devuser/.term-uploads/img-20261223-010203-a4f1.jpg"
        )
        XCTAssertEqual(formatted, "/home/devuser/.term-uploads/img-20261223-010203-a4f1.jpg ")
    }

    func testTrailingSpaceToggle() {
        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: "/home/devuser/.term-uploads/img.jpg",
            appendTrailingSpace: false
        )
        XCTAssertEqual(formatted, "/home/devuser/.term-uploads/img.jpg")
    }

    func testPosixShellEscapingForSpacesQuotesDollarAndBackticks() {
        let spaced = RemotePathFormatter.formatForTerminal(
            remotePath: "/home/devuser/my uploads/screen shot 1.jpg"
        )
        XCTAssertEqual(spaced, "'/home/devuser/my uploads/screen shot 1.jpg' ")

        let treacherous = RemotePathFormatter.formatForTerminal(
            remotePath: "/tmp/o'reilly/$HOME/`id`;(test).jpg",
            appendTrailingSpace: false
        )
        XCTAssertEqual(treacherous, "'/tmp/o'\\''reilly/$HOME/`id`;(test).jpg'")

        XCTAssertEqual(RemotePathFormatter.posixShellEscape(""), "''")
    }

    func testWindowsOpenSSHForwardSlashRewriteToWSL2() {
        let rewrite = PathRewriteConfig(
            sftpPrefix: "C:/Users/alice/",
            ptyPrefix: "/mnt/c/Users/alice/"
        )

        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: "C:/Users/alice/.term-uploads/img.jpg",
            rewrite: rewrite
        )
        XCTAssertEqual(formatted, "/mnt/c/Users/alice/.term-uploads/img.jpg ")
    }

    func testWindowsOpenSSHBackslashAndCaseInsensitiveDriveRewriteToWSL2() {
        let rewrite = PathRewriteConfig(
            sftpPrefix: "C:/Users/alice",
            ptyPrefix: "/mnt/c/Users/alice"
        )

        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: #"c:\Users\alice\.term-uploads\img.jpg"#,
            rewrite: rewrite
        )
        XCTAssertEqual(formatted, "/mnt/c/Users/alice/.term-uploads/img.jpg ")
    }

    func testWindowsPathWithSpacesRewrittenAndShellEscaped() {
        let rewrite = PathRewriteConfig(
            sftpPrefix: #"C:\Users\alice\"#,
            ptyPrefix: "/mnt/c/Users/alice"
        )

        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: #"C:\Users\alice\My Screenshots\photo '1'.jpg"#,
            rewrite: rewrite
        )
        XCTAssertEqual(formatted, "'/mnt/c/Users/alice/My Screenshots/photo '\\''1'\\''.jpg' ")
    }

    func testNonMatchingPrefixPassthroughAndBoundarySafety() {
        let rewrite = PathRewriteConfig(
            sftpPrefix: "C:/Users/alice",
            ptyPrefix: "/mnt/c/Users/alice"
        )

        // Completely different Linux path remains untouched.
        let linuxPath = "/home/devuser/.term-uploads/img.jpg"
        XCTAssertEqual(RemotePathFormatter.rewrite(linuxPath, config: rewrite), linuxPath)

        // Sibling directory sharing a string prefix ("aliceBackup") must NOT rewrite.
        let siblingPath = "C:/Users/aliceBackup/.term-uploads/img.jpg"
        XCTAssertEqual(RemotePathFormatter.rewrite(siblingPath, config: rewrite), siblingPath)
    }

    func testTildeLeadingPathsPreserveExpansionWhileEscapingRemainder() {
        XCTAssertEqual(
            RemotePathFormatter.formatForTerminal(remotePath: "~/.term-uploads/img.jpg"),
            "~/.term-uploads/img.jpg "
        )
        XCTAssertEqual(
            RemotePathFormatter.formatForTerminal(remotePath: "~/my dir/img.jpg"),
            "~/'my dir/img.jpg' "
        )
        XCTAssertEqual(
            RemotePathFormatter.formatForTerminal(
                remotePath: "~/my dir/o'neil.jpg",
                appendTrailingSpace: false
            ),
            "~/'my dir/o'\\''neil.jpg'"
        )
        XCTAssertEqual(RemotePathFormatter.posixShellEscape("~"), "~")
        XCTAssertEqual(RemotePathFormatter.posixShellEscape("~/"), "~/")

        XCTAssertEqual(
            RemotePathFormatter.posixShellEscape("/tmp/foo~bar/img.jpg"),
            "'/tmp/foo~bar/img.jpg'"
        )
        XCTAssertEqual(
            RemotePathFormatter.posixShellEscape("~alice/img.jpg"),
            "'~alice/img.jpg'"
        )

        let tildeRewrite = PathRewriteConfig(
            sftpPrefix: "C:/Users/alice",
            ptyPrefix: "~/uploads"
        )
        XCTAssertEqual(
            RemotePathFormatter.formatForTerminal(
                remotePath: #"C:\Users\alice\my dir\img.jpg"#,
                rewrite: tildeRewrite
            ),
            "~/'uploads/my dir/img.jpg' "
        )
    }

    func testControlCharactersUseAnsiCQuotingWithNoRawControlBytes() throws {
        XCTAssertEqual(
            RemotePathFormatter.posixShellEscape("/tmp/\u{03}id\r"),
            "$'/tmp/\\x03id\\x0d'"
        )
        XCTAssertEqual(
            RemotePathFormatter.posixShellEscape("/tmp/\u{7F}id\r"),
            "$'/tmp/\\x7fid\\x0d'"
        )
        XCTAssertEqual(
            RemotePathFormatter.posixShellEscape("/tmp/\u{1B}[31mred"),
            "$'/tmp/\\x1b[31mred'"
        )
        XCTAssertEqual(
            RemotePathFormatter.posixShellEscape("/tmp/\u{9B}31m"),
            "$'/tmp/\\xc2\\x9b31m'"
        )
        XCTAssertEqual(
            RemotePathFormatter.posixShellEscape("/tmp/o'reilly\\dir/\u{15}clear\n"),
            "$'/tmp/o\\'reilly\\\\dir/\\x15clear\\x0a'"
        )
        XCTAssertEqual(
            RemotePathFormatter.posixShellEscape("~/\u{03}id\r"),
            "~/$'\\x03id\\x0d'"
        )

        let controlRanges: [ClosedRange<UInt32>] = [0x00...0x1F, 0x7F...0x7F, 0x80...0x9F]
        for range in controlRanges {
            for rawValue in range {
                let scalar = try XCTUnwrap(Unicode.Scalar(rawValue))
                let escaped = RemotePathFormatter.formatForTerminal(
                    remotePath: "/tmp/a\(String(scalar))b"
                )
                XCTAssertFalse(
                    escaped.unicodeScalars.contains { candidate in
                        switch candidate.value {
                        case 0x00...0x1F, 0x7F, 0x80...0x9F:
                            return true
                        default:
                            return false
                        }
                    },
                    "Raw control byte leaked for U+\(String(rawValue, radix: 16)): \(escaped)"
                )
            }
        }
    }
}
