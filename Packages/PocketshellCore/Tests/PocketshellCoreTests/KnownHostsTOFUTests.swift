import CryptoKit
import Foundation
import os
@testable import PocketshellCore
import XCTest

private final class HostKeyPromptTestGate: Sendable {
    private struct State: Sendable {
        var promptStarted: CheckedContinuation<Void, Never>?
        var decisionContinuation: CheckedContinuation<HostKeyTrustDecision, Never>?
        var started = false
        var pendingDecision: HostKeyTrustDecision?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func awaitDecision() async -> HostKeyTrustDecision {
        await withCheckedContinuation { cont in
            let (startedWaiter, immediateDecision) = state.withLock { s -> (CheckedContinuation<Void, Never>?, HostKeyTrustDecision?) in
                s.started = true
                let waiter = s.promptStarted
                s.promptStarted = nil
                if let decision = s.pendingDecision {
                    s.pendingDecision = nil
                    return (waiter, decision)
                }
                s.decisionContinuation = cont
                return (waiter, nil)
            }
            startedWaiter?.resume()
            if let immediateDecision {
                cont.resume(returning: immediateDecision)
            }
        }
    }

    func waitUntilPromptStarted() async {
        await withCheckedContinuation { cont in
            let alreadyStarted = state.withLock { s -> Bool in
                if s.started { return true }
                s.promptStarted = cont
                return false
            }
            if alreadyStarted {
                cont.resume()
            }
        }
    }

    func resolve(_ decision: HostKeyTrustDecision) {
        let cont = state.withLock { s -> CheckedContinuation<HostKeyTrustDecision, Never>? in
            if let c = s.decisionContinuation {
                s.decisionContinuation = nil
                return c
            }
            s.pendingDecision = decision
            return nil
        }
        cont?.resume(returning: decision)
    }
}

final class KnownHostsTOFUTests: XCTestCase {
    private func makeStore() -> KeychainKnownHostsStore {
        KeychainKnownHostsStore(backend: InMemoryKeychainBackend())
    }

    private func makeHostKeyWireBlob() -> (wireData: Data, expectedFingerprint: String) {
        let key = Curve25519.Signing.PrivateKey()
        let wireData = OpenSSHPublicKeyFormatter.ed25519WireBlob(
            publicKeyRawRepresentation: key.publicKey.rawRepresentation
        )
        let digest = SHA256.hash(data: wireData)
        let b64 = Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return (wireData, "SHA256:\(b64)")
    }

    func testUnknownHostFailsClosedWithoutChallengeHandler() async throws {
        let knownHostsStore = makeStore()
        let hostKey = makeHostKeyWireBlob()
        let verifier = TOFUHostKeyVerifier(store: knownHostsStore, challengeHandler: nil)

        do {
            try await verifier.verify(
                hostname: "windows-20",
                port: 2222,
                algorithm: "ssh-ed25519",
                publicKeyWireData: hostKey.wireData
            )
            XCTFail("Expected unknown host without handler to fail closed")
        } catch let error as HostKeyVerificationError {
            XCTAssertEqual(
                error,
                .untrustedUnknownHost(
                    hostname: "windows-20",
                    port: 2222,
                    fingerprintSHA256: hostKey.expectedFingerprint
                )
            )
        }

        XCTAssertNil(try knownHostsStore.loadHostKey(hostname: "windows-20", port: 2222))
    }

