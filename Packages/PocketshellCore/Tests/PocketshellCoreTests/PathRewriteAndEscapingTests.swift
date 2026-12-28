import Foundation
import PocketshellCore
import XCTest

final class PathRewriteAndEscapingTests: XCTestCase {
    func testWindowsForwardAndBackslashRewriteToWSL() {
        let rule = PathRewriteRule(
            sftpPrefix: "C:/Users/alice/",
            ptyPrefix: "/mnt/c/Users/alice/"
        )

        XCTAssertEqual(
            rule.rewrite("C:/Users/alice/.term-uploads/img-20261223-001512-a4f1.jpg"),
            "/mnt/c/Users/alice/.term-uploads/img-20261223-001512-a4f1.jpg"
        )

        XCTAssertEqual(
            rule.rewrite(#"C:\Users\alice\.term-uploads\nested\shot.jpg"#),
            "/mnt/c/Users/alice/.term-uploads/nested/shot.jpg"
        )

        // Case-insensitive Windows drive and prefix matching while preserving suffix casing
        XCTAssertEqual(
            rule.rewrite("c:/users/alice/.term-uploads/Photo_01.JPG"),
            "/mnt/c/Users/alice/.term-uploads/Photo_01.JPG"
        )
    }

    func testNonMatchingPathsRemainUntouched() {
        let rule = PathRewriteRule(
            sftpPrefix: "C:/Users/alice/",
            ptyPrefix: "/mnt/c/Users/alice/"
        )

        let linuxPath = "/home/devuser/.term-uploads/img-1.jpg"
        XCTAssertEqual(rule.rewrite(linuxPath), linuxPath)

        let otherDrive = "D:/Users/alice/.term-uploads/img-1.jpg"
        XCTAssertEqual(rule.rewrite(otherDrive), otherDrive)

        // Partial directory name overlap must NOT rewrite
        let partialOverlap = "C:/Users/alice2/.term-uploads/img-1.jpg"
        XCTAssertEqual(rule.rewrite(partialOverlap), partialOverlap)
    }

    func testPOSIXShellEscapingWithSafeAndUnsafeCharacters() {
        XCTAssertEqual(
            POSIXShellEscaper.escape("/home/devuser/.term-uploads/img-20261223.jpg", trailingSpace: true),
            "/home/devuser/.term-uploads/img-20261223.jpg "
        )

        XCTAssertEqual(
            POSIXShellEscaper.escape("/home/devuser/.term-uploads/img-20261223.jpg", trailingSpace: false),
            "/home/devuser/.term-uploads/img-20261223.jpg"
        )

        XCTAssertEqual(
            POSIXShellEscaper.escape("/tmp/my screenshot 1.jpg", trailingSpace: true),
            "'/tmp/my screenshot 1.jpg' "
        )

        XCTAssertEqual(
            POSIXShellEscaper.escape("/tmp/it's a photo.jpg", trailingSpace: false),
            "'/tmp/it'\\''s a photo.jpg'"
        )

        XCTAssertEqual(
            POSIXShellEscaper.escape("/tmp/$HOME;rm -rf /|`id`.jpg", trailingSpace: true),
            "'/tmp/$HOME;rm -rf /|`id`.jpg' "
        )

        XCTAssertEqual(POSIXShellEscaper.escape("", trailingSpace: true), "'' ")
    }

    func testRemotePathBuilderAncestorsAndTildeExpansion() {
        XCTAssertEqual(
            RemotePathBuilder.ancestorDirectories(for: "/home/devuser/.term-uploads/sub"),
            ["/home", "/home/devuser", "/home/devuser/.term-uploads", "/home/devuser/.term-uploads/sub"]
        )

        XCTAssertEqual(
            RemotePathBuilder.ancestorDirectories(for: #"C:\Users\alice\.term-uploads"#),
            ["C:/Users", "C:/Users/alice", "C:/Users/alice/.term-uploads"]
        )

        XCTAssertEqual(
            RemotePathBuilder.expandTilde("~/.term-uploads", homeDirectory: "/home/devuser/"),
            "/home/devuser/.term-uploads"
        )

        XCTAssertEqual(
            RemotePathBuilder.join(directory: "/home/devuser/.term-uploads/", filename: "img.jpg"),
            "/home/devuser/.term-uploads/img.jpg"
        )
    }

    func testRootSlashPathRewriteAndRemotePathHelpers() {
        let rootPTYRule = PathRewriteRule(sftpPrefix: "/mnt/c/", ptyPrefix: "/")
        XCTAssertEqual(rootPTYRule.rewrite("/mnt/c/a.jpg"), "/a.jpg")
        XCTAssertEqual(rootPTYRule.rewrite("/mnt/c/"), "/")

        let rootSFTPRule = PathRewriteRule(sftpPrefix: "/", ptyPrefix: "/wsl-root")
        XCTAssertEqual(rootSFTPRule.rewrite("/tmp/a.jpg"), "/wsl-root/tmp/a.jpg")
        XCTAssertEqual(rootSFTPRule.rewrite("/"), "/wsl-root")

        let identityRootRule = PathRewriteRule(sftpPrefix: "/", ptyPrefix: "/")
        XCTAssertEqual(identityRootRule.rewrite("/tmp/a.jpg"), "/tmp/a.jpg")
        XCTAssertEqual(identityRootRule.rewrite("/"), "/")

        XCTAssertEqual(RemotePathBuilder.expandTilde("~/a", homeDirectory: "/"), "/a")
        XCTAssertEqual(RemotePathBuilder.expandTilde("~/", homeDirectory: "/"), "/")
        XCTAssertEqual(RemotePathBuilder.expandTilde("~", homeDirectory: "///"), "/")
        XCTAssertEqual(RemotePathBuilder.join(directory: "///", filename: "a.jpg"), "/a.jpg")
        XCTAssertEqual(RemotePathBuilder.join(directory: "/", filename: "a.jpg"), "/a.jpg")
        XCTAssertEqual(RemotePathBuilder.ancestorDirectories(for: "///"), [])
    }

    func testSFTPFilenameValidationRejectsTraversalAndControlCharacters() throws {
        XCTAssertEqual(try RemotePathBuilder.validateFilename("img-20261223.jpg"), "img-20261223.jpg")
        XCTAssertEqual(try RemotePathBuilder.validateFilename(" my screenshot 1.jpg "), "my screenshot 1.jpg")

        let rejected = [
            "",
            "   ",
            ".",
            "..",
            "/",
            "///",
            "../../.ssh/authorized_keys",
            "..\\..\\evil.txt",
            "sub/img.jpg",
            "sub\\img.jpg",
            "img\u{00}.jpg",
            "img\u{03}id\r.jpg",
            "img\n.jpg",
            "img\u{1B}[31m.jpg",
            "img\u{7F}.jpg",
            "img\u{9B}31m.jpg"
        ]

        for candidate in rejected {
            XCTAssertThrowsError(
                try RemotePathBuilder.validateFilename(candidate),
                "Expected filename \(candidate.debugDescription) to be rejected"
            ) { error in
                XCTAssertEqual(error as? CitadelSSHError, .invalidRemotePath(candidate))
            }
        }
    }

    func testPOSIXShellEscaperEscapesControlCharactersWithANSICQuoting() {
        let ptyInjection = "/home/devuser/.term-uploads/img\u{03}id\r.jpg"
        let escapedInjection = POSIXShellEscaper.escape(ptyInjection, trailingSpace: true)
        XCTAssertEqual(escapedInjection, "$'/home/devuser/.term-uploads/img\\003id\\r.jpg' ")
        XCTAssertFalse(
            escapedInjection.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }
        )

        let mixedControls = "/tmp/a'b\\c\u{1B}[31m\n\t\u{00}\u{7F}.jpg"
        let escapedMixed = POSIXShellEscaper.escape(mixedControls, trailingSpace: false)
        XCTAssertEqual(escapedMixed, "$'/tmp/a\\'b\\\\c\\033[31m\\n\\t\\000\\177.jpg'")
        XCTAssertFalse(
            escapedMixed.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }
        )
    }
}
