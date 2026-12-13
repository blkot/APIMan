import CryptoKit
import XCTest
@testable import APIMan

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

final class CryptoStoreTests: XCTestCase {

    // PBKDF2-HMAC-SHA256 reference values generated with an independent
    // implementation (Python hashlib), not derived from this code.
    func testPBKDF2Vectors() {
        let store = CryptoStore()

        XCTAssertEqual(
            store.pbkdf2SHA256(password: "password", salt: Data("salt".utf8),
                               iterations: 1, keyCount: 32).hexString,
            "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")

        XCTAssertEqual(
            store.pbkdf2SHA256(password: "password", salt: Data("salt".utf8),
                               iterations: 210_000, keyCount: 32).hexString,
            "9d5f68774306eaee6c79c5b4d3a263907f81c55d4daa1c50585e1e849065e090")

        XCTAssertEqual(
            store.pbkdf2SHA256(password: "passwd", salt: Data("salt".utf8),
                               iterations: 2, keyCount: 42).hexString,
            "2d412f896e76685e30df569f0a740634e31f031f749d607d9e44210bffb91a6ab670f500c78862001959")
    }

    func testEncryptDecryptRoundtrip() throws {
        let store = CryptoStore()
        let key = SymmetricKey(size: .bits256)
        let plaintext = "sk-proj-abc123-secret-key-xyz"

        let cipher = try store.encrypt(plaintext, using: key)
        XCTAssertFalse(cipher.isEmpty)
        XCTAssertFalse(cipher.contains(plaintext))

        XCTAssertEqual(store.decrypt(cipher, using: key), plaintext)
    }

    // Each encryption must use a fresh nonce -> unique ciphertext.
    func testEncryptionIsNonDeterministic() throws {
        let store = CryptoStore()
        let key = SymmetricKey(size: .bits256)
        let a = try store.encrypt("same-plaintext", using: key)
        let b = try store.encrypt("same-plaintext", using: key)
        XCTAssertNotEqual(a, b)
    }

    func testDecryptWithWrongKeyReturnsNil() throws {
        let store = CryptoStore()
        let keyA = SymmetricKey(size: .bits256)
        let keyB = SymmetricKey(size: .bits256)
        let cipher = try store.encrypt("top-secret", using: keyA)
        XCTAssertNil(store.decrypt(cipher, using: keyB))
        XCTAssertNil(store.decrypt("not-base64!!!", using: keyA))
    }

    func testVaultKeyKeychainRoundtrip() throws {
        // Tests run without a GUI session, so use the legacy non-interactive
        // Keychain mode. Production uses user-presence-protected storage.
        let store = CryptoStore(protectWithUserPresence: false)
        let created: SymmetricKey
        do {
            created = try store.createVaultKey(masterPassword: "correct-horse-battery-staple")
        } catch VaultError.keychainUnavailable {
            throw XCTSkip("Keychain unavailable in this environment")
        }
        XCTAssertEqual(created.bitCount, 256)
        guard let loaded = store.loadVaultKey() else {
            return XCTFail("expected vault key to be readable back from Keychain")
        }
        XCTAssertEqual(loaded, created)
        // Loading without setup still works (persisted in Keychain).
        XCTAssertNotNil(store.loadVaultKey())
    }

    func testGroupingByPlatform() {
        let items = [
            VaultItem(id: "2", platform: "OpenAI", label: "prod", note: "", plaintext: "b"),
            VaultItem(id: "1", platform: "Anthropic", label: "", note: "", plaintext: "a"),
            VaultItem(id: "3", platform: "OpenAI", label: "dev", note: "", plaintext: "c"),
        ]
        let groups = VaultModel.groups(from: items)
        XCTAssertEqual(groups.map(\.platform), ["Anthropic", "OpenAI"])
        XCTAssertEqual(groups[1].items.count, 2)
        // Deterministic order inside a group.
        XCTAssertEqual(groups[1].items.map(\.id), ["3", "2"])
    }

    func testExportImportBackupRoundtrip() throws {
        let store = CryptoStore()
        let key = SymmetricKey(size: .bits256)

        // Empty password must be rejected.
        XCTAssertThrowsError(try store.exportVaultKey(key, password: ""))

        let envelope = try store.exportVaultKey(key, password: "correct-horse")
        XCTAssertEqual(envelope.wrapped.count, 12 + 32 + 16) // nonce + 32-byte key + 16-byte GCM tag

        let recovered = try store.unwrapExportVaultKey(envelope, password: "correct-horse")
        XCTAssertEqual(recovered, key)

        // Wrong password on unwrap -> .backupCorrupted.
        XCTAssertThrowsError(try store.unwrapExportVaultKey(envelope, password: "nope-nope")) { error in
            guard case VaultError.backupCorrupted = error else {
                return XCTFail("expected backupCorrupted, got \(error)")
            }
        }
    }

    func testVaultMetaDecoding() throws {
        let json = """
        {"kdf":{"algo":"PBKDF2-HMAC-SHA256","iterations":210000,"salt":"c2FsdA=="},"wrappedKey":"d3JhcHBlZA==","updatedAt":"2026-11-13T12:00:00Z"}
        """.data(using: .utf8)!

        let meta = try JSONDecoder.apiman().decode(VaultMeta.self, from: json)
        XCTAssertEqual(meta.kdf.algo, "PBKDF2-HMAC-SHA256")
        XCTAssertEqual(meta.kdf.iterations, 210_000)
        XCTAssertEqual(meta.kdf.salt, "c2FsdA==")
        XCTAssertEqual(meta.wrappedKey, "d3JhcHBlZA==")
        XCTAssertNotNil(meta.updatedAt)
    }
}
