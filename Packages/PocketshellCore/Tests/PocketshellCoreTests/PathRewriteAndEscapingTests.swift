import Foundation
import PocketshellCore
import XCTest

final class PathRewriteAndEscapingTests: XCTestCase {
    func testWindowsForwardAndBackslashRewriteToWSL() {
        let rule = PathRewriteRule(
            sftpPrefix: "C:/Users/HaMik/",
            ptyPrefix: "/mnt/c/Users/HaMik/"
        )

        XCTAssertEqual(
            rule.rewrite("C:/Users/HaMik/.term-uploads/img-20261223-001512-a4f1.jpg"),
            "/mnt/c/Users/HaMik/.term-uploads/img-20261223-001512-a4f1.jpg"
        )

        XCTAssertEqual(
            rule.rewrite(#"C:\Users\HaMik\.term-uploads\nested\shot.jpg"#),
            "/mnt/c/Users/HaMik/.term-uploads/nested/shot.jpg"
        )

        // Case-insensitive Windows drive and prefix matching while preserving suffix casing
        XCTAssertEqual(
            rule.rewrite("c:/users/hamik/.term-uploads/Photo_01.JPG"),
            "/mnt/c/Users/HaMik/.term-uploads/Photo_01.JPG"
        )
    }

    func testNonMatchingPathsRemainUntouched() {
        let rule = PathRewriteRule(
            sftpPrefix: "C:/Users/HaMik/",
            ptyPrefix: "/mnt/c/Users/HaMik/"
        )

        let linuxPath = "/home/cisco/.term-uploads/img-1.jpg"
        XCTAssertEqual(rule.rewrite(linuxPath), linuxPath)

        let otherDrive = "D:/Users/HaMik/.term-uploads/img-1.jpg"
        XCTAssertEqual(rule.rewrite(otherDrive), otherDrive)

        // Partial directory name overlap must NOT rewrite
        let partialOverlap = "C:/Users/HaMik2/.term-uploads/img-1.jpg"
        XCTAssertEqual(rule.rewrite(partialOverlap), partialOverlap)
    }

    func testPOSIXShellEscapingWithSafeAndUnsafeCharacters() {
        XCTAssertEqual(
            POSIXShellEscaper.escape("/home/cisco/.term-uploads/img-20261223.jpg", trailingSpace: true),
            "/home/cisco/.term-uploads/img-20261223.jpg "
        )

        XCTAssertEqual(
            POSIXShellEscaper.escape("/home/cisco/.term-uploads/img-20261223.jpg", trailingSpace: false),
            "/home/cisco/.term-uploads/img-20261223.jpg"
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
            RemotePathBuilder.ancestorDirectories(for: "/home/cisco/.term-uploads/sub"),
            ["/home", "/home/cisco", "/home/cisco/.term-uploads", "/home/cisco/.term-uploads/sub"]
        )

        XCTAssertEqual(
            RemotePathBuilder.ancestorDirectories(for: #"C:\Users\HaMik\.term-uploads"#),
            ["C:/Users", "C:/Users/HaMik", "C:/Users/HaMik/.term-uploads"]
        )

        XCTAssertEqual(
            RemotePathBuilder.expandTilde("~/.term-uploads", homeDirectory: "/home/cisco/"),
            "/home/cisco/.term-uploads"
        )

        XCTAssertEqual(
            RemotePathBuilder.join(directory: "/home/cisco/.term-uploads/", filename: "img.jpg"),
            "/home/cisco/.term-uploads/img.jpg"
        )
    }
}
