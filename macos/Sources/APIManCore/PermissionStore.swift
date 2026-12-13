import Foundation

public final class PermissionStore {
    public struct Database: Codable {
        public var clients: [BrokerClientRecord]
        public var audit: [AuditEvent]
        public init(clients: [BrokerClientRecord] = [], audit: [AuditEvent] = []) {
            self.clients = clients
            self.audit = audit
        }
    }

    public static let maxAuditEvents = 500

    private let fileURL: URL
    private let lock = NSLock()
    private var database: Database
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? BrokerProtocol.applicationSupportDirectory
            .appendingPathComponent("access-control.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        self.decoder = JSONDecoder()
        self.database = Database()
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let value = try? decoder.decode(Database.self, from: data) else { return }
        database = value
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let data = try encoder.encode(database)
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                  ofItemAtPath: fileURL.path)
        } catch {
            // Permission persistence failure must not crash the broker. The
            // next request will simply require a fresh user approval.
        }
    }

    public func client(id: String) -> BrokerClientRecord? {
        lock.lock(); defer { lock.unlock() }
        return database.clients.first { $0.id == id }
    }

    @discardableResult
    public func registerClient(_ identity: ClientIdentity,
                               scopes: [BrokerScope],
                               requireUserPresence: Bool = true) -> BrokerClientRecord {
        lock.lock(); defer { lock.unlock() }
        let now = ISO8601DateFormatter().string(from: Date())
        if let index = database.clients.firstIndex(where: { $0.id == identity.stableId }) {
            var record = database.clients[index]
            record.name = identity.name
            record.bundleId = identity.bundleId
            record.teamId = identity.teamId
            record.codeSigningRequirement = identity.requirement
            record.scopes = Array(Set(scopes))
            record.requireUserPresence = requireUserPresence
            record.revokedAt = nil
            database.clients[index] = record
            persist()
            return record
        }
        let record = BrokerClientRecord(
            id: identity.stableId,
            name: identity.name,
            bundleId: identity.bundleId,
            teamId: identity.teamId,
            codeSigningRequirement: identity.requirement,
            scopes: Array(Set(scopes)),
            requireUserPresence: requireUserPresence,
            createdAt: now)
        database.clients.append(record)
        persist()
        return record
    }

    public func markUsed(clientId: String) {
        lock.lock(); defer { lock.unlock() }
        guard let index = database.clients.firstIndex(where: { $0.id == clientId }) else { return }
        database.clients[index].lastUsedAt = ISO8601DateFormatter().string(from: Date())
        persist()
    }

    public func revokeClient(id: String) {
        lock.lock(); defer { lock.unlock() }
        guard let index = database.clients.firstIndex(where: { $0.id == id }) else { return }
        database.clients[index].revokedAt = ISO8601DateFormatter().string(from: Date())
        persist()
    }

    public func updateScopes(clientId: String, scopes: [BrokerScope]) {
        lock.lock(); defer { lock.unlock() }
        guard let index = database.clients.firstIndex(where: { $0.id == clientId }) else { return }
        database.clients[index].scopes = Array(Set(scopes))
        database.clients[index].revokedAt = nil
        persist()
    }

    public func clientSummaries() -> [ClientSummary] {
        lock.lock(); defer { lock.unlock() }
        return database.clients.map(\.summary)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func record(_ event: AuditEvent) {
        lock.lock(); defer { lock.unlock() }
        database.audit.insert(event, at: 0)
        if database.audit.count > Self.maxAuditEvents {
            database.audit = Array(database.audit.prefix(Self.maxAuditEvents))
        }
        persist()
    }

    public func auditEvents(limit: Int = 100) -> [AuditEvent] {
        lock.lock(); defer { lock.unlock() }
        return Array(database.audit.prefix(max(0, limit)))
    }
}
