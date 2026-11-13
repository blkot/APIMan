import AppKit
import CryptoKit
import Foundation
import SwiftUI

enum VaultState: Equatable {
    case loading
    case needsSetup          // no vault key in Keychain yet
    case unlocked
    case error(String)
}

/// A platform section in the grouped key list.
struct PlatformGroup: Identifiable {
    let platform: String
    let items: [VaultItem]
    var id: String { platform }
}

/// App-wide state: server settings, keychain-backed decryption, and the list
/// of decrypted items shown in the menu bar.
@MainActor
final class VaultModel: ObservableObject {
    @Published var state: VaultState = .loading
    @Published var items: [VaultItem] = []
    @Published var searchText = ""
    @Published var restoreClipboard = true
    @Published var copiedID: String? = nil
    /// Entries whose stored ciphertext can't be decrypted with the current
    /// vault key (wrong master password / key replaced).
    @Published private(set) var undecryptableCount = 0

    @Published var serverConfig: ServerConfig {
        didSet { persistServerConfig() }
    }

    /// Raw (still-encrypted) entries as returned by the server; kept in sync
    /// with `items` and used for backup export.
    private(set) var rawEntries: [KeyEntry] = []

    private let crypto = CryptoStore()
    private let defaults = UserDefaults.standard

    private enum DefaultsKey {
        static let baseURL = "server.baseURL"
        static let token = "server.token"
        static let restoreClipboard = "clipboard.restore"
    }

    init() {
        let storedURL = defaults.string(forKey: DefaultsKey.baseURL) ?? "http://127.0.0.1:8080"
        let storedToken = defaults.string(forKey: DefaultsKey.token) ?? ""
        serverConfig = ServerConfig(baseURL: storedURL, token: storedToken)
        restoreClipboard = defaults.object(forKey: DefaultsKey.restoreClipboard) as? Bool ?? true

        if crypto.loadVaultKey() == nil {
            state = .needsSetup
        } else {
            state = .unlocked
            Task { await refresh() }
        }
        AppLog.info("APIMan started: state=\(state), baseURL=\(storedURL), tokenSet=\(!storedToken.isEmpty)")
    }

