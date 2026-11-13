import CryptoKit
import Foundation
import Security

enum VaultError: Error, LocalizedError {
    case passwordEmpty
    case passwordTooShort
    case keychainUnavailable(OSStatus)
    case encryptionFailed
    case backupCorrupted
    case syncNotConfigured

    var errorDescription: String? {
        switch self {
        case .passwordEmpty:
            return "主密码不能为空"
        case .passwordTooShort:
            return "密码至少 8 位"
        case .keychainUnavailable(let status):
            return "系统钥匙串不可用 (\(status))"
        case .encryptionFailed:
            return "加密失败"
        case .backupCorrupted:
            return "备份文件损坏，或密码不正确"
        case .syncNotConfigured:
            return "服务器尚未启用跨平台同步，请先在一台已解锁的客户端启用"
        }
    }
}

/// Result of wrapping the vault key with a backup password, to be embedded
/// in an exported backup document.
struct ExportEnvelope {
    let salt: Data
    let iterations: Int
    let wrapped: Data
}

/// Client-side E2E crypto.
///
/// Every stored API key is AES-256-GCM encrypted with a single 256-bit vault
/// key. That vault key is derived from the user's master password with
/// PBKDF2-HMAC-SHA256 and stored in the macOS Keychain, so the menu bar can
/// unlock without re-typing the password while the server never holds any key
/// material.
final class CryptoStore {
    private let service = "com.wangshenhao.APIMan"
    private let account = "vault-key"

    /// PBKDF2 iteration count (OWASP 2023 recommendation for SHA-256).
    private let iterations = 210_000
    private let saltDefaultsKey = "vault.salt"

    /// The vault key stored in the Keychain, if one exists.
    func loadVaultKey() -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 32 else {
            return nil
        }
        return SymmetricKey(data: data)
    }

    /// First-run setup: derive a vault key from the master password and persist
    /// it (plus the random salt) so the app auto-unlocks on later launches.
    func createVaultKey(masterPassword: String) throws -> SymmetricKey {
        guard !masterPassword.isEmpty else { throw VaultError.passwordEmpty }
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        UserDefaults.standard.set(salt.base64EncodedString(), forKey: saltDefaultsKey)
        let derived = pbkdf2SHA256(password: masterPassword, salt: salt,
                                   iterations: iterations, keyCount: 32)
        try store(key: derived)
        return SymmetricKey(data: derived)
    }

    func encrypt(_ plaintext: String, using key: SymmetricKey) throws -> String {
        do {
            let box = try AES.GCM.seal(Data(plaintext.utf8), using: key)
            guard let combined = box.combined else { throw VaultError.encryptionFailed }
            return combined.base64EncodedString()
        } catch {
            throw VaultError.encryptionFailed
        }
    }

    /// Returns nil if the blob is malformed or was encrypted with another key.
    func decrypt(_ cipher: String, using key: SymmetricKey) -> String? {
        guard let data = Data(base64Encoded: cipher) else { return nil }
        guard let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key) else {
            return nil
        }
        return String(data: plain, encoding: .utf8)
    }

    // MARK: - Keychain

    private func store(key: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: key,
            // Survives reboot, read only after first unlock (not at boot).
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        SecItemDelete(query as CFDictionary) // replace any stale item
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw VaultError.keychainUnavailable(status)
        }
    }

    /// Replaces the vault key in the Keychain (used by backup import).
    func storeImportedKey(_ key: SymmetricKey) throws {
        try store(key: key.withUnsafeBytes { Data($0) })
    }

    // MARK: - Backup export / import

    /// Wraps the vault key so it can travel in an exported backup: a fresh
    /// random salt is mixed with the backup password via PBKDF2, and the key
    /// bytes are sealed with AES-GCM under that derived key.
    func exportVaultKey(_ key: SymmetricKey, password: String) throws -> ExportEnvelope {
        guard !password.isEmpty else { throw VaultError.passwordEmpty }
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        let exportKey = pbkdf2SHA256(password: password, salt: salt,
                                     iterations: iterations, keyCount: 32)
        let keyData = key.withUnsafeBytes { Data($0) }
        let box = try AES.GCM.seal(keyData, using: SymmetricKey(data: exportKey))
        guard let combined = box.combined else { throw VaultError.encryptionFailed }
        return ExportEnvelope(salt: salt, iterations: iterations, wrapped: combined)
    }

    /// Recovers the vault key from a backup envelope using the backup password.
    /// Throws .backupCorrupted on a wrong password or tampered data.
    func unwrapExportVaultKey(_ envelope: ExportEnvelope, password: String) throws -> SymmetricKey {
        let exportKey = pbkdf2SHA256(password: password, salt: envelope.salt,
                                     iterations: envelope.iterations, keyCount: 32)
        guard let box = try? AES.GCM.SealedBox(combined: envelope.wrapped),
              let data = try? AES.GCM.open(box, using: SymmetricKey(data: exportKey)),
              data.count == 32 else {
            throw VaultError.backupCorrupted
        }
        return SymmetricKey(data: data)
    }

    // MARK: - KDF

    /// PBKDF2-HMAC-SHA256 (RFC 2898) implemented with Apple CryptoKit, so the
    /// package needs no CommonCrypto shim or third-party dependency.
    func pbkdf2SHA256(password: String, salt: Data,
                      iterations: Int, keyCount: Int) -> Data {
        let key = SymmetricKey(data: Data(password.utf8))
        func hmac(_ data: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: data, using: key))
        }

        var output = Data()
        output.reserveCapacity(keyCount)
        var block: UInt32 = 1
        while output.count < keyCount {
            // U1 = PRF(password, salt || INT_32_BE(block))
            var input = salt
            withUnsafeBytes(of: block.bigEndian) { input.append(contentsOf: $0) }

            var u = hmac(input)
            var t = u
            for _ in 1..<iterations {
                u = hmac(u)
                for i in t.indices { t[i] ^= u[i] }
            }
            output.append(t)
            block += 1
        }
        return output.prefix(keyCount)
    }
}
