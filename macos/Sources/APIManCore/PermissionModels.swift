import Foundation

/// Persisted permission record for one third-party client. The broker uses a
/// stable id derived from the caller's code-signing identity, not a PID.
public struct BrokerClientRecord: Codable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var bundleId: String
    public var teamId: String
    public var codeSigningRequirement: String
    public var scopes: [BrokerScope]
    public var requireUserPresence: Bool
    public var createdAt: String
    public var lastUsedAt: String?
    public var revokedAt: String?

    public init(id: String, name: String, bundleId: String, teamId: String,
                codeSigningRequirement: String, scopes: [BrokerScope],
                requireUserPresence: Bool = true,
                createdAt: String = ISO8601DateFormatter().string(from: Date()),
                lastUsedAt: String? = nil, revokedAt: String? = nil) {
        self.id = id
        self.name = name
        self.bundleId = bundleId
        self.teamId = teamId
        self.codeSigningRequirement = codeSigningRequirement
        self.scopes = scopes
        self.requireUserPresence = requireUserPresence
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.revokedAt = revokedAt
    }

    public var isRevoked: Bool { revokedAt != nil }
    public var summary: ClientSummary {
        ClientSummary(id: id, name: name, bundleId: bundleId, teamId: teamId,
                      scopes: scopes, requireUserPresence: requireUserPresence,
                      createdAt: createdAt, revoked: isRevoked)
    }
}

public struct ClientIdentity: Codable, Equatable, Hashable {
    public let pid: Int32
    public let name: String
    public let bundleId: String
    public let teamId: String
    public let requirement: String
    public let executablePath: String
    public let signed: Bool

    public init(pid: Int32, name: String, bundleId: String, teamId: String,
                requirement: String, executablePath: String, signed: Bool) {
        self.pid = pid
        self.name = name
        self.bundleId = bundleId
        self.teamId = teamId
        self.requirement = requirement
        self.executablePath = executablePath
        self.signed = signed
    }

    public var stableId: String {
        if !bundleId.isEmpty { return bundleId }
        if !requirement.isEmpty { return "req:" + requirement }
        return "path:" + executablePath
    }
}