    var filteredItems: [VaultItem] {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.platform.localizedCaseInsensitiveContains(q) ||
            $0.label.localizedCaseInsensitiveContains(q) ||
            $0.note.localizedCaseInsensitiveContains(q)
        }
    }

    /// Keys grouped by platform, groups sorted by name (case-insensitive).
    nonisolated static func groups(from items: [VaultItem]) -> [PlatformGroup] {
        Dictionary(grouping: items, by: \.platform)
            .map { group in
                PlatformGroup(
                    platform: group.key,
                    items: group.value.sorted { ($0.label, $0.id) < ($1.label, $1.id) })
            }
            .sorted { $0.platform.localizedCaseInsensitiveCompare($1.platform) == .orderedAscending }
    }

    /// Replaces the in-memory list from raw server entries (decrypting each).
    private func apply(entries: [KeyEntry], key: SymmetricKey) {
        rawEntries = entries
        var undecryptable = 0
        items = entries.map { entry in
            let plain = crypto.decrypt(entry.cipher, using: key)
            if plain == nil { undecryptable += 1 }
            return VaultItem(
                id: entry.id,
                platform: entry.platform,
                label: entry.label,
                note: entry.note,
                plaintext: plain)
        }
        undecryptableCount = undecryptable
        if undecryptable > 0 {
            AppLog.error("decryption failed for \(undecryptable)/\(entries.count) entries (wrong vault key or corrupt data)")
        }
    }

    // MARK: - Setup

    func setup(masterPassword: String) throws {
        _ = try crypto.createVaultKey(masterPassword: masterPassword)
        state = .unlocked
        AppLog.info("vault key created in Keychain")
        Task {
            // Best-effort: make this new vault available to other platforms.
            if !serverConfig.token.isEmpty {
                do {
                    try await enableSync(password: masterPassword)
                } catch {
                    AppLog.error("initial vault sync upload failed: \(error.localizedDescription)")
                }
            }
            await refresh()
        }
    }

    // MARK: - Cross-platform sync

    /// Wraps the current vault key with `password` and stores the envelope on
    /// the server, so Web/Windows clients can unlock with the same password.
    func enableSync(password: String) async throws {
        guard password.count >= 8 else { throw VaultError.passwordTooShort }
        guard let vaultKey = crypto.loadVaultKey() else {
            throw VaultError.keychainUnavailable(0)
        }
        let envelope = try crypto.exportVaultKey(vaultKey, password: password)
        let request = PutVaultMetaRequest(
            kdf: VaultKDF(
                algo: "PBKDF2-HMAC-SHA256",
                iterations: envelope.iterations,
                salt: envelope.salt.base64EncodedString()),
            wrappedKey: envelope.wrapped.base64EncodedString())
        _ = try await APIClient(config: serverConfig).putVaultMeta(request)
        AppLog.info("vault sync envelope uploaded to server")
    }

    /// Fetches the server-stored envelope and unlocks the vault with
    /// `password`, installing the recovered key in the Keychain.
    func unlockFromServer(password: String) async throws {
        guard password.count >= 8 else { throw VaultError.passwordTooShort }
        let api = APIClient(config: serverConfig)
        guard let meta = try await api.getVaultMeta() else {
            throw VaultError.syncNotConfigured
        }
        guard meta.kdf.algo == "PBKDF2-HMAC-SHA256",
              let salt = Data(base64Encoded: meta.kdf.salt),
              let wrapped = Data(base64Encoded: meta.wrappedKey) else {
            throw VaultError.backupCorrupted
        }
        let key = try crypto.unwrapExportVaultKey(
            ExportEnvelope(salt: salt, iterations: meta.kdf.iterations, wrapped: wrapped),
            password: password)
        try crypto.storeImportedKey(key)
        state = .unlocked
        AppLog.info("vault key restored from server sync envelope")
        await refresh()
    }

    // MARK: - Server

    func refresh() async {
        guard state != .needsSetup else { return }
        do {
            let entries = try await APIClient(config: serverConfig).listKeys()
            guard let key = crypto.loadVaultKey() else {
                state = .needsSetup
                return
            }
            apply(entries: entries, key: key)
            state = .unlocked
            AppLog.info("refresh ok: \(entries.count) entries")
        } catch {
            // Keep showing whatever we already have on a transient failure —
            // only go to the error screen when there is nothing to show.
            if items.isEmpty {
                state = .error("无法从服务器加载：\(error.localizedDescription)")
                AppLog.error("refresh failed (no cached data): \(error.localizedDescription)")
            } else {
                AppLog.error("refresh failed, keeping cached data: \(error.localizedDescription)")
            }
        }
    }

    /// Background re-sync after a successful write. Never flips the UI into
    /// the error state — a hiccup here must not make an edit look lost.
    private func refreshSilently() async {
        guard state != .needsSetup, let key = crypto.loadVaultKey() else { return }
        guard let entries = try? await APIClient(config: serverConfig).listKeys() else { return }
        apply(entries: entries, key: key)
    }

    func saveNew(platform: String, label: String, key: String, note: String) async throws {
        guard let vaultKey = crypto.loadVaultKey() else {
            throw VaultError.keychainUnavailable(0)
        }
        let cipher = try crypto.encrypt(key, using: vaultKey)
        let created = try await APIClient(config: serverConfig)
            .createKey(CreateKeyRequest(platform: platform, label: label, note: note, cipher: cipher))
        AppLog.info("created key: id=\(created.id) platform=\(created.platform)")
        // Apply locally right away so the GUI updates instantly.
        rawEntries.append(created)
        apply(entries: rawEntries, key: vaultKey)
        Task { await refreshSilently() }
    }

    func update(_ item: VaultItem, platform: String, label: String,
                key: String, note: String) async throws {
        guard let vaultKey = crypto.loadVaultKey() else {
            throw VaultError.keychainUnavailable(0)
        }
        let cipher = try crypto.encrypt(key, using: vaultKey)
        let updated = try await APIClient(config: serverConfig).updateKey(
            id: item.id,
            body: CreateKeyRequest(platform: platform, label: label, note: note, cipher: cipher))
        AppLog.info("updated key: id=\(updated.id) platform=\(updated.platform)")
        // Reflect the server's response immediately; no extra round trip needed
        // for the GUI to show the edited values.
        if let index = rawEntries.firstIndex(where: { $0.id == updated.id }) {
            rawEntries[index] = updated
        } else {
            rawEntries.append(updated)
        }
        apply(entries: rawEntries, key: vaultKey)
        Task { await refreshSilently() }
    }

    func delete(_ item: VaultItem) async {
        do {
            try await APIClient(config: serverConfig).deleteKey(id: item.id)
            AppLog.info("deleted key: id=\(item.id) platform=\(item.platform)")
            rawEntries.removeAll { $0.id == item.id }
            if let vaultKey = crypto.loadVaultKey() {
                apply(entries: rawEntries, key: vaultKey)
            }
            Task { await refreshSilently() }
        } catch {
            // Keep the list as-is; the row stays so the user can retry.
            AppLog.error("delete failed: id=\(item.id) \(error.localizedDescription)")
        }
    }

    /// Removes every entry that can't be decrypted with the current vault key
    /// (they are unreadable anyway). Returns how many were deleted.
    @discardableResult
    func deleteUndecryptable() async -> Int {
        let doomed = items.filter { $0.plaintext == nil }
        var deleted = 0
        for item in doomed {
            do {
                try await APIClient(config: serverConfig).deleteKey(id: item.id)
                deleted += 1
            } catch {
                AppLog.error("delete undecryptable failed: id=\(item.id) \(error.localizedDescription)")
            }
        }
        if deleted > 0 {
            let doomedIDs = Set(doomed.map(\.id))
            rawEntries.removeAll { doomedIDs.contains($0.id) }
            if let vaultKey = crypto.loadVaultKey() {
                apply(entries: rawEntries, key: vaultKey)
            }
            Task { await refreshSilently() }
            AppLog.info("deleted \(deleted) undecryptable entries")
        }
        return deleted
    }

    // MARK: - Copy

    func copy(_ item: VaultItem) {
        guard let plain = item.plaintext else { return }
        let pasteboard = NSPasteboard.general
        let previous = pasteboard.string(forType: .string)

        pasteboard.clearContents()
        pasteboard.setString(plain, forType: .string)
        copiedID = item.id
        AppLog.info("copied key: id=\(item.id) platform=\(item.platform)")
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedID == item.id { copiedID = nil }
        }

        if restoreClipboard {
            Task {
                try? await Task.sleep(nanoseconds: 20_000_000_000) // 20s
                // Only restore if the user hasn't copied something else since.
                if NSPasteboard.general.string(forType: .string) == plain {
                    pasteboard.clearContents()
                    if let previous {
                        pasteboard.setString(previous, forType: .string)
                    }
                }
            }
        }
    }

    static func masked(_ plain: String?) -> String {
        guard let plain, !plain.isEmpty else { return "无法解密" }
        if plain.count <= 8 { return "••••••••" }
        let head = String(plain.prefix(4))
        let tail = String(plain.suffix(4))
        return "\(head)…\(tail)"
    }

    // MARK: - Backup export / import

    struct BackupDocument: Codable {
        let app: String
        let version: Int
        let exportedAt: Date
        let kdf: KDF
        let wrappedVaultKey: String
        let entries: [KeyEntry]

        struct KDF: Codable {
            let algo: String
            let iterations: Int
            let salt: String
        }
    }

    /// Builds a password-protected backup: the vault key is wrapped with a
    /// PBKDF2-derived key, and all raw entries travel alongside it. The
    /// ciphertexts are already encrypted under the vault key.
    func buildExport(password: String) throws -> Data {
        guard let vaultKey = crypto.loadVaultKey() else {
            throw VaultError.keychainUnavailable(0)
        }
        let envelope = try crypto.exportVaultKey(vaultKey, password: password)
        let document = BackupDocument(
            app: "APIMan",
            version: 1,
            exportedAt: Date(),
            kdf: .init(
                algo: "PBKDF2-HMAC-SHA256",
                iterations: envelope.iterations,
                salt: envelope.salt.base64EncodedString()),
            wrappedVaultKey: envelope.wrapped.base64EncodedString(),
            entries: rawEntries)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        AppLog.info("backup exported: \(document.entries.count) entries")
        return data
    }

    /// Restores a backup on (typically) another device: recovers and installs
    /// the vault key, then uploads any entries that are missing from the
    /// server. Returns the number of entries imported.
    @discardableResult
    func importBackup(data: Data, password: String) async throws -> Int {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document: BackupDocument
        let vaultKey: SymmetricKey
        do {
            document = try decoder.decode(BackupDocument.self, from: data)
            guard let salt = Data(base64Encoded: document.kdf.salt),
                  let wrapped = Data(base64Encoded: document.wrappedVaultKey),
                  document.kdf.algo == "PBKDF2-HMAC-SHA256" else {
                throw VaultError.backupCorrupted
            }
            vaultKey = try crypto.unwrapExportVaultKey(
                ExportEnvelope(salt: salt, iterations: document.kdf.iterations, wrapped: wrapped),
                password: password)
            try crypto.storeImportedKey(vaultKey)
        } catch {
            AppLog.error("backup import failed (unlock step): \(error.localizedDescription)")
            throw error
        }

        let api = APIClient(config: serverConfig)
        do {
            let existing = try await api.listKeys()
            let existingIDs = Set(existing.map(\.id))
            var imported = 0
            for entry in document.entries where !existingIDs.contains(entry.id) {
                _ = try await api.createKey(CreateKeyRequest(
                    id: entry.id, platform: entry.platform,
                    label: entry.label, note: entry.note, cipher: entry.cipher))
                imported += 1
            }
            state = .unlocked
            await refresh()
            AppLog.info("backup imported: \(imported) new entries (of \(document.entries.count))")
            return imported
        } catch {
            // The key is installed locally — report upload issues clearly.
            AppLog.error("backup import failed after installing key: \(error.localizedDescription)")
            state = .error("备份已恢复本地密钥，但上传条目失败：\(error.localizedDescription)")
            throw error
        }
    }

    // MARK: - Settings persistence

    private func persistServerConfig() {
        defaults.set(serverConfig.baseURL, forKey: DefaultsKey.baseURL)
        defaults.set(serverConfig.token, forKey: DefaultsKey.token)
        AppLog.info("server config saved: base=\(serverConfig.baseURL) tokenSet=\(!serverConfig.token.isEmpty)")
    }

    func persistClipboardPreference() {
        defaults.set(restoreClipboard, forKey: DefaultsKey.restoreClipboard)
    }
}
