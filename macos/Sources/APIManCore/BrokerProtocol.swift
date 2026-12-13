import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Wire protocol shared by APIMan.app's local broker and the `apiman` CLI.
/// The transport is a Unix domain socket owned by the current user. Each
/// connection carries exactly one length-prefixed JSON request/response.
public enum BrokerProtocol {
    public static let version = 1
    public static let maxMessageBytes = 4 * 1024 * 1024
    public static let socketFileName = "apiman-broker.sock"

    public static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        return base.appendingPathComponent("APIMan", isDirectory: true)
    }

    public static var socketURL: URL {
        if let override = ProcessInfo.processInfo.environment["APIMAN_BROKER_SOCKET"],
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return applicationSupportDirectory.appendingPathComponent(socketFileName)
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}

public enum BrokerAction: String, Codable {
    case ping = "ping"
    case listMetadata = "secret.metadata.list"
    case leaseSecret = "secret.lease"
    case executeProfile = "profile.exec"
    case listProfiles = "profile.list"
    case createSecret = "secret.create"
    case updateSecret = "secret.update"
    case deleteSecret = "secret.delete"
    case listClients = "client.list"
    case revokeClient = "client.revoke"
    case listAudit = "audit.list"
}

public enum BrokerScope: String, Codable, CaseIterable {
    case metadataRead = "secret.metadata.read"
    case secretRead = "secret.read"
    case profileExec = "profile.exec"
    case secretWrite = "secret.write"
    case secretDelete = "secret.delete"
    case clientAdmin = "client.admin"
}

public struct BrokerRequest: Codable {
    public let protocolVersion: Int
    public let requestId: String
    public let action: BrokerAction
    public var secretId: String?
    public var platform: String?
    public var label: String?
    public var purpose: String?
    public var ttlSeconds: Int?
    public var value: String?
    public var note: String?
    public var clientId: String?
    public var profile: String?

    public init(action: BrokerAction,
                secretId: String? = nil,
                platform: String? = nil,
                label: String? = nil,
                purpose: String? = nil,
                ttlSeconds: Int? = nil,
                value: String? = nil,
                note: String? = nil,
                clientId: String? = nil,
                profile: String? = nil) {
        self.protocolVersion = BrokerProtocol.version
        self.requestId = UUID().uuidString
        self.action = action
        self.secretId = secretId
        self.platform = platform
        self.label = label
        self.purpose = purpose
        self.ttlSeconds = ttlSeconds
        self.value = value
        self.note = note
        self.clientId = clientId
        self.profile = profile
    }
}

public struct SecretMetadata: Codable, Identifiable, Hashable {
    public let id: String
    public let platform: String
    public let label: String
    public let note: String
    public let updatedAt: String

    public init(id: String, platform: String, label: String, note: String, updatedAt: String) {
        self.id = id
        self.platform = platform
        self.label = label
        self.note = note
        self.updatedAt = updatedAt
    }
}

public struct SecretLease: Codable {
    public let leaseId: String
    public let secretId: String
    public let value: String
    public let expiresAt: String
    /// Present for profile leases so the CLI knows which environment variable
    /// receives this value. It is never stored by the broker.
    public let env: String?

    public init(leaseId: String, secretId: String, value: String,
                expiresAt: String, env: String? = nil) {
        self.leaseId = leaseId
        self.secretId = secretId
        self.value = value
        self.expiresAt = expiresAt
        self.env = env
    }
}

public struct ClientSummary: Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let bundleId: String
    public let teamId: String
    public let scopes: [BrokerScope]
    public let requireUserPresence: Bool
    public let createdAt: String
    public let revoked: Bool

    public init(id: String, name: String, bundleId: String, teamId: String,
                scopes: [BrokerScope], requireUserPresence: Bool,
                createdAt: String, revoked: Bool) {
        self.id = id
        self.name = name
        self.bundleId = bundleId
        self.teamId = teamId
        self.scopes = scopes
        self.requireUserPresence = requireUserPresence
        self.createdAt = createdAt
        self.revoked = revoked
    }
}

public struct AuditEvent: Codable, Identifiable, Hashable {
    public let id: String
    public let timestamp: String
    public let clientId: String
    public let clientName: String
    public let action: String
    public let secretId: String?
    public let platform: String?
    public let label: String?
    public let result: String
    public let authMethod: String
    public let durationMs: Int
    public let profile: String?

