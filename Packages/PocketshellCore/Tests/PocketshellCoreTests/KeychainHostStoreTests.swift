import CryptoKit
import Foundation
import PocketshellCore
import XCTest

final class KeychainHostStoreTests: XCTestCase {
    private var backend: InMemoryKeychainBackend!
    private var store: KeychainHostStore!

    override func setUp() {
        super.setUp()
        backend = InMemoryKeychainBackend()
        store = KeychainHostStore(backend: backend)
    }

    func testHostProfileCRUDPersistence() throws {
        XCTAssertTrue(try store.loadHosts().isEmpty)

        var host = HostProfile(
            name: "dev-box",
            hostname: "dev-box.ts.net",
            port: 2222,
            username: "alice",
            authMethod: .password(secretID: "dev-pass"),
            startupCommand: "tmux attach || tmux",
            remoteUploadDirectory: "/home/alice/.term-uploads"
        )
        try store.saveHost(host)

        let loaded = try store.loadHosts()
        XCTAssertEqual(loaded, [host])

        host.port = 2200
        host.startupCommand = "fm"
        try store.saveHost(host)

        let updated = try store.loadHosts()
        XCTAssertEqual(updated.count, 1)
        XCTAssertEqual(updated.first?.port, 2200)
        XCTAssertEqual(updated.first?.startupCommand, "fm")

        try store.deleteHost(id: host.id)
        XCTAssertTrue(try store.loadHosts().isEmpty)

        XCTAssertThrowsError(try store.deleteHost(id: host.id)) { error in
            XCTAssertEqual(error as? HostStoreError, .hostNotFound(host.id))
        }
    }

    func testPasswordStorageLifecycle() throws {
        XCTAssertNil(try store.loadPassword(secretID: "pw-1"))

        try store.savePassword("s3cr3t!", secretID: "pw-1")
        XCTAssertEqual(try store.loadPassword(secretID: "pw-1"), "s3cr3t!")

        try store.deletePassword(secretID: "pw-1")
        XCTAssertNil(try store.loadPassword(secretID: "pw-1"))
    }

    func testEd25519KeypairGenerationAndOpenSSHWireFormat() throws {
        let pair = try store.generateEd25519KeyPair(keyID: "k-ed25519", comment: "pocketshell")

        XCTAssertEqual(pair.keyID, "k-ed25519")
        XCTAssertTrue(pair.openSSHPublicKey.hasPrefix("ssh-ed25519 "))
        XCTAssertTrue(pair.openSSHPublicKey.hasSuffix(" pocketshell"))
        XCTAssertTrue(pair.fingerprintSHA256.hasPrefix("SHA256:"))

        // Verify exact RFC 8709 OpenSSH wire format:
        // uint32(11) || "ssh-ed25519" || uint32(32) || <32-byte raw public key>
        let parts = pair.openSSHPublicKey.split(separator: " ")
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts[0], "ssh-ed25519")
        XCTAssertEqual(parts[2], "pocketshell")

        let wireBlob = try XCTUnwrap(Data(base64Encoded: String(parts[1])))
        XCTAssertEqual(wireBlob.count, 4 + 11 + 4 + 32)

        let algLen = wireBlob[0..<4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        XCTAssertEqual(algLen, 11)
        let algName = String(data: wireBlob[4..<15], encoding: .utf8)
        XCTAssertEqual(algName, "ssh-ed25519")

        let keyLen = wireBlob[15..<19].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        XCTAssertEqual(keyLen, 32)
        let wirePubKey = Data(wireBlob[19..<51])

        // Reconstruct private key from Keychain and verify its public key matches the wire blob
        let storedPrivateRaw = try XCTUnwrap(store.loadPrivateKeyMaterial(keyID: "k-ed25519"))
        XCTAssertEqual(storedPrivateRaw.count, 32)
        let reconstructed = try Curve25519.Signing.PrivateKey(rawRepresentation: storedPrivateRaw)
        XCTAssertEqual(reconstructed.publicKey.rawRepresentation, wirePubKey)

        // Verify public key is persisted for 1-tap copy
        XCTAssertEqual(try store.loadOpenSSHPublicKey(keyID: "k-ed25519"), pair.openSSHPublicKey)
    }