    func testUnknownHostRejectDoesNotPersistKey() async throws {
        let knownHostsStore = makeStore()
        let hostKey = makeHostKeyWireBlob()
        let receivedChallenges = OSAllocatedUnfairLock<[HostKeyChallenge]>(initialState: [])

        let verifier = TOFUHostKeyVerifier(store: knownHostsStore) { challenge in
            receivedChallenges.withLock { $0.append(challenge) }
            return .reject
        }

        do {
            try await verifier.verify(
                hostname: "windows-20",
                port: 2222,
                algorithm: "ssh-ed25519",
                publicKeyWireData: hostKey.wireData
            )
            XCTFail("Expected rejected unknown host to throw")
        } catch let error as HostKeyVerificationError {
            XCTAssertEqual(
                error,
                .untrustedUnknownHost(
                    hostname: "windows-20",
                    port: 2222,
                    fingerprintSHA256: hostKey.expectedFingerprint
                )
            )
        }

        let challenges = receivedChallenges.withLock { $0 }
        XCTAssertEqual(challenges.count, 1)
        XCTAssertEqual(challenges.first?.kind, .unknownHost)
        XCTAssertEqual(challenges.first?.algorithm, "ssh-ed25519")
        XCTAssertEqual(challenges.first?.fingerprintSHA256, hostKey.expectedFingerprint)
        XCTAssertNil(try knownHostsStore.loadHostKey(hostname: "windows-20", port: 2222))
    }

    func testUnknownHostAcceptPersistsAndSubsequentConnectPassesSilently() async throws {
        let knownHostsStore = makeStore()
        let hostKey = makeHostKeyWireBlob()
        let promptCount = OSAllocatedUnfairLock(initialState: 0)

        let verifier = TOFUHostKeyVerifier(store: knownHostsStore) { challenge in
            promptCount.withLock { $0 += 1 }
            XCTAssertEqual(challenge.kind, .unknownHost)
            return .trustAndSave
        }

        try await verifier.verify(
            hostname: "windows-20",
            port: 2222,
            algorithm: "ssh-ed25519",
            publicKeyWireData: hostKey.wireData
        )
        XCTAssertEqual(promptCount.withLock { $0 }, 1)

        let saved = try XCTUnwrap(knownHostsStore.loadHostKey(hostname: "windows-20", port: 2222))
        XCTAssertEqual(saved.hostKeyIdentifier, "windows-20:2222")
        XCTAssertEqual(saved.algorithm, "ssh-ed25519")
        XCTAssertEqual(saved.publicKeyWireData, hostKey.wireData)
        XCTAssertEqual(saved.fingerprintSHA256, hostKey.expectedFingerprint)

        try await verifier.verify(
            hostname: " WINDOWS-20 ",
            port: 2222,
            algorithm: "ssh-ed25519",
            publicKeyWireData: hostKey.wireData
        )
        XCTAssertEqual(promptCount.withLock { $0 }, 1)
    }

    func testChangedHostKeyMismatchRejectsAndPreservesPinnedKey() async throws {
        let knownHostsStore = makeStore()
        let originalKey = makeHostKeyWireBlob()
        let attackerKey = makeHostKeyWireBlob()

        let initialVerifier = TOFUHostKeyVerifier(store: knownHostsStore) { _ in .trustAndSave }
        try await initialVerifier.verify(
            hostname: "macbook-20",
            port: 22,
            algorithm: "ssh-ed25519",
            publicKeyWireData: originalKey.wireData
        )

        let noHandlerVerifier = TOFUHostKeyVerifier(store: knownHostsStore, challengeHandler: nil)
        do {
            try await noHandlerVerifier.verify(
                hostname: "macbook-20",
                port: 22,
                algorithm: "ssh-ed25519",
                publicKeyWireData: attackerKey.wireData
            )
            XCTFail("Expected mismatch without handler to fail closed")
        } catch let error as HostKeyVerificationError {
            XCTAssertEqual(
                error,
                .hostKeyMismatch(
                    hostname: "macbook-20",
                    port: 22,
                    expectedFingerprintSHA256: originalKey.expectedFingerprint,
                    presentedFingerprintSHA256: attackerKey.expectedFingerprint
                )
            )
        }

        let capturedChallenge = OSAllocatedUnfairLock<HostKeyChallenge?>(initialState: nil)
        let rejectingVerifier = TOFUHostKeyVerifier(store: knownHostsStore) { challenge in
            capturedChallenge.withLock { $0 = challenge }
            return .reject
        }

        do {
            try await rejectingVerifier.verify(
                hostname: "macbook-20",
                port: 22,
                algorithm: "ssh-ed25519",
                publicKeyWireData: attackerKey.wireData
            )
            XCTFail("Expected rejected mismatch to throw")
        } catch let error as HostKeyVerificationError {
            XCTAssertEqual(
                error,
                .hostKeyMismatch(
                    hostname: "macbook-20",
                    port: 22,
                    expectedFingerprintSHA256: originalKey.expectedFingerprint,
                    presentedFingerprintSHA256: attackerKey.expectedFingerprint
                )
            )
        }

        let challenge = try XCTUnwrap(capturedChallenge.withLock { $0 })
        XCTAssertTrue(challenge.isMismatch)
        XCTAssertEqual(
            challenge.kind,
            .hostKeyMismatch(
                previousFingerprintSHA256: originalKey.expectedFingerprint,
                previousAlgorithm: "ssh-ed25519"
            )
        )
        XCTAssertEqual(challenge.fingerprintSHA256, attackerKey.expectedFingerprint)

        let stillPinned = try XCTUnwrap(knownHostsStore.loadHostKey(hostname: "macbook-20", port: 22))
        XCTAssertEqual(stillPinned.publicKeyWireData, originalKey.wireData)
    }

