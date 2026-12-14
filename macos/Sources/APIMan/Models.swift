import Foundation

enum CredentialKind: String, Codable {
    case secret
    case issuer
}

/// An entry as stored by the server. `cipher` is the E2E-encrypted blob;
/// the server never sees plaintext keys.
struct KeyEntry: Codable, Identifiable, Hashable {
    let id: String
    let platform: String
    let label: String
    let note: String
    let cipher: String
    let kind: CredentialKind?
    let createdAt: Date
    let updatedAt: Date

    var credentialKind: CredentialKind { kind ?? .secret }
}

/// Public health response from the backend.
struct HealthInfo: Codable {
    let status: String
    let version: String?
}

/// Payload sent to POST /api/keys. Encryption happens locally first.
/// `id` is optional and only set when restoring from a backup.
struct CreateKeyRequest: Codable {
    var id: String?
    var platform: String
    var label: String = ""
    var note: String = ""
    var cipher: String
    var kind: CredentialKind?
}

/// KDF parameters for the server-stored cross-platform sync envelope.
struct VaultKDF: Codable, Equatable {
    let algo: String
    let iterations: Int
    let salt: String
}

/// The vault key wrapped with the master password, stored on the server so a
/// new client can unlock with just the password (no backup file needed).
struct VaultMeta: Codable, Equatable {
    let kdf: VaultKDF
    let wrappedKey: String
    let updatedAt: Date?
}

/// Body for PUT /api/vault. `updatedAt` is server-assigned.
struct PutVaultMetaRequest: Codable {
    let kdf: VaultKDF
    let wrappedKey: String
}

/// A vault entry as shown in the UI. `plaintext` is populated only after an
/// explicit user gesture (reveal/copy/edit) and is never retained just because
/// a list was refreshed. `decryptFailed` distinguishes a failed explicit
/// decryption from an entry whose plaintext has not been loaded yet.
struct VaultItem: Identifiable, Hashable {
    let id: String
    let platform: String
    let label: String
    let note: String
    let plaintext: String?
    let decryptFailed: Bool
    let kind: CredentialKind

    init(id: String, platform: String, label: String, note: String,
         plaintext: String?, decryptFailed: Bool = false,
         kind: CredentialKind = .secret) {
        self.id = id
        self.platform = platform
        self.label = label
        self.note = note
        self.plaintext = plaintext
        self.decryptFailed = decryptFailed
        self.kind = kind
    }
}

extension JSONDecoder {
    /// Decoder that accepts both RFC3339 and RFC3339-with-fractional-seconds
    /// (the Go server emits "2026-08-18T18:55:45.531946Z").
    static func apiman() -> JSONDecoder {
        let decoder = JSONDecoder()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        decoder.dateDecodingStrategy = .custom { dec in
            let raw = try dec.singleValueContainer().decode(String.self)
            if let date = fractional.date(from: raw) ?? plain.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorrupted(.init(
                codingPath: dec.codingPath,
                debugDescription: "unrecognized date: \(raw)"))
        }
        return decoder
    }
}
