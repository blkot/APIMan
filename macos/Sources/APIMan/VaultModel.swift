import APIManCore
import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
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
    @Published private(set) var serverVersion: String?

    @Published var serverConfig: ServerConfig {
        didSet { persistServerConfig() }
    }

    /// Raw (still-encrypted) entries as returned by the server; kept in sync
    /// with `items` and used for backup export.
    private(set) var rawEntries: [KeyEntry] = []

    private let crypto = CryptoStore()
    private let serverCredentials = ServerCredentialStore()
    private let defaults = UserDefaults.standard
    private let permissions = PermissionStore()
    let issuedCredentials = IssuedCredentialStore()
    lazy var broker = BrokerService(provider: self, permissions: permissions)

    private enum DefaultsKey {
        static let baseURL = "server.baseURL"
        static let token = "server.token"
        static let restoreClipboard = "clipboard.restore"
    }

    init() {
        let storedURL = defaults.string(forKey: DefaultsKey.baseURL) ?? "http://127.0.0.1:8080"
        // Migrate the old UserDefaults token into Keychain once. Never leave
        // the server's all-powerful token in plaintext preferences.
        let legacyToken = defaults.string(forKey: DefaultsKey.token) ?? ""
        var tokenFromKeychain = serverCredentials.loadToken()
        if tokenFromKeychain == nil, !legacyToken.isEmpty {
            do {
                try serverCredentials.saveToken(legacyToken)
                tokenFromKeychain = legacyToken
                // Only remove the plaintext copy after Keychain persistence
                // has succeeded, otherwise a Keychain failure would lose the
                // only copy of the server token.
                defaults.removeObject(forKey: DefaultsKey.token)
            } catch {
                AppLog.error("server token Keychain migration failed: \(error.localizedDescription)")
            }
        }
        let storedToken = tokenFromKeychain ?? legacyToken
        serverConfig = ServerConfig(baseURL: storedURL, token: storedToken)
        restoreClipboard = defaults.object(forKey: DefaultsKey.restoreClipboard) as? Bool ?? true

        if !crypto.hasVaultKey() {
            state = .needsSetup
        } else {
            state = .unlocked
            Task { await refresh() }
        }
        broker.start()
        AppLog.info("APIMan started: state=\(state), baseURL=\(storedURL), tokenSet=\(!storedToken.isEmpty), broker=\(broker.isRunning)")
    }

    var filteredItems: [VaultItem] {
        // Issuer credentials are managed from the provider tab and must never
        // be surfaced in the normal key list or Broker-adjacent UI.
        let visible = items.filter { $0.kind == .secret }
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return visible }
        return visible.filter {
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

    /// Replaces the in-memory metadata list from raw server entries. Plaintext
    /// is intentionally not materialized here: the vault key stays in the
    /// Keychain and is only fetched after an explicit authenticated action.
    private func applyMetadata(entries: [KeyEntry]) {
        rawEntries = entries
        items = entries.map { entry in
            VaultItem(id: entry.id, platform: entry.platform, label: entry.label,
                      note: entry.note, plaintext: nil, kind: entry.credentialKind)
        }
        undecryptableCount = 0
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
        guard let vaultKey = crypto.loadVaultKey(reason: "启用 APIMan 跨平台同步") else {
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
            guard crypto.hasVaultKey() else {
                state = .needsSetup
                return
            }
            applyMetadata(entries: entries)
            state = .unlocked
            AppLog.info("refresh ok: \(entries.count) entries")
            await loadServerVersion()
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

    private func loadServerVersion() async {
        do {
            let health = try await APIClient(config: serverConfig).health()
            serverVersion = health.version
        } catch {
            // Version display is best-effort; do not turn a transient health
            // failure into a vault error.
        }
    }

    /// Background re-sync after a successful write. Never flips the UI into
    /// the error state — a hiccup here must not make an edit look lost.
    private func refreshSilently() async {
        guard state != .needsSetup, crypto.hasVaultKey() else { return }
        guard let entries = try? await APIClient(config: serverConfig).listKeys() else { return }
        applyMetadata(entries: entries)
    }

    func saveNew(platform: String, label: String, key: String, note: String) async throws {
        guard let vaultKey = crypto.loadVaultKey(reason: "保存新的 API Key") else {
            throw VaultError.keychainUnavailable(0)
        }
        let cipher = try crypto.encrypt(key, using: vaultKey)
        let created = try await APIClient(config: serverConfig)
            .createKey(CreateKeyRequest(platform: platform, label: label, note: note, cipher: cipher))
        AppLog.info("created key: id=\(created.id) platform=\(created.platform)")
        // Apply locally right away so the GUI updates instantly.
        rawEntries.append(created)
        applyMetadata(entries: rawEntries)
        Task { await refreshSilently() }
    }

    func update(_ item: VaultItem, platform: String, label: String,
                key: String, note: String) async throws {
        guard let vaultKey = crypto.loadVaultKey(reason: "修改 API Key") else {
            throw VaultError.keychainUnavailable(0)
        }
        let cipher = try crypto.encrypt(key, using: vaultKey)
        let updated = try await APIClient(config: serverConfig).updateKey(
            id: item.id,
            body: CreateKeyRequest(platform: platform, label: label, note: note,
                                   cipher: cipher, kind: item.kind))
        AppLog.info("updated key: id=\(updated.id) platform=\(updated.platform)")
        // Reflect the server's response immediately; no extra round trip needed
        // for the GUI to show the edited values.
        if let index = rawEntries.firstIndex(where: { $0.id == updated.id }) {
            rawEntries[index] = updated
        } else {
            rawEntries.append(updated)
        }
        applyMetadata(entries: rawEntries)
        Task { await refreshSilently() }
    }

    func delete(_ item: VaultItem) async {
        do {
            try await APIClient(config: serverConfig).deleteKey(id: item.id)
            AppLog.info("deleted key: id=\(item.id) platform=\(item.platform)")
            rawEntries.removeAll { $0.id == item.id }
            applyMetadata(entries: rawEntries)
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
        guard let context = try? await UserPresenceAuthenticator.authenticate(
            reason: "检查并删除无法解密的 APIMan 条目"),
              let vaultKey = crypto.loadVaultKey(
                reason: "检查无法解密的 APIMan 条目", context: context) else {
            return 0
        }
        let doomed = rawEntries.filter { crypto.decrypt($0.cipher, using: vaultKey) == nil }
        undecryptableCount = doomed.count
        var deleted = 0
        for entry in doomed {
            do {
                try await APIClient(config: serverConfig).deleteKey(id: entry.id)
                deleted += 1
            } catch {
                AppLog.error("delete undecryptable failed: id=\(entry.id) \(error.localizedDescription)")
            }
        }
        if deleted > 0 {
            let doomedIDs = Set(doomed.map(\.id))
            rawEntries.removeAll { doomedIDs.contains($0.id) }
            applyMetadata(entries: rawEntries)
            Task { await refreshSilently() }
            AppLog.info("deleted \(deleted) undecryptable entries")
        }
        return deleted
    }

    // MARK: - Authenticated plaintext access

    /// Fetches one key only after a fresh user-presence check. This is used by
    /// the UI and is the same boundary third-party apps go through via the
    /// broker. The decrypted value is returned to the caller, not retained in
    /// the list model.
    func decrypt(_ item: VaultItem, reason: String = "读取 APIMan 中的 API Key") async throws -> String {
        let context = try await UserPresenceAuthenticator.authenticate(reason: reason)
        guard let vaultKey = crypto.loadVaultKey(reason: reason, context: context),
              let entry = rawEntries.first(where: { $0.id == item.id }),
              let plaintext = crypto.decrypt(entry.cipher, using: vaultKey) else {
            throw VaultError.encryptionFailed
        }
        return plaintext
    }

    func loadedItem(_ item: VaultItem) async throws -> VaultItem {
        let plaintext = try await decrypt(item, reason: "编辑 APIMan 中的 API Key")
        return VaultItem(id: item.id, platform: item.platform, label: item.label,
                         note: item.note, plaintext: plaintext, kind: item.kind)
    }

    // MARK: - Copy

    func copy(_ item: VaultItem) async {
        let plain: String
        do {
            plain = try await decrypt(item, reason: "复制 APIMan 中的 API Key")
        } catch {
            AppLog.error("copy authentication/decryption failed: id=\(item.id) \(error.localizedDescription)")
            return
        }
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
        guard let plain, !plain.isEmpty else { return "••••••••" }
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
        guard let vaultKey = crypto.loadVaultKey(reason: "启用 APIMan 跨平台同步") else {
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
                    label: entry.label, note: entry.note, cipher: entry.cipher,
                    kind: entry.credentialKind))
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

    // MARK: - Provider management credentials

    /// Stores a non-releasable provider management credential. The platform
    /// and label are user-visible metadata; the encrypted value never enters
    /// Broker metadata, leases, or launch profiles.
    @discardableResult
    func saveIssuerCredential(platform: String, label: String, note: String,
                              value: String) async throws -> VaultItem {
        guard let vaultKey = crypto.loadVaultKey(reason: "保存供应商管理凭据") else {
            throw VaultError.keychainUnavailable(0)
        }
        let cipher = try crypto.encrypt(value, using: vaultKey)
        let created = try await APIClient(config: serverConfig).createKey(
            CreateKeyRequest(platform: platform, label: label, note: note,
                             cipher: cipher, kind: .issuer))
        rawEntries.append(created)
        applyMetadata(entries: rawEntries)
        AppLog.info("saved issuer credential: id=\(created.id) platform=\(created.platform)")
        return VaultItem(id: created.id, platform: created.platform,
                         label: created.label, note: created.note,
                         plaintext: nil, kind: created.credentialKind)
    }

    struct IssuedOpenCodeResult {
        let item: VaultItem
        let issued: OpenCodeIssuedKey
        let record: IssuedCredentialRecord
        let profileBindingError: String?
    }

    /// Mints a child OpenCode key using a validated issuer credential and
    /// stores the one-time plaintext token encrypted in the vault. One user
    /// presence prompt covers both decrypting the parent and encrypting the
    /// child.
    func issueOpenCodeKey(parentIssuer: VaultItem,
                          name: String,
                          scopes: [String],
                          expiresAt: Date,
                          profileId: String?,
                          env: String?) async throws -> IssuedOpenCodeResult {
        let reason = "签发 OpenCode 子 Key：\(name)"
        let context = try await UserPresenceAuthenticator.authenticate(reason: reason)
        guard let vaultKey = crypto.loadVaultKey(reason: reason, context: context),
              let issuerEntry = rawEntries.first(where: { $0.id == parentIssuer.id }),
              issuerEntry.credentialKind == .issuer,
              let managementToken = crypto.decrypt(issuerEntry.cipher, using: vaultKey) else {
            throw VaultError.issuerNotReleasable
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expiry = formatter.string(from: expiresAt)
        let issued = try await OpenCodeAPIClient().issueKey(
            managementToken: managementToken,
            name: name,
            scopes: scopes,
            expiresAt: expiry)

        let cipher = try crypto.encrypt(issued.token, using: vaultKey)
        let note = """
        由 APIMan 自动签发
        provider=opencode
        providerKeyId=\(issued.providerKeyId)
        scopes=\(issued.scopes.joined(separator: ","))
        expiresAt=\(issued.expiresAt ?? expiry)
        """
        let created = try await APIClient(config: serverConfig).createKey(
            CreateKeyRequest(platform: "OpenCode", label: name, note: note,
                             cipher: cipher, kind: .secret))
        rawEntries.append(created)
        applyMetadata(entries: rawEntries)

        let record = IssuedCredentialRecord(
            id: created.id,
            provider: "opencode",
            parentIssuerEntryId: parentIssuer.id,
            providerKeyId: issued.providerKeyId,
            name: name,
            scopes: issued.scopes,
            expiresAt: issued.expiresAt ?? expiry)
        issuedCredentials.upsert(record)

        var bindingError: String?
        if let profileId, let env, !env.isEmpty {
            do {
                _ = try broker.addBinding(profileId: profileId, entryId: created.id, env: env)
            } catch {
                bindingError = error.localizedDescription
            }
        }

        let item = VaultItem(id: created.id, platform: created.platform,
                             label: created.label, note: created.note,
                             plaintext: nil, kind: .secret)
        AppLog.info("issued OpenCode key: entry=\(created.id) providerKey=\(issued.providerKeyId)")
        return IssuedOpenCodeResult(item: item, issued: issued, record: record,
                                    profileBindingError: bindingError)
    }

    func refreshOpenCodeServiceAccount(
        issuer: VaultItem
    ) async throws -> OpenCodeServiceAccountSnapshot {
        let reason = "检查 OpenCode 子 Key 状态"
        let context = try await UserPresenceAuthenticator.authenticate(reason: reason)
        guard let vaultKey = crypto.loadVaultKey(reason: reason, context: context),
              let issuerEntry = rawEntries.first(where: { $0.id == issuer.id }),
              issuerEntry.credentialKind == .issuer,
              let managementToken = crypto.decrypt(issuerEntry.cipher, using: vaultKey) else {
            throw VaultError.issuerNotReleasable
        }
        let snapshot = try await OpenCodeAPIClient()
            .serviceAccountSnapshot(managementToken: managementToken)
        let byID = Dictionary(uniqueKeysWithValues: snapshot.keys.map { ($0.id, $0) })
        for record in issuedCredentials.all()
        where record.parentIssuerEntryId == issuer.id && record.revokedAt == nil {
            if let remote = byID[record.providerKeyId], remote.status != "active" {
                issuedCredentials.markRevoked(id: record.id)
            }
        }
        AppLog.info("refreshed OpenCode service account: issuer=\(issuer.id) keys=\(snapshot.keys.count)")
        return snapshot
    }

    func revokeOpenCodeCredential(_ record: IssuedCredentialRecord) async throws {
        guard record.provider == "opencode",
              let issuerEntry = rawEntries.first(where: { $0.id == record.parentIssuerEntryId }),
              issuerEntry.credentialKind == .issuer else {
            throw VaultError.issuerNotReleasable
        }
        let reason = "撤销 OpenCode 子 Key：\(record.name)"
        let context = try await UserPresenceAuthenticator.authenticate(reason: reason)
        guard let vaultKey = crypto.loadVaultKey(reason: reason, context: context),
              let managementToken = crypto.decrypt(issuerEntry.cipher, using: vaultKey) else {
            throw VaultError.issuerNotReleasable
        }
        try await OpenCodeAPIClient().revokeKey(
            managementToken: managementToken,
            providerKeyId: record.providerKeyId)
        try await APIClient(config: serverConfig).deleteKey(id: record.id)
        rawEntries.removeAll { $0.id == record.id }
        applyMetadata(entries: rawEntries)
        issuedCredentials.markRevoked(id: record.id)
        AppLog.info("revoked OpenCode key: entry=\(record.id) providerKey=\(record.providerKeyId)")
    }

    // MARK: - Settings persistence

    private func persistServerConfig() {
        defaults.set(serverConfig.baseURL, forKey: DefaultsKey.baseURL)
        do {
            try serverCredentials.saveToken(serverConfig.token)
            defaults.removeObject(forKey: DefaultsKey.token)
        } catch {
            // Keep the old UserDefaults token as a fallback rather than
            // silently losing the connection credential.
            defaults.set(serverConfig.token, forKey: DefaultsKey.token)
            AppLog.error("failed to persist server token in Keychain: \(error.localizedDescription)")
        }
        AppLog.info("server config saved: base=\(serverConfig.baseURL) tokenSet=\(!serverConfig.token.isEmpty)")
    }

    func persistClipboardPreference() {
        defaults.set(restoreClipboard, forKey: DefaultsKey.restoreClipboard)
    }
}


// MARK: - Local Broker integration

extension VaultModel: BrokerDataProvider {
    func brokerMetadata(platform: String?, label: String?) -> [SecretMetadata] {
        rawEntries
            .filter { $0.credentialKind == .secret }
            .filter { entry in
                let platformMatch = platform.map {
                    entry.platform.localizedCaseInsensitiveContains($0)
                } ?? true
                let labelMatch = label.map {
                    entry.label.localizedCaseInsensitiveContains($0)
                } ?? true
                return platformMatch && labelMatch
            }
            .map(Self.brokerMetadata(for:))
    }

    func brokerLease(secretId: String?, platform: String?, label: String?,
                     authContext: LAContext?) async throws -> (metadata: SecretMetadata, value: String) {
        let entry: KeyEntry?
        if let secretId {
            entry = rawEntries.first { $0.id == secretId }
        } else {
            entry = rawEntries.first { candidate in
                let platformMatch = platform.map {
                    candidate.platform.caseInsensitiveCompare($0) == .orderedSame
                } ?? true
                let labelMatch = label.map {
                    candidate.label.caseInsensitiveCompare($0) == .orderedSame
                } ?? true
                return platformMatch && labelMatch
            }
        }
        guard let entry else { throw BrokerServiceError.targetNotFound }
        guard entry.credentialKind != .issuer else {
            throw VaultError.issuerNotReleasable
        }
        guard let key = crypto.loadVaultKey(
            reason: "解密 APIMan 中的 API Key", context: authContext),
              let plaintext = crypto.decrypt(entry.cipher, using: key) else {
            throw VaultError.encryptionFailed
        }
        return (Self.brokerMetadata(for: entry), plaintext)
    }

    func brokerCreate(platform: String, label: String, note: String, value: String,
                      authContext: LAContext?) async throws -> SecretMetadata {
        guard let key = crypto.loadVaultKey(
            reason: "创建 APIMan API Key", context: authContext) else {
            throw VaultError.keychainUnavailable(0)
        }
        let cipher = try crypto.encrypt(value, using: key)
        let created = try await APIClient(config: serverConfig).createKey(
            CreateKeyRequest(platform: platform, label: label, note: note,
                             cipher: cipher, kind: .secret))
        rawEntries.append(created)
        applyMetadata(entries: rawEntries)
        return Self.brokerMetadata(for: created)
    }

    func brokerUpdate(secretId: String, platform: String?, label: String?, note: String?, value: String,
                      authContext: LAContext?) async throws -> SecretMetadata {
        guard let key = crypto.loadVaultKey(
            reason: "修改 APIMan API Key", context: authContext),
              let existing = rawEntries.first(where: { $0.id == secretId }) else {
            throw BrokerServiceError.targetNotFound
        }
        guard existing.credentialKind != .issuer else {
            throw VaultError.issuerNotReleasable
        }
        let cipher = try crypto.encrypt(value, using: key)
        let updated = try await APIClient(config: serverConfig).updateKey(
            id: secretId,
            body: CreateKeyRequest(
                platform: platform ?? existing.platform,
                label: label ?? existing.label,
                note: note ?? existing.note,
                cipher: cipher,
                kind: existing.credentialKind))
        if let index = rawEntries.firstIndex(where: { $0.id == secretId }) {
            rawEntries[index] = updated
        }
        applyMetadata(entries: rawEntries)
        return Self.brokerMetadata(for: updated)
    }

    func brokerDelete(secretId: String, authContext: LAContext?) async throws {
        if let existing = rawEntries.first(where: { $0.id == secretId }),
           existing.credentialKind == .issuer {
            throw VaultError.issuerNotReleasable
        }
        try await APIClient(config: serverConfig).deleteKey(id: secretId)
        rawEntries.removeAll { $0.id == secretId }
        applyMetadata(entries: rawEntries)
    }

    private static func brokerMetadata(for entry: KeyEntry) -> SecretMetadata {
        SecretMetadata(
            id: entry.id,
            platform: entry.platform,
            label: entry.label,
            note: entry.note,
            updatedAt: ISO8601DateFormatter().string(from: entry.updatedAt))
    }
}
