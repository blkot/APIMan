import CryptoKit
import APIManCore
import Foundation
@preconcurrency import LocalAuthentication
import Security

enum VaultError: Error, LocalizedError {
    case passwordEmpty
    case passwordTooShort
    case keychainUnavailable(OSStatus)
    case encryptionFailed
    case backupCorrupted
    case syncNotConfigured
    case issuerNotReleasable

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
        case .issuerNotReleasable:
            return "该条目是供应商管理凭据，禁止通过 Broker、Profile 或 exec 释放"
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
    private let service = "com.wangshenhao.APIMan" + AppEnvironment.keychainServiceSuffix
    private let account = "vault-key"
    private let protectedService = "com.wangshenhao.APIMan.broker" + AppEnvironment.keychainServiceSuffix
    private let protectedAccount = "vault-key-user-presence"
    private let protectWithUserPresence: Bool

    /// PBKDF2 iteration count (OWASP 2023 recommendation for SHA-256).
    private let iterations = 210_000
    private let saltDefaultsKey = "vault.salt"

    init(protectWithUserPresence: Bool = true) {
        self.protectWithUserPresence = protectWithUserPresence
    }

    /// Non-interactive existence check used at app startup. Reading the data
    /// of a user-presence-protected item would prompt, so only attributes are
    /// queried here.
    func hasVaultKey() -> Bool {
        if protectedItemExists() || legacyItemExists() { return true }
        return false
    }

    /// Reads the vault key. When user-presence protection is enabled, the
    /// Keychain itself enforces Touch ID / macOS password before returning
    /// the key bytes. Callers should pass an already-authenticated LAContext
    /// when they have just shown an authentication prompt for this request.
    func loadVaultKey(reason: String = "解锁 APIMan 保险箱",
                      context: LAContext? = nil) -> SymmetricKey? {
        if let data = readProtectedKey(reason: reason, context: context) {
            return SymmetricKey(data: data)
        }
        if protectWithUserPresence, let legacy = readLegacyKey() {
            // One-time migration for personas created before user-presence
            // protection existed. The protected item is written first; the
            // legacy item is removed only after that succeeds.
            if (try? store(key: legacy)) != nil {
                deleteLegacyItem()
            }
            return SymmetricKey(data: legacy)
        }
        return readLegacyKey().map(SymmetricKey.init(data:))
    }

    private func protectedItemExists() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: protectedService,
            kSecAttrAccount as String: protectedAccount,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    private func legacyItemExists() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    private func readProtectedKey(reason: String, context: LAContext?) -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: protectedService,
            kSecAttrAccount as String: protectedAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        let authContext = context ?? LAContext()
        authContext.localizedReason = reason
        query[kSecUseAuthenticationContext as String] = authContext
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 32 else {
            return nil
        }
        return data
    }

    private func readLegacyKey() -> Data? {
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
        return data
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
        let protectedQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: protectedService,
            kSecAttrAccount as String: protectedAccount,
        ]
        SecItemDelete(protectedQuery as CFDictionary)

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: protectedService,
            kSecAttrAccount as String: protectedAccount,
            kSecValueData as String: key,
        ]
        if protectWithUserPresence {
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                .userPresence,
                &error) else {
                throw VaultError.keychainUnavailable(errSecAuthFailed)
            }
            query[kSecAttrAccessControl as String] = access
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        }
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecSuccess {
            deleteLegacyItem()
            return
        }

        // Ad-hoc and unsigned local builds do not have the entitlement required
        // for SecAccessControl items. Keep the app usable in that case, but fall
        // back to a normal Keychain item. The app still requires LAContext before
        // every sensitive key access; only the Keychain-level defense-in-depth
        // is unavailable until the app is signed with a provisioning identity.
        if protectWithUserPresence && status == errSecMissingEntitlement {
            NSLog("APIMan: SecAccessControl unavailable (errSecMissingEntitlement); using ad-hoc Keychain fallback")
            var fallback = query
            fallback.removeValue(forKey: kSecAttrAccessControl as String)
            fallback[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemDelete(protectedQuery as CFDictionary)
            let fallbackStatus = SecItemAdd(fallback as CFDictionary, nil)
            guard fallbackStatus == errSecSuccess else {
                throw VaultError.keychainUnavailable(fallbackStatus)
            }
            deleteLegacyItem()
            return
        }

        // If a protected item cannot be created and fallback does not apply,
        // report the original status.
        guard !protectWithUserPresence else {
            throw VaultError.keychainUnavailable(status)
        }
        let fallback: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        SecItemDelete(fallback as CFDictionary)
        let fallbackStatus = SecItemAdd(fallback as CFDictionary, nil)
        guard fallbackStatus == errSecSuccess else {
            throw VaultError.keychainUnavailable(fallbackStatus)
        }
    }

    private func deleteLegacyItem() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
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