    public init(id: String = UUID().uuidString, timestamp: String = ISO8601DateFormatter().string(from: Date()),
                clientId: String, clientName: String, action: String,
                secretId: String?, platform: String?, label: String?,
                result: String, authMethod: String, durationMs: Int,
                profile: String? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.clientId = clientId
        self.clientName = clientName
        self.action = action
        self.secretId = secretId
        self.platform = platform
        self.label = label
        self.result = result
        self.authMethod = authMethod
        self.durationMs = durationMs
        self.profile = profile
    }
}

public struct BrokerResponse: Codable {
    public let protocolVersion: Int
    public let requestId: String
    public let ok: Bool
    public let error: String?
    public let errorCode: String?
    public let items: [SecretMetadata]?
    public let lease: SecretLease?
    public let leases: [SecretLease]?
    public let clients: [ClientSummary]?
    public let audit: [AuditEvent]?
    public let profiles: [SecretProfile]?

    public init(requestId: String,
                ok: Bool,
                error: String? = nil,
                errorCode: String? = nil,
                items: [SecretMetadata]? = nil,
                lease: SecretLease? = nil,
                leases: [SecretLease]? = nil,
                clients: [ClientSummary]? = nil,
                audit: [AuditEvent]? = nil,
                profiles: [SecretProfile]? = nil) {
        self.protocolVersion = BrokerProtocol.version
        self.requestId = requestId
        self.ok = ok
        self.error = error
        self.errorCode = errorCode
        self.items = items
        self.lease = lease
        self.leases = leases
        self.clients = clients
        self.audit = audit
        self.profiles = profiles
    }

    public static func failure(requestId: String, code: String, message: String) -> BrokerResponse {
        BrokerResponse(requestId: requestId, ok: false, error: message, errorCode: code)
    }
}

/// Blocking client used by the CLI. The broker may legitimately take many
/// seconds while Touch ID is waiting for the user, so callers should not
/// impose a short timeout.
public struct BrokerClient {
    public enum ClientError: Error, LocalizedError {
        case brokerUnavailable
        case invalidResponse
        case serverError(code: String, message: String)

        public var errorDescription: String? {
            switch self {
            case .brokerUnavailable:
                return "APIMan Broker 不在运行。请先启动 APIMan 并确保「本地访问」已启用。"
            case .invalidResponse:
                return "APIMan Broker 返回了无效响应。"
            case .serverError(_, let message):
                return message
            }
        }
    }

    public init() {}

    public func send(_ request: BrokerRequest) throws -> BrokerResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ClientError.brokerUnavailable }
        defer { close(fd) }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = BrokerProtocol.socketURL.path
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw ClientError.brokerUnavailable
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
        }

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw ClientError.brokerUnavailable }

        let payload = try BrokerProtocol.encode(request)
        try BrokerProtocol.writeFrame(payload, to: fd)
        let responseData = try BrokerProtocol.readFrame(from: fd)
        let response = try BrokerProtocol.decode(BrokerResponse.self, from: responseData)
        guard response.ok else {
            throw ClientError.serverError(code: response.errorCode ?? "error",
                                          message: response.error ?? "请求失败")
        }
        return response
    }
}

extension BrokerProtocol {
    public static func writeFrame(_ payload: Data, to fd: Int32) throws {
        guard payload.count <= maxMessageBytes else {
            throw BrokerClient.ClientError.invalidResponse
        }
        var size = UInt32(payload.count).bigEndian
        let sizeData = Data(bytes: &size, count: MemoryLayout<UInt32>.size)
        try writeAll(sizeData, to: fd)
        try writeAll(payload, to: fd)
    }

    public static func readFrame(from fd: Int32) throws -> Data {
        let header = try readExactly(4, from: fd)
        let size = (UInt32(header[0]) << 24) |
            (UInt32(header[1]) << 16) |
            (UInt32(header[2]) << 8) |
            UInt32(header[3])
        guard size > 0, size <= UInt32(maxMessageBytes) else {
            throw BrokerClient.ClientError.invalidResponse
        }
        return try readExactly(Int(size), from: fd)
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if written <= 0 {
                    throw BrokerClient.ClientError.invalidResponse
                }
                offset += written
            }
        }
    }

    private static func readExactly(_ count: Int, from fd: Int32) throws -> Data {
        guard count >= 0 else { throw BrokerClient.ClientError.invalidResponse }
        var data = Data()
        data.reserveCapacity(count)
        var buffer = [UInt8](repeating: 0, count: min(16 * 1024, max(count, 1)))
        var remaining = count
        while remaining > 0 {
            let wanted = min(remaining, buffer.count)
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, wanted)
            }
            if n <= 0 { throw BrokerClient.ClientError.invalidResponse }
            data.append(buffer, count: n)
            remaining -= n
        }
        return data
    }
}