    func testChangedHostKeyExplicitReTrustReplacesPin() async throws {
        let knownHostsStore = makeStore()
        let originalKey = makeHostKeyWireBlob()
        let rotatedKey = makeHostKeyWireBlob()

        let verifier = TOFUHostKeyVerifier(store: knownHostsStore) { _ in .trustAndSave }
        try await verifier.verify(
            hostname: "windows-20",
            port: 2222,
            algorithm: "ssh-ed25519",
            publicKeyWireData: originalKey.wireData
        )

        try await verifier.verify(
            hostname: "windows-20",
            port: 2222,
            algorithm: "ssh-ed25519",
            publicKeyWireData: rotatedKey.wireData
        )

        let pinned = try XCTUnwrap(knownHostsStore.loadHostKey(hostname: "windows-20", port: 2222))
        XCTAssertEqual(pinned.publicKeyWireData, rotatedKey.wireData)
        XCTAssertEqual(pinned.fingerprintSHA256, rotatedKey.expectedFingerprint)

        let silentVerifier = TOFUHostKeyVerifier(store: knownHostsStore, challengeHandler: nil)
        try await silentVerifier.verify(
            hostname: "windows-20",
            port: 2222,
            algorithm: "ssh-ed25519",
            publicKeyWireData: rotatedKey.wireData
        )
    }

    func testDistinctPortsAndIPv6ArePinnedIndependently() async throws {
        let knownHostsStore = makeStore()
        let wslKey = makeHostKeyWireBlob()
        let winKey = makeHostKeyWireBlob()
        let ipv6Key = makeHostKeyWireBlob()

        let verifier = TOFUHostKeyVerifier(store: knownHostsStore) { _ in .trustAndSave }
        try await verifier.verify(
            hostname: "windows-20",
            port: 2222,
            algorithm: "ssh-ed25519",
            publicKeyWireData: wslKey.wireData
        )
        try await verifier.verify(
            hostname: "windows-20",
            port: 22,
            algorithm: "ssh-ed25519",
            publicKeyWireData: winKey.wireData
        )
        try await verifier.verify(
            hostname: "::1",
            port: 22,
            algorithm: "ssh-ed25519",
            publicKeyWireData: ipv6Key.wireData
        )

        XCTAssertEqual(KeychainKnownHostsStore.accountKey(hostname: "::1", port: 22), "[::1]:22")
        XCTAssertEqual(
            try knownHostsStore.loadHostKey(hostname: "windows-20", port: 2222)?.publicKeyWireData,
            wslKey.wireData
        )
        XCTAssertEqual(
            try knownHostsStore.loadHostKey(hostname: "windows-20", port: 22)?.publicKeyWireData,
            winKey.wireData
        )
        XCTAssertEqual(
            try knownHostsStore.loadHostKey(hostname: "[::1]", port: 22)?.publicKeyWireData,
            ipv6Key.wireData
        )
    }