    func testImportOpenSSHAndPEMPrivateKeys() throws {
        // 1. Valid unencrypted OpenSSH Ed25519 private key
        let openSSHEd25519 = """
        -----BEGIN OPENSSH PRIVATE KEY-----
        b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
        QyNTUxOQAAACCUyt900D1i2/S69QmQiIwvYayx4Jr/666F1u7aJCyAyAAAAJB0ywhAdMsI
        QAAAAAtzc2gtZWQyNTUxOQAAACCUyt900D1i2/S69QmQiIwvYayx4Jr/666F1u7aJCyAyA
        AAAECapB+VUTcuar7jVPfBgleHuadfu/+7P07PSPeqz+P1yJTK33TQPWLb9Lr1CZCIjC9h
        rLHgmv/rroXW7tokLIDIAAAAC3lvdUBleGFtcGxlAQI=
        -----END OPENSSH PRIVATE KEY-----
        """

        let importedOpenSSH = try store.importPrivateKey(openSSHEd25519, keyID: "imported-openssh")
        XCTAssertEqual(importedOpenSSH.format, .openSSHEd25519)
        XCTAssertNotNil(try store.loadPrivateKeyMaterial(keyID: "imported-openssh"))
        let derivedPublic = try XCTUnwrap(store.loadOpenSSHPublicKey(keyID: "imported-openssh"))
        XCTAssertTrue(derivedPublic.hasPrefix("ssh-ed25519 "))

        // 2. Valid PEM ECDSA private key generated via CryptoKit
        let p256PEM = P256.Signing.PrivateKey().pemRepresentation
        let importedPEM = try store.importPrivateKey(p256PEM, keyID: "imported-pem-p256")
        XCTAssertEqual(importedPEM.format, .pemECDSA)
        XCTAssertNotNil(try store.loadPrivateKeyMaterial(keyID: "imported-pem-p256"))

        // 3. Invalid private keys are rejected
        XCTAssertThrowsError(try store.importPrivateKey("not-a-valid-key", keyID: "bad-1")) { error in
            guard case HostStoreError.invalidPrivateKey = error else {
                XCTFail("Expected invalidPrivateKey error, got \(error)")
                return
            }
        }
        XCTAssertThrowsError(try store.importPrivateKey("", keyID: "bad-2"))
    }

    func testImportPKCS8Ed25519V1AndV2PrivateKeys() throws {
        let key = Curve25519.Signing.PrivateKey()
        let seed = Array(key.rawRepresentation)
        let pub = Array(key.publicKey.rawRepresentation)
        let expectedPublic = OpenSSHPublicKeyFormatter.formatEd25519(
            publicKeyRawRepresentation: key.publicKey.rawRepresentation
        )

        // RFC 8410 PKCS#8 v1 Ed25519 DER: 30 2e 02 01 00 30 05 06 03 2b 65 70 04 22 04 20 <seed>
        let v1DER: [UInt8] = [
            0x30, 0x2E,
            0x02, 0x01, 0x00,
            0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70,
            0x04, 0x22, 0x04, 0x20
        ] + seed
        let v1PEM = "-----BEGIN PRIVATE KEY-----\n\(Data(v1DER).base64EncodedString())\n-----END PRIVATE KEY-----"

        let importedV1 = try store.importPrivateKey(v1PEM, keyID: "ed-pkcs8-v1")
        XCTAssertEqual(importedV1.format, .pemPKCS8Ed25519)
        XCTAssertEqual(try store.loadOpenSSHPublicKey(keyID: "ed-pkcs8-v1"), expectedPublic)

        // RFC 8410 Section 10.3 PKCS#8 v2 with implicit [1] publicKey (81 21 00 <pubkey>)
        let v2ImplicitDER: [UInt8] = [
            0x30, 0x51,
            0x02, 0x01, 0x01,
            0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70,
            0x04, 0x22, 0x04, 0x20
        ] + seed + [0x81, 0x21, 0x00] + pub
        let v2ImplicitPEM = "-----BEGIN PRIVATE KEY-----\n\(Data(v2ImplicitDER).base64EncodedString())\n-----END PRIVATE KEY-----"

        let importedV2Implicit = try store.importPrivateKey(v2ImplicitPEM, keyID: "ed-pkcs8-v2-implicit")
        XCTAssertEqual(importedV2Implicit.format, .pemPKCS8Ed25519)
        XCTAssertEqual(try store.loadOpenSSHPublicKey(keyID: "ed-pkcs8-v2-implicit"), expectedPublic)

        // RFC 5958 PKCS#8 v2 with constructed [1] BIT STRING publicKey (a1 23 03 21 00 <pubkey>)
        let v2ConstructedDER: [UInt8] = [
            0x30, 0x53,
            0x02, 0x01, 0x01,
            0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70,
            0x04, 0x22, 0x04, 0x20
        ] + seed + [0xA1, 0x23, 0x03, 0x21, 0x00] + pub
        let v2ConstructedPEM = "-----BEGIN PRIVATE KEY-----\n\(Data(v2ConstructedDER).base64EncodedString())\n-----END PRIVATE KEY-----"

        let importedV2Constructed = try store.importPrivateKey(v2ConstructedPEM, keyID: "ed-pkcs8-v2-constructed")
        XCTAssertEqual(importedV2Constructed.format, .pemPKCS8Ed25519)
        XCTAssertEqual(try store.loadOpenSSHPublicKey(keyID: "ed-pkcs8-v2-constructed"), expectedPublic)
    }

