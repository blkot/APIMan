import AppKit
import Foundation
import SwiftUI

enum VaultState: Equatable {
    case loading
    case needsSetup          // no vault key in Keychain yet
    case unlocked
    case error(String)
}

/// App-wide state: server settings, keychain-backed decryption, and the list
/// of decrypted items shown in the menu bar.
@MainActor
final class VaultModel: ObservableObject {
    @Published var state: VaultState = .loading
    @Published var items: [VaultItem] = []
    @Published var searchText = ""
    @Published var autoClearClipboard = true
    @Published var copiedID: String? = nil

    @Published var serverConfig: ServerConfig {
        didSet { persistServerConfig() }
    }

    private let crypto = CryptoStore()
    private let defaults = UserDefaults.standard

    private enum DefaultsKey {
        static let baseURL = "server.baseURL"
        static let token = "server.token"
        static let autoClear = "clipboard.autoClear"
    }

    init() {
        let storedURL = defaults.string(forKey: DefaultsKey.baseURL) ?? "http://127.0.0.1:8080"
        let storedToken = defaults.string(forKey: DefaultsKey.token) ?? ""
        serverConfig = ServerConfig(baseURL: storedURL, token: storedToken)
        autoClearClipboard = defaults.object(forKey: DefaultsKey.autoClear) as? Bool ?? true

        if crypto.loadVaultKey() == nil {
            state = .needsSetup
        } else {
            state = .unlocked
            Task { await refresh() }
        }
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

    // MARK: - Setup

    func setup(masterPassword: String) throws {
        _ = try crypto.createVaultKey(masterPassword: masterPassword)
        state = .unlocked
        Task { await refresh() }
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
            items = entries.map { entry in
                VaultItem(
                    id: entry.id,
                    platform: entry.platform,
                    label: entry.label,
                    note: entry.note,
                    plaintext: crypto.decrypt(entry.cipher, using: key)
                )
            }
            state = .unlocked
        } catch {
            state = .error("无法从服务器加载：\(error.localizedDescription)")
        }
    }

    func saveNew(platform: String, label: String, key: String, note: String) async throws {
        guard let vaultKey = crypto.loadVaultKey() else {
            throw VaultError.keychainUnavailable(0)
        }
        let cipher = try crypto.encrypt(key, using: vaultKey)
        let created = try await APIClient(config: serverConfig)
            .createKey(CreateKeyRequest(platform: platform, label: label, note: note, cipher: cipher))
        items.append(VaultItem(
            id: created.id, platform: created.platform,
            label: created.label, note: created.note,
            plaintext: key))
        items.sort { ($0.platform, $0.label) < ($1.platform, $1.label) }
    }

    func delete(_ item: VaultItem) async {
        do {
            try await APIClient(config: serverConfig).deleteKey(id: item.id)
            items.removeAll { $0.id == item.id }
        } catch {
            state = .error("删除失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Copy

    func copy(_ item: VaultItem) {
        guard let plain = item.plaintext else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(plain, forType: .string)
        copiedID = item.id
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedID == item.id { copiedID = nil }
        }
        if autoClearClipboard {
            Task {
                try? await Task.sleep(nanoseconds: 20_000_000_000) // 20s
                NSPasteboard.general.clearContents()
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

    // MARK: - Settings persistence

    private func persistServerConfig() {
        defaults.set(serverConfig.baseURL, forKey: DefaultsKey.baseURL)
        defaults.set(serverConfig.token, forKey: DefaultsKey.token)
    }

    func persistAutoClear() {
        defaults.set(autoClearClipboard, forKey: DefaultsKey.autoClear)
    }
}
