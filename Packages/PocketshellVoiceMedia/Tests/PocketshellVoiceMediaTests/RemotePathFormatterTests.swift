import XCTest
@testable import PocketshellVoiceMedia

final class RemotePathFormatterTests: XCTestCase {
    func testStandardLinuxPathUnquotedWithTrailingSpace() {
        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: "/home/cisco/.term-uploads/img-20261223-010203-a4f1.jpg"
        )
        XCTAssertEqual(formatted, "/home/cisco/.term-uploads/img-20261223-010203-a4f1.jpg ")
    }

    func testTrailingSpaceToggle() {
        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: "/home/cisco/.term-uploads/img.jpg",
            appendTrailingSpace: false
        )
        XCTAssertEqual(formatted, "/home/cisco/.term-uploads/img.jpg")
    }

    func testPosixShellEscapingForSpacesQuotesDollarAndBackticks() {
        let spaced = RemotePathFormatter.formatForTerminal(
            remotePath: "/home/cisco/my uploads/screen shot 1.jpg"
        )
        XCTAssertEqual(spaced, "'/home/cisco/my uploads/screen shot 1.jpg' ")

        let treacherous = RemotePathFormatter.formatForTerminal(
            remotePath: "/tmp/o'reilly/$HOME/`id`;(test).jpg",
            appendTrailingSpace: false
        )
        XCTAssertEqual(treacherous, "'/tmp/o'\\''reilly/$HOME/`id`;(test).jpg'")

        XCTAssertEqual(RemotePathFormatter.posixShellEscape(""), "''")
    }

    func testWindowsOpenSSHForwardSlashRewriteToWSL2() {
        let rewrite = PathRewriteConfig(
            sftpPrefix: "C:/Users/HaMik/",
            ptyPrefix: "/mnt/c/Users/HaMik/"
        )

        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: "C:/Users/HaMik/.term-uploads/img.jpg",
            rewrite: rewrite
        )
        XCTAssertEqual(formatted, "/mnt/c/Users/HaMik/.term-uploads/img.jpg ")
    }

    func testWindowsOpenSSHBackslashAndCaseInsensitiveDriveRewriteToWSL2() {
        let rewrite = PathRewriteConfig(
            sftpPrefix: "C:/Users/HaMik",
            ptyPrefix: "/mnt/c/Users/HaMik"
        )

        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: #"c:\Users\HaMik\.term-uploads\img.jpg"#,
            rewrite: rewrite
        )
        XCTAssertEqual(formatted, "/mnt/c/Users/HaMik/.term-uploads/img.jpg ")
    }

    func testWindowsPathWithSpacesRewrittenAndShellEscaped() {
        let rewrite = PathRewriteConfig(
            sftpPrefix: #"C:\Users\HaMik\"#,
            ptyPrefix: "/mnt/c/Users/HaMik"
        )

        let formatted = RemotePathFormatter.formatForTerminal(
            remotePath: #"C:\Users\HaMik\My Screenshots\photo '1'.jpg"#,
            rewrite: rewrite
        )
        XCTAssertEqual(formatted, "'/mnt/c/Users/HaMik/My Screenshots/photo '\\''1'\\''.jpg' ")
    }

    func testNonMatchingPrefixPassthroughAndBoundarySafety() {
        let rewrite = PathRewriteConfig(
            sftpPrefix: "C:/Users/HaMik",
            ptyPrefix: "/mnt/c/Users/HaMik"
        )

        // Completely different Linux path remains untouched.
        let linuxPath = "/home/cisco/.term-uploads/img.jpg"
        XCTAssertEqual(RemotePathFormatter.rewrite(linuxPath, config: rewrite), linuxPath)

        // Sibling directory sharing a string prefix ("HaMikBackup") must NOT rewrite.
        let siblingPath = "C:/Users/HaMikBackup/.term-uploads/img.jpg"
        XCTAssertEqual(RemotePathFormatter.rewrite(siblingPath, config: rewrite), siblingPath)
    }
}
