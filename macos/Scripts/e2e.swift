// e2e.swift — end-to-end check of APIMan: encrypt locally, POST to a live
// server, fetch back, decrypt, delete.
//
// Build (from macos/):
//   xcrun swiftc Sources/APIMan/Models.swift Sources/APIMan/APIClient.swift \
//       Sources/APIMan/CryptoStore.swift Scripts/e2e.swift -o /tmp/apiman-e2e
// Run (with a server up):
//   /tmp/apiman-e2e http://127.0.0.1:8080 YOUR_API_TOKEN
import CryptoKit
import Foundation

@main
struct E2E {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else {
            print("usage: apiman-e2e <baseURL> <token>")
            exit(2)
        }
        let config = ServerConfig(baseURL: args[1], token: args[2])
        let crypto = CryptoStore()

        // 1. keychain vault key (password only used to derive it)
        let key = try crypto.createVaultKey(masterPassword: "e2e-integration-pass")
        print("vault key derived ok: \(key.bitCount) bits")

        // 2. encrypt + store
        let plaintext = "sk-e2e-\(UUID().uuidString)"
        let cipher = try crypto.encrypt(plaintext, using: key)
        let api = APIClient(config: config)
        let created = try await api.createKey(
            CreateKeyRequest(platform: "e2e-test", label: "smoke", cipher: cipher))
        print("created id=\(created.id)")

        // 3. list + decrypt
        let list = try await api.listKeys()
        guard let match = list.first(where: { $0.id == created.id }) else {
            print("FAIL: created key not in list"); exit(1)
        }
        guard let decrypted = crypto.decrypt(match.cipher, using: key) else {
            print("FAIL: could not decrypt stored entry"); exit(1)
        }
        guard decrypted == plaintext else {
            print("FAIL: roundtrip mismatch: \(decrypted)"); exit(1)
        }
        print("roundtrip ok: \(decrypted)")

        // 4. update (PUT) + re-decrypt
        let plain2 = "sk-e2e-updated-\(UUID().uuidString)"
        let cipher2 = try crypto.encrypt(plain2, using: key)
        let updated = try await api.updateKey(
            id: created.id,
            body: CreateKeyRequest(platform: "e2e-test", label: "renamed", note: "", cipher: cipher2))
        guard updated.id == created.id, updated.label == "renamed" else {
            print("FAIL: update did not apply: \(updated.id) \(updated.label)"); exit(1)
        }
        let list2 = try await api.listKeys()
        guard let match2 = list2.first(where: { $0.id == created.id }),
              let dec2 = crypto.decrypt(match2.cipher, using: key), dec2 == plain2 else {
            print("FAIL: updated value not decryptable"); exit(1)
        }
        print("update ok: \(dec2)")

        // 5. wrong key should fail to decrypt
        if crypto.decrypt(match.cipher, using: SymmetricKey(size: .bits256)) != nil {
            print("FAIL: wrong key decrypted, E2E broken"); exit(1)
        }
        print("wrong-key decryption rejected ok")

        // 6. delete + confirm gone
        try await api.deleteKey(id: created.id)
        let after = try await api.listKeys()
        if after.contains(where: { $0.id == created.id }) {
            print("FAIL: key not deleted"); exit(1)
        }
        print("delete ok — E2E PASSED")
        exit(0)
    }
}