    func testUnsupportedOpenSSHECDSAAndPKCS1RSAPEMRejectedAtImport() throws {
        // Synthetic PKCS#1 RSA PEM header with valid DER SEQUENCE prefix
        let fakeRSADER = Data([0x30, 0x22] + Array(repeating: UInt8(0x01), count: 34))
        let pkcs1RSAPEM = "-----BEGIN RSA PRIVATE KEY-----\n\(fakeRSADER.base64EncodedString())\n-----END RSA PRIVATE KEY-----"

        XCTAssertThrowsError(try store.importPrivateKey(pkcs1RSAPEM, keyID: "unsupported-rsa")) { error in
            guard case HostStoreError.invalidPrivateKey = error else {
                XCTFail("Expected invalidPrivateKey for PKCS#1 RSA PEM, got \(error)")
                return
            }
        }
        XCTAssertNil(try store.loadPrivateKeyMaterial(keyID: "unsupported-rsa"))

        // Synthetic OpenSSH header declaring ecdsa-sha2-nistp256 key type
        var openSSHBlob = Data("openssh-key-v1\0".utf8)
        func appendString(_ s: String) {
            let bytes = Data(s.utf8)
            var len = UInt32(bytes.count).bigEndian
            withUnsafeBytes(of: &len) { openSSHBlob.append(contentsOf: $0) }
            openSSHBlob.append(bytes)
        }
        func appendUInt32(_ v: UInt32) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { openSSHBlob.append(contentsOf: $0) }
        }
        appendString("none")
        appendString("none")
        appendString("")
        appendUInt32(1)
        var pubKeyBlob = Data()
        let keyType = Data("ecdsa-sha2-nistp256".utf8)
        var keyTypeLen = UInt32(keyType.count).bigEndian
        withUnsafeBytes(of: &keyTypeLen) { pubKeyBlob.append(contentsOf: $0) }
        pubKeyBlob.append(keyType)
        appendUInt32(UInt32(pubKeyBlob.count))
        openSSHBlob.append(pubKeyBlob)

        let openSSHECDSA = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(openSSHBlob.base64EncodedString())\n-----END OPENSSH PRIVATE KEY-----"
        XCTAssertThrowsError(try store.importPrivateKey(openSSHECDSA, keyID: "unsupported-ecdsa")) { error in
            guard case HostStoreError.invalidPrivateKey = error else {
                XCTFail("Expected invalidPrivateKey for OpenSSH ECDSA, got \(error)")
                return
            }
        }
        XCTAssertNil(try store.loadPrivateKeyMaterial(keyID: "unsupported-ecdsa"))
    }

    func testOverwritingGeneratedEd25519WithNonEd25519DeletesStalePublicKey() throws {
        let generated = try store.generateEd25519KeyPair(keyID: "shared-key-id")
        XCTAssertEqual(try store.loadOpenSSHPublicKey(keyID: "shared-key-id"), generated.openSSHPublicKey)

        let p256PEM = P256.Signing.PrivateKey().pemRepresentation
        let imported = try store.importPrivateKey(p256PEM, keyID: "shared-key-id")
        XCTAssertEqual(imported.format, .pemECDSA)
        XCTAssertNil(try store.loadOpenSSHPublicKey(keyID: "shared-key-id"))
    }

    func testBuiltInHostPresetsAndIdempotentSeeding() throws {
        let wsl2 = HostProfile.windows20WSL2Preset()
        XCTAssertEqual(wsl2.hostname, "windows-20")
        XCTAssertEqual(wsl2.port, 2222)
        XCTAssertEqual(wsl2.username, "cisco")
        XCTAssertEqual(wsl2.startupCommand, "fm")
        XCTAssertEqual(wsl2.remoteUploadDirectory, "/home/cisco/.term-uploads")
        XCTAssertNil(wsl2.pathRewriteRule)

        let winSSH = HostProfile.windows20OpenSSHPreset()
        XCTAssertEqual(winSSH.hostname, "windows-20")
        XCTAssertEqual(winSSH.port, 22)
        XCTAssertEqual(winSSH.username, "HaMik")
        XCTAssertEqual(winSSH.remoteUploadDirectory, "C:/Users/HaMik/.term-uploads")
        XCTAssertEqual(
            winSSH.pathRewriteRule,
            PathRewriteRule(sftpPrefix: "C:/Users/HaMik/", ptyPrefix: "/mnt/c/Users/HaMik/")
        )

        let macbook = HostProfile.macbook20Preset()
        XCTAssertEqual(macbook.hostname, "macbook-20")
        XCTAssertEqual(macbook.port, 22)

        let seededFirst = try store.seedDefaultPresetsIfEmpty()
        XCTAssertEqual(seededFirst.count, 3)

        let seededSecond = try store.seedDefaultPresetsIfEmpty()
        XCTAssertEqual(seededSecond, seededFirst)
    }

    func testFontPreferencesClampingAndPersistence() throws {
        let suiteName = "pocketshell.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(TerminalFontPreferences.loadFontSize(from: defaults), TerminalFontPreferences.defaultFontSize)

        TerminalFontPreferences.saveFontSize(4.0, to: defaults)
        XCTAssertEqual(TerminalFontPreferences.loadFontSize(from: defaults), TerminalFontPreferences.minFontSize)

        TerminalFontPreferences.saveFontSize(99.0, to: defaults)
        XCTAssertEqual(TerminalFontPreferences.loadFontSize(from: defaults), TerminalFontPreferences.maxFontSize)

        TerminalFontPreferences.saveFontSize(16.5, to: defaults)
        XCTAssertEqual(TerminalFontPreferences.loadFontSize(from: defaults), 16.5)
    }
}
