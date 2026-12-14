import Foundation

public struct IssuedCredentialRecord: Codable, Identifiable, Hashable {
    public let id: String                 // APIMan vault entry id
    public let provider: String
    public let parentIssuerEntryId: String
    public let providerKeyId: String
    public let name: String
    public let scopes: [String]
    public let expiresAt: String?
    public let createdAt: String
    public var revokedAt: String?

    public init(id: String, provider: String, parentIssuerEntryId: String,
                providerKeyId: String, name: String, scopes: [String],
                expiresAt: String?, createdAt: String = ISO8601DateFormatter().string(from: Date()),
                revokedAt: String? = nil) {
        self.id = id
        self.provider = provider
        self.parentIssuerEntryId = parentIssuerEntryId
        self.providerKeyId = providerKeyId
        self.name = name
        self.scopes = scopes
        self.expiresAt = expiresAt
        self.createdAt = createdAt
        self.revokedAt = revokedAt
    }
}

/// Local metadata for credentials minted by provider modules. Secret values
/// remain in the E2E-encrypted vault; this file only tracks provider ids and
/// lifecycle metadata needed for revocation/reminders.
public final class IssuedCredentialStore {
    private let fileURL: URL
    private let lock = NSLock()
    private var records: [IssuedCredentialRecord]
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? BrokerProtocol.applicationSupportDirectory
            .appendingPathComponent("issued-credentials.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        self.decoder = JSONDecoder()
        self.records = []
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let value = try? decoder.decode([IssuedCredentialRecord].self, from: data) else { return }
        records = value
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let data = try encoder.encode(records)
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                  ofItemAtPath: fileURL.path)
        } catch {
            // Metadata persistence failure should not make the issued secret
            // unusable. It will be visible until app exit.
        }
    }

    public func all() -> [IssuedCredentialRecord] {
        lock.lock(); defer { lock.unlock() }
        return records.sorted { $0.createdAt > $1.createdAt }
    }

    public func record(id: String) -> IssuedCredentialRecord? {
        lock.lock(); defer { lock.unlock() }
        return records.first { $0.id == id }
    }

    public func upsert(_ record: IssuedCredentialRecord) {
        lock.lock(); defer { lock.unlock() }
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
        persist()
    }

    public func markRevoked(id: String) {
        lock.lock(); defer { lock.unlock() }
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].revokedAt = ISO8601DateFormatter().string(from: Date())
        persist()
    }

    public func remove(id: String) {
        lock.lock(); defer { lock.unlock() }
        records.removeAll { $0.id == id }
        persist()
    }
}