    func testCancelledVerificationNeverPersistsUnknownOrMismatchedHostKey() async throws {
        let knownHostsStore = makeStore()
        let firstKey = makeHostKeyWireBlob()
        let secondKey = makeHostKeyWireBlob()

        let unknownGate = HostKeyPromptTestGate()
        let unknownVerifier = TOFUHostKeyVerifier(store: knownHostsStore) { _ in
            await unknownGate.awaitDecision()
        }
        let unknownTask = Task {
            try await unknownVerifier.verify(
                hostname: "windows-20",
                port: 2222,
                algorithm: "ssh-ed25519",
                publicKeyWireData: firstKey.wireData
            )
        }
        await unknownGate.waitUntilPromptStarted()
        unknownTask.cancel()
        unknownGate.resolve(.trustAndSave)

        do {
            try await unknownTask.value
            XCTFail("Expected CancellationError for cancelled unknown-host verification")
        } catch is CancellationError {
        }
        XCTAssertNil(try knownHostsStore.loadHostKey(hostname: "windows-20", port: 2222))

        let trustOnce = TOFUHostKeyVerifier(store: knownHostsStore) { _ in .trustAndSave }
        try await trustOnce.verify(
            hostname: "windows-20",
            port: 2222,
            algorithm: "ssh-ed25519",
            publicKeyWireData: firstKey.wireData
        )

        let mismatchGate = HostKeyPromptTestGate()
        let mismatchVerifier = TOFUHostKeyVerifier(store: knownHostsStore) { _ in
            await mismatchGate.awaitDecision()
        }
        let mismatchTask = Task {
            try await mismatchVerifier.verify(
                hostname: "windows-20",
                port: 2222,
                algorithm: "ssh-ed25519",
                publicKeyWireData: secondKey.wireData
            )
        }
        await mismatchGate.waitUntilPromptStarted()
        mismatchTask.cancel()
        mismatchGate.resolve(.trustAndSave)

        do {
            try await mismatchTask.value
            XCTFail("Expected CancellationError for cancelled mismatch verification")
        } catch is CancellationError {
        }
        let stillPinned = try XCTUnwrap(knownHostsStore.loadHostKey(hostname: "windows-20", port: 2222))
        XCTAssertEqual(stillPinned.publicKeyWireData, firstKey.wireData)
    }

    func testHostKeyValidationTokenSupportsRekeyAndScopedInvocationClear() async throws {
        let token = HostKeyValidationCancellationToken()

        let firstCancelled = OSAllocatedUnfairLock(initialState: false)
        let firstID = try XCTUnwrap(token.begin {
            firstCancelled.withLock { $0 = true }
        })
        let firstTask = Task<Void, Never> {}
        token.attach(task: firstTask, for: firstID)
        token.clear(invocationID: firstID)
        XCTAssertFalse(firstCancelled.withLock { $0 })

        let rekeyCancelled = OSAllocatedUnfairLock(initialState: false)
        let rekeyID = try XCTUnwrap(token.begin {
            rekeyCancelled.withLock { $0 = true }
        })
        let rekeyTask = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(10))
        }
        token.attach(task: rekeyTask, for: rekeyID)

        token.clear(invocationID: firstID)

        token.cancel()
        XCTAssertTrue(rekeyCancelled.withLock { $0 })
        XCTAssertTrue(rekeyTask.isCancelled)

        let postCancelID = token.begin {}
        XCTAssertNil(postCancelID)
    }
}
