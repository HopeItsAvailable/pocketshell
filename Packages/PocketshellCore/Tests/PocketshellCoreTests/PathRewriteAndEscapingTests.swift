@preconcurrency import Citadel
import Foundation
import os
@testable import PocketshellCore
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
            RemotePathBuilder.ancestorDirectories(for: "/C:/Users/alice/.term-uploads"),
            ["/C:/Users", "/C:/Users/alice", "/C:/Users/alice/.term-uploads"]
        )

        XCTAssertEqual(
            RemotePathBuilder.legacyPresetPlaceholderHome(
                for: "/home/user/.term-uploads",
                activeUsername: "cisco"
            ),
            "/home/user"
        )
        XCTAssertNil(
            RemotePathBuilder.legacyPresetPlaceholderHome(
                for: "/home/user/.term-uploads",
                activeUsername: "user"
            )
        )
        XCTAssertNil(
            RemotePathBuilder.legacyPresetPlaceholderHome(
                for: "/home/cisco/.term-uploads",
                activeUsername: "cisco"
            )
        )
        XCTAssertEqual(
            RemotePathBuilder.legacyPresetPlaceholderHome(
                for: "C:/Users/user/.term-uploads",
                activeUsername: "HaMik"
            ),
            "C:/Users/user"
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

    // MARK: - SFTPUploadPipeline & Error Diagnostics

    private final class MockSFTPFileHandle: SFTPFileHandleProtocol, @unchecked Sendable {
        let path: String
        private let lock = NSLock()
        private(set) var writeCalls: [(offset: UInt64, bytes: Data)] = []
        private(set) var closeCount = 0
        var failWriteAtCallIndex: Int?
        var writeError: Error = SFTPError.connectionClosed
        var closeError: Error?

        init(path: String) {
            self.path = path
        }

        func write(_ data: Data, at offset: UInt64) async throws {
            let errorToThrow: Error? = lock.withLock {
                let index = writeCalls.count
                if let failIndex = failWriteAtCallIndex, failIndex == index {
                    return writeError
                }
                writeCalls.append((offset: offset, bytes: data))
                return nil
            }
            if let errorToThrow {
                throw errorToThrow
            }
        }

        func close() async throws {
            let errorToThrow: Error? = lock.withLock {
                closeCount += 1
                return closeError
            }
            if let errorToThrow {
                throw errorToThrow
            }
        }

        var reassembledData: Data {
            lock.withLock {
                var result = Data()
                for call in writeCalls.sorted(by: { $0.offset < $1.offset }) {
                    let end = Int(call.offset) + call.bytes.count
                    if result.count < end {
                        result.append(contentsOf: repeatElement(0, count: end - result.count))
                    }
                    result.replaceSubrange(Int(call.offset)..<end, with: call.bytes)
                }
                return result
            }
        }
    }

    private final class MockSFTPSession: SFTPSessionProtocol, @unchecked Sendable {
        private let lock = NSLock()
        var realPathResponses: [String: Result<String, Error>] = [".": .success("/home/cisco")]
        var existingPaths: [String: SFTPFileAttributes] = [
            "/home": MockSFTPSession.directoryAttributes,
            "/home/cisco": MockSFTPSession.directoryAttributes
        ]
        var mkdirErrors: [String: Error] = [:]
        var createOnMkdirFailurePaths: Set<String> = []
        var openError: Error?
        var fileHandleFactory: ((String) -> MockSFTPFileHandle)?

        private(set) var realPathCalls: [String] = []
        private(set) var statCalls: [String] = []
        private(set) var mkdirCalls: [String] = []
        private(set) var openedFiles: [MockSFTPFileHandle] = []
        private(set) var openedFlags: [SFTPOpenFileFlags] = []

        static var directoryAttributes: SFTPFileAttributes {
            var attrs = SFTPFileAttributes()
            attrs.permissions = 0o040755
            return attrs
        }

        static var regularFileAttributes: SFTPFileAttributes {
            var attrs = SFTPFileAttributes()
            attrs.permissions = 0o100644
            return attrs
        }

        func getRealPath(atPath path: String) async throws -> String {
            let result: Result<String, Error> = lock.withLock {
                realPathCalls.append(path)
                return realPathResponses[path] ?? .failure(SFTPError.invalidResponse)
            }
            return try result.get()
        }

        func getAttributes(at path: String) async throws -> SFTPFileAttributes {
            let attrs: SFTPFileAttributes? = lock.withLock {
                statCalls.append(path)
                return existingPaths[path]
            }
            guard let attrs else {
                throw SFTPError.invalidResponse
            }
            return attrs
        }

        func createDirectory(atPath path: String) async throws {
            let errorToThrow: Error? = lock.withLock {
                mkdirCalls.append(path)
                if let err = mkdirErrors[path] {
                    if createOnMkdirFailurePaths.contains(path) {
                        existingPaths[path] = Self.directoryAttributes
                    }
                    return err
                }
                existingPaths[path] = Self.directoryAttributes
                return nil
            }
            if let errorToThrow {
                throw errorToThrow
            }
        }

        func openFile(filePath: String, flags: SFTPOpenFileFlags) async throws -> any SFTPFileHandleProtocol {
            let result: Result<MockSFTPFileHandle, Error> = lock.withLock {
                if let openError {
                    return .failure(openError)
                }
                let handle = fileHandleFactory?(filePath) ?? MockSFTPFileHandle(path: filePath)
                openedFiles.append(handle)
                openedFlags.append(flags)
                return .success(handle)
            }
            return try result.get()
        }

        func close() async throws {}
    }

    func testSFTPUploadExpandsTildeCreatesDirectoryAndWritesExactChunkOffsets() async throws {
        let session = MockSFTPSession()
        let payload = Data((0..<40_000).map { UInt8($0 & 0xFF) })
        let recordedFractions = OSAllocatedUnfairLock<[Double]>(initialState: [])

        let result = try await SFTPUploadPipeline.upload(
            using: session,
            data: payload,
            remoteDirectory: "~/.term-uploads",
            filename: "img-20270101-220000-ab12.jpg",
            activeUsername: "cisco",
            chunkSize: 16_384,
            pathRewriteRule: nil
        ) { progress in
            recordedFractions.withLock { list in
                list.append(progress.fractionCompleted)
            }
        }

        XCTAssertEqual(result.remoteSFTPPath, "/home/cisco/.term-uploads/img-20270101-220000-ab12.jpg")
        XCTAssertEqual(result.terminalInsertPath, "/home/cisco/.term-uploads/img-20270101-220000-ab12.jpg")
        XCTAssertEqual(result.bytesUploaded, 40_000)
        XCTAssertEqual(session.mkdirCalls, ["/home/cisco/.term-uploads"])
        XCTAssertEqual(session.openedFlags, [[.write, .create, .truncate]])

        let handle = try XCTUnwrap(session.openedFiles.first)
        XCTAssertEqual(handle.writeCalls.map(\.offset), [0, 16_384, 32_768])
        XCTAssertEqual(handle.writeCalls.map { $0.bytes.count }, [16_384, 16_384, 7_232])
        XCTAssertEqual(handle.reassembledData, payload)
        XCTAssertEqual(handle.closeCount, 1)

        let fractions = recordedFractions.withLock { $0 }
        XCTAssertEqual(fractions.count, 3)
        XCTAssertEqual(fractions.last ?? 0, 1.0, accuracy: 0.0001)
    }

    func testSFTPUploadSkipsMkdirWhenTargetDirectoryAlreadyExistsAndHandlesConcurrentMkdirRace() async throws {
        // Fast path: target directory already exists.
        let existingSession = MockSFTPSession()
        existingSession.existingPaths["/home/cisco/.term-uploads"] = MockSFTPSession.directoryAttributes
        existingSession.mkdirErrors["/home/cisco/.term-uploads"] = SFTPError.invalidResponse

        let first = try await SFTPUploadPipeline.upload(
            using: existingSession,
            data: Data([1, 2, 3, 4]),
            remoteDirectory: "~/.term-uploads",
            filename: "photo-1.jpg",
            activeUsername: "cisco",
            pathRewriteRule: nil,
            onProgress: nil
        )
        XCTAssertEqual(first.remoteSFTPPath, "/home/cisco/.term-uploads/photo-1.jpg")
        XCTAssertTrue(existingSession.mkdirCalls.isEmpty)

        // Race path: mkdir throws (e.g. SSH_FX_FAILURE when created concurrently), re-stat succeeds.
        let raceSession = MockSFTPSession()
        raceSession.mkdirErrors["/home/cisco/.term-uploads"] = SFTPError.invalidResponse
        raceSession.createOnMkdirFailurePaths.insert("/home/cisco/.term-uploads")

        let second = try await SFTPUploadPipeline.upload(
            using: raceSession,
            data: Data([5, 6, 7]),
            remoteDirectory: "~/.term-uploads",
            filename: "photo-2.jpg",
            activeUsername: "cisco",
            pathRewriteRule: nil,
            onProgress: nil
        )
        XCTAssertEqual(second.remoteSFTPPath, "/home/cisco/.term-uploads/photo-2.jpg")
        XCTAssertEqual(raceSession.mkdirCalls, ["/home/cisco/.term-uploads"])
    }

    func testSFTPUploadHealsLegacyWSL2PlaceholderAndFallsBackRealpathEmptyString() async throws {
        let session = MockSFTPSession()
        // Simulate server where realpath(".") fails and realpath("") returns home.
        session.realPathResponses = [
            ".": .failure(SFTPError.invalidResponse),
            "": .success("/home/cisco")
        ]

        // Legacy saved host still has `/home/user/.term-uploads`, while active username is `cisco`
        // and `/home/user` does not exist on the host -> heals to `/home/cisco/.term-uploads`.
        let healed = try await SFTPUploadPipeline.upload(
            using: session,
            data: Data([9, 8, 7]),
            remoteDirectory: "/home/user/.term-uploads",
            filename: "shot-1.jpg",
            activeUsername: "cisco",
            pathRewriteRule: nil,
            onProgress: nil
        )
        XCTAssertEqual(healed.remoteSFTPPath, "/home/cisco/.term-uploads/shot-1.jpg")
        XCTAssertEqual(session.realPathCalls, [".", ""])

        // When `/home/user` genuinely exists on the host, preserve `/home/user/.term-uploads`.
        let literalSession = MockSFTPSession()
        literalSession.existingPaths["/home/user"] = MockSFTPSession.directoryAttributes
        let preserved = try await SFTPUploadPipeline.upload(
            using: literalSession,
            data: Data([1, 2]),
            remoteDirectory: "/home/user/.term-uploads",
            filename: "shot-2.jpg",
            activeUsername: "cisco",
            pathRewriteRule: nil,
            onProgress: nil
        )
        XCTAssertEqual(preserved.remoteSFTPPath, "/home/user/.term-uploads/shot-2.jpg")
    }

    func testSFTPUploadPropagatesDescriptiveStepErrorsAndFormatsStatusCodes() async {
        // 1. Status code formatting (no opaque NSError code 1).
        XCTAssertEqual(
            SFTPErrorFormatter.formatStatus(code: .permissionDenied, message: "Permission denied"),
            "SSH_FX_PERMISSION_DENIED (Permission denied)"
        )
        XCTAssertEqual(
            SFTPErrorFormatter.formatStatus(code: .noSuchFile, message: ""),
            "SSH_FX_NO_SUCH_FILE"
        )
        XCTAssertTrue(
            SFTPErrorFormatter.describe(
                SFTPError.connectionClosed,
                step: "write",
                path: "/home/cisco/.term-uploads/a.jpg"
            ).contains("[write] '/home/cisco/.term-uploads/a.jpg'")
        )

        // 2. mkdir failure is never silently swallowed.
        let mkdirFailSession = MockSFTPSession()
        mkdirFailSession.mkdirErrors["/restricted"] = SFTPError.missingResponse
        mkdirFailSession.mkdirErrors["/restricted/.term-uploads"] = SFTPError.missingResponse
        do {
            _ = try await SFTPUploadPipeline.upload(
                using: mkdirFailSession,
                data: Data([1]),
                remoteDirectory: "/restricted/.term-uploads",
                filename: "a.jpg",
                activeUsername: "cisco",
                pathRewriteRule: nil,
                onProgress: nil
            )
            XCTFail("Expected mkdir failure to throw")
        } catch let error as CitadelSSHError {
            guard case .sftpUnavailable(let detail) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(detail.contains("[mkdir]"), "Missing step tag: \(detail)")
            XCTAssertTrue(detail.contains("/restricted/.term-uploads"), "Missing path: \(detail)")
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        // 3. Target path exists as regular file -> rejected cleanly.
        let fileCollisionSession = MockSFTPSession()
        fileCollisionSession.existingPaths["/home/cisco/.term-uploads"] = MockSFTPSession.regularFileAttributes
        do {
            _ = try await SFTPUploadPipeline.upload(
                using: fileCollisionSession,
                data: Data([1]),
                remoteDirectory: "~/.term-uploads",
                filename: "a.jpg",
                activeUsername: "cisco",
                pathRewriteRule: nil,
                onProgress: nil
            )
            XCTFail("Expected non-directory collision to throw")
        } catch let error as CitadelSSHError {
            guard case .sftpUnavailable(let detail) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(detail.contains("not a directory"), "Unexpected detail: \(detail)")
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        // 4. Write failure mid-upload closes file handle and tags [write].
        let writeFailSession = MockSFTPSession()
        writeFailSession.existingPaths["/home/cisco/.term-uploads"] = MockSFTPSession.directoryAttributes
        let failingHandle = MockSFTPFileHandle(path: "/home/cisco/.term-uploads/b.jpg")
        failingHandle.failWriteAtCallIndex = 1
        failingHandle.writeError = SFTPError.connectionClosed
        writeFailSession.fileHandleFactory = { _ in failingHandle }

        do {
            _ = try await SFTPUploadPipeline.upload(
                using: writeFailSession,
                data: Data(repeating: 0xAB, count: 20_000),
                remoteDirectory: "~/.term-uploads",
                filename: "b.jpg",
                activeUsername: "cisco",
                chunkSize: 16_384,
                pathRewriteRule: nil,
                onProgress: nil
            )
            XCTFail("Expected write failure to throw")
        } catch let error as CitadelSSHError {
            guard case .sftpUnavailable(let detail) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(detail.contains("[write]"), "Missing [write] tag: \(detail)")
            XCTAssertTrue(detail.contains("b.jpg"), "Missing path: \(detail)")
            XCTAssertEqual(failingHandle.closeCount, 1)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        // 5. Realpath failure propagates [realpath].
        let realpathFailSession = MockSFTPSession()
        realpathFailSession.realPathResponses = [
            ".": .failure(SFTPError.missingResponse),
            "": .failure(SFTPError.missingResponse)
        ]
        do {
            _ = try await SFTPUploadPipeline.upload(
                using: realpathFailSession,
                data: Data([1]),
                remoteDirectory: "~/.term-uploads",
                filename: "c.jpg",
                activeUsername: "cisco",
                pathRewriteRule: nil,
                onProgress: nil
            )
            XCTFail("Expected realpath failure to throw")
        } catch let error as CitadelSSHError {
            guard case .sftpUnavailable(let detail) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(detail.contains("[realpath]"), "Missing [realpath] tag: \(detail)")
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }
}
