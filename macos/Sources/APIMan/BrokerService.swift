import APIManCore
import AppKit
import Foundation
@preconcurrency import LocalAuthentication

enum BrokerServiceError: Error, LocalizedError {
    case brokerUnavailable
    case notRunning
    case unsupportedVersion
    case invalidRequest
    case unsignedClient
    case pendingApproval
    case permissionDenied(String)
    case targetNotFound
    case profileNotFound(String)

    var errorDescription: String? {
        switch self {
        case .brokerUnavailable: return "本地 Broker 不可用"
        case .notRunning: return "APIMan 本地 Broker 未运行"
        case .unsupportedVersion: return "Broker 协议版本不兼容"
        case .invalidRequest: return "请求格式不正确"
        case .unsignedClient: return "调用方应用未签名，APIMan 已拒绝访问"
        case .pendingApproval: return "等待用户在 APIMan 中授权"
        case .permissionDenied(let scope): return "调用方缺少权限：\(scope)"
        case .targetNotFound: return "找不到指定的 key"
        case .profileNotFound(let name): return "找不到启动配置：\(name)"
        }
    }
}

@MainActor
protocol BrokerDataProvider: AnyObject {
    func brokerMetadata(platform: String?, label: String?) -> [SecretMetadata]
    func brokerLease(secretId: String?, platform: String?, label: String?,
                     authContext: LAContext?) async throws -> (metadata: SecretMetadata, value: String)
    func brokerCreate(platform: String, label: String, note: String, value: String,
                      authContext: LAContext?) async throws -> SecretMetadata
    func brokerUpdate(secretId: String, platform: String?, label: String?, note: String?, value: String,
                      authContext: LAContext?) async throws -> SecretMetadata
    func brokerDelete(secretId: String, authContext: LAContext?) async throws
}

/// A Unix-domain-socket Broker hosted by APIMan.app. This is deliberately not
/// a TCP listener: it is reachable only by processes in the current user
/// session, and every caller is resolved to a code-signing identity.
final class BrokerService {
    private let provider: BrokerDataProvider
    private let permissions: PermissionStore
    private let profileStore: ProfileStore
    private let queue = DispatchQueue(label: "com.wangshenhao.APIMan.broker",
                                     qos: .userInitiated)
    private var listenerFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let leasesLock = NSLock()
    private var leases: [String: Date] = [:]

    private(set) var isRunning = false
    private(set) var lastError: String?

    init(provider: BrokerDataProvider,
         permissions: PermissionStore = PermissionStore(),
         profiles: ProfileStore = ProfileStore()) {
        self.provider = provider
        self.permissions = permissions
        self.profileStore = profiles
    }

    var clientSummaries: [ClientSummary] { permissions.clientSummaries() }
    var recentAuditEvents: [AuditEvent] { permissions.auditEvents(limit: 200) }
    var profiles: [SecretProfile] { profileStore.all() }

    @discardableResult
    func saveProfile(_ profile: SecretProfile) throws -> SecretProfile {
        try profileStore.upsert(profile)
    }

    func deleteProfile(id: String) {
        profileStore.delete(id: id)
    }

    @discardableResult
    func addBinding(profileId: String, entryId: String, env: String) throws -> SecretProfile? {
        guard var profile = profileStore.profile(id: profileId) else { return nil }
        guard !profile.bindings.contains(where: { $0.env == env }) else {
            throw ProfileError.duplicateEnvironmentName(env)
        }
        profile.bindings.append(ProfileBinding(entryId: entryId, env: env, required: true))
        return try profileStore.upsert(profile)
    }

    func updateScopes(clientId: String, scopes: [BrokerScope]) {
        permissions.updateScopes(clientId: clientId, scopes: scopes)
    }

    func revokeClient(clientId: String) {
        permissions.revokeClient(id: clientId)
    }

    func start() {
        guard !isRunning else { return }
        do {
            try FileManager.default.createDirectory(
                at: BrokerProtocol.applicationSupportDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let path = BrokerProtocol.socketURL.path
            unlink(path)

            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw BrokerServiceError.brokerUnavailable }

            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
                close(fd)
                throw BrokerServiceError.brokerUnavailable
            }
            withUnsafeMutableBytes(of: &address.sun_path) { raw in
                for (index, byte) in bytes.enumerated() { raw[index] = byte }
            }
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bound == 0, listen(fd, 16) == 0 else {
                close(fd)
                throw BrokerServiceError.brokerUnavailable
            }
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            chmod(path, 0o600)

            listenerFD = fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptConnections() }
            source.setCancelHandler { close(fd) }
            source.resume()
            self.source = source
            isRunning = true
            lastError = nil
            AppLog.info("broker listening on Unix socket")
        } catch {
            lastError = error.localizedDescription
            isRunning = false
            AppLog.error("broker failed to start: \(error.localizedDescription)")
        }
    }

    func stop() {
        source?.cancel()
        source = nil
        listenerFD = -1
        isRunning = false
        unlink(BrokerProtocol.socketURL.path)
    }

    private func acceptConnections() {
        while listenerFD >= 0 {
            let clientFD = accept(listenerFD, nil, nil)
            if clientFD < 0 {
                if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                    AppLog.error("broker accept failed errno=\(errno)")
                }
                break
            }
            _ = fcntl(clientFD, F_SETFL, 0) // accepted sockets may inherit O_NONBLOCK
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe,
                           socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { close(clientFD); return }
                Task { await self.handleConnection(clientFD: clientFD) }
            }
        }
    }

    private func peerPID(fd: Int32) -> Int32? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        let result = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length)
        guard result == 0 else { return nil }
        return pid
    }

    private func handleConnection(clientFD: Int32) async {
        defer { close(clientFD) }
        var requestID = "unknown"
        var identity: ClientIdentity?
        var request: BrokerRequest?
        let started = Date()
        AppLog.info("broker accepted connection")

        do {
            let data = try BrokerProtocol.readFrame(from: clientFD)
            let decoded = try BrokerProtocol.decode(BrokerRequest.self, from: data)
            AppLog.info("broker decoded request action=\(decoded.action.rawValue)")
            requestID = decoded.requestId
            request = decoded
            guard decoded.protocolVersion == BrokerProtocol.version else {
                throw BrokerServiceError.unsupportedVersion
            }

            if decoded.action == .ping {
                let response = BrokerResponse(requestId: decoded.requestId, ok: true)
                try BrokerProtocol.writeFrame(try BrokerProtocol.encode(response), to: clientFD)
                return
            }

            guard let pid = peerPID(fd: clientFD),
                  let resolved = ClientIdentityResolver.resolve(pid: pid) else {
                throw BrokerServiceError.unsignedClient
            }
            AppLog.info("broker resolved caller signed=\(resolved.signed) name=\(resolved.name)")
            identity = resolved
            let allowUnsigned = ProcessInfo.processInfo.environment["APIMAN_ALLOW_UNSIGNED_CLIENTS"] == "1"
            if !resolved.signed && !allowUnsigned {
                throw BrokerServiceError.unsignedClient
            }

            let response = try await process(decoded, identity: resolved, started: started)
            try BrokerProtocol.writeFrame(try BrokerProtocol.encode(response), to: clientFD)
            AppLog.info("broker wrote response action=\(decoded.action.rawValue) ok=\(response.ok)")
        } catch {
            let message = error.localizedDescription
            AppLog.error("broker request failed: \(message)")
            let code = (error as? BrokerServiceError)?.errorCode ?? "broker_error"
            let response = BrokerResponse.failure(requestId: requestID, code: code, message: message)
            try? BrokerProtocol.writeFrame(try BrokerProtocol.encode(response), to: clientFD)
            if let request, let identity {
                permissions.record(AuditEvent(
                    clientId: identity.stableId, clientName: identity.name,
                    action: request.action.rawValue, secretId: request.secretId,
                    platform: request.platform, label: request.label,
                    result: "denied", authMethod: "none",
                    durationMs: Int(Date().timeIntervalSince(started) * 1000),
                    profile: request.profile))
            }
        }
    }

    private func process(_ request: BrokerRequest, identity: ClientIdentity,
                         started: Date) async throws -> BrokerResponse {
        if request.action == .ping {
            return BrokerResponse(requestId: request.requestId, ok: true)
        }

        let scope = requiredScope(for: request.action)
        let record = try await authorize(identity: identity, request: request, scope: scope)
        let sensitive = request.action != .listMetadata
        var authMethod = "none"
        var authContext: LAContext?
        if sensitive {
            let reason = authReason(identity: identity, request: request)
            do {
                authContext = try await UserPresenceAuthenticator.authenticate(reason: reason)
                authMethod = "deviceOwnerAuthentication"
            } catch {
                permissions.record(AuditEvent(
                    clientId: identity.stableId, clientName: identity.name,
                    action: request.action.rawValue, secretId: request.secretId,
                    platform: request.platform, label: request.label,
                    result: "auth_failed", authMethod: "none",
                    durationMs: Int(Date().timeIntervalSince(started) * 1000),
                    profile: request.profile))
                throw error
            }
        }

        let response: BrokerResponse
        switch request.action {
        case .ping:
            response = BrokerResponse(requestId: request.requestId, ok: true)
        case .listMetadata:
            let items = await MainActor.run {
                provider.brokerMetadata(platform: request.platform, label: request.label)
            }
            response = BrokerResponse(requestId: request.requestId, ok: true, items: items)
        case .leaseSecret:
            let result = try await provider.brokerLease(
                secretId: request.secretId, platform: request.platform, label: request.label,
                authContext: authContext)
            let ttl = min(max(request.ttlSeconds ?? 60, 1), 300)
            let lease = SecretLease(
                leaseId: UUID().uuidString,
                secretId: result.metadata.id,
                value: result.value,
                expiresAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(TimeInterval(ttl))))
            rememberLease(lease)
            response = BrokerResponse(requestId: request.requestId, ok: true,
                                      items: [result.metadata], lease: lease)
        case .executeProfile:
            guard let profileName = request.profile, !profileName.isEmpty else {
                throw BrokerServiceError.invalidRequest
            }
            guard let profile = profileStore.profile(named: profileName) else {
                throw BrokerServiceError.profileNotFound(profileName)
            }
            let ttl = min(max(request.ttlSeconds ?? 60, 1), 300)
            let expiresAt = ISO8601DateFormatter().string(
                from: Date().addingTimeInterval(TimeInterval(ttl)))
            var leases: [SecretLease] = []
            var items: [SecretMetadata] = []
            for binding in profile.bindings {
                do {
                    let result = try await provider.brokerLease(
                        secretId: binding.entryId, platform: nil, label: nil,
                        authContext: authContext)
                    let lease = SecretLease(
                        leaseId: UUID().uuidString,
                        secretId: result.metadata.id,
                        value: result.value,
                        expiresAt: expiresAt,
                        env: binding.env)
                    leases.append(lease)
                    items.append(result.metadata)
                    rememberLease(lease)
                } catch {
                    if binding.required { throw error }
                }
            }
            response = BrokerResponse(requestId: request.requestId, ok: true,
                                      items: items, leases: leases)
        case .listProfiles:
            response = BrokerResponse(requestId: request.requestId, ok: true,
                                      profiles: profileStore.all())
        case .createSecret:
            guard let platform = request.platform?.trimmingCharacters(in: .whitespaces),
                  !platform.isEmpty, let value = request.value, !value.isEmpty else {
                throw BrokerServiceError.invalidRequest
            }
            let item = try await provider.brokerCreate(
                platform: platform, label: request.label ?? "", note: request.note ?? "",
                value: value, authContext: authContext)
            response = BrokerResponse(requestId: request.requestId, ok: true, items: [item])
        case .updateSecret:
            guard let id = request.secretId, let value = request.value, !value.isEmpty else {
                throw BrokerServiceError.invalidRequest
            }
            let item = try await provider.brokerUpdate(
                secretId: id, platform: request.platform, label: request.label,
                note: request.note, value: value, authContext: authContext)
            response = BrokerResponse(requestId: request.requestId, ok: true, items: [item])
        case .deleteSecret:
            guard let id = request.secretId else { throw BrokerServiceError.invalidRequest }
            try await provider.brokerDelete(secretId: id, authContext: authContext)
            response = BrokerResponse(requestId: request.requestId, ok: true)
        case .listClients:
            response = BrokerResponse(requestId: request.requestId, ok: true,
                                      clients: permissions.clientSummaries())
        case .revokeClient:
            guard let id = request.clientId else { throw BrokerServiceError.invalidRequest }
            permissions.revokeClient(id: id)
            response = BrokerResponse(requestId: request.requestId, ok: true)
        case .listAudit:
            response = BrokerResponse(requestId: request.requestId, ok: true,
                                      audit: permissions.auditEvents(limit: 200))
        }

        permissions.markUsed(clientId: record.id)
        permissions.record(AuditEvent(
            clientId: record.id, clientName: record.name,
            action: request.action.rawValue, secretId: request.secretId,
            platform: request.platform, label: request.label,
            result: "allowed", authMethod: authMethod,
            durationMs: Int(Date().timeIntervalSince(started) * 1000),
            profile: request.profile))
        return response
    }

    private func requiredScope(for action: BrokerAction) -> BrokerScope? {
        switch action {
        case .ping: return nil
        case .listMetadata: return .metadataRead
        case .leaseSecret: return .secretRead
        case .executeProfile, .listProfiles: return .profileExec
        case .createSecret, .updateSecret: return .secretWrite
        case .deleteSecret: return .secretDelete
        case .listClients, .revokeClient, .listAudit: return .clientAdmin
        }
    }

    private func authorize(identity: ClientIdentity, request: BrokerRequest,
                           scope: BrokerScope?) async throws -> BrokerClientRecord {
        if let existing = permissions.client(id: identity.stableId) {
            guard !existing.isRevoked else {
                throw BrokerServiceError.permissionDenied("授权已撤销")
            }
            if let scope, !existing.scopes.contains(scope) {
                throw BrokerServiceError.permissionDenied(scope.rawValue)
            }
            return existing
        }

        // First contact: read-only access (including launch profiles) can be
        // approved directly. Anything more powerful must be granted from
        // APIMan's access-control UI.
        guard scope == .metadataRead || scope == .secretRead || scope == .profileExec else {
            throw BrokerServiceError.permissionDenied(
                "首次连接只允许申请只读权限，请先在 APIMan「访问控制」中授权 \(scope?.rawValue ?? "所需权限")")
        }

        let approved = await MainActor.run { () -> Bool in
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "允许「\(identity.name)」访问 APIMan？"
            alert.informativeText = """
            调用方：\(identity.name)
            Bundle ID：\(identity.bundleId.isEmpty ? "无" : identity.bundleId)
            Team ID：\(identity.teamId.isEmpty ? "无" : identity.teamId)
            请求：\(request.action.rawValue)\(request.profile.map { "（\($0)）" } ?? "")

            本次只授予只读权限。管理权限需要到 APIMan「访问控制」中单独开启。
            """
            alert.addButton(withTitle: "允许只读")
            alert.addButton(withTitle: "拒绝")
            return alert.runModal() == .alertFirstButtonReturn
        }
        guard approved else { throw BrokerServiceError.permissionDenied("用户拒绝授权") }
        return permissions.registerClient(
            identity,
            scopes: [.metadataRead, .secretRead, .profileExec],
            requireUserPresence: true)
    }

    private func authReason(identity: ClientIdentity, request: BrokerRequest) -> String {
        let target = [request.platform, request.label]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
        if let profile = request.profile {
            let count = profileStore.profile(named: profile)?.bindings.count ?? 0
            return "「\(identity.name)」请求\(actionTitle(request.action))：\(profile)（\(count) 个 key）"
        }
        let detail = target.isEmpty ? (request.secretId ?? "API Key") : target
        return "「\(identity.name)」请求\(actionTitle(request.action))：\(detail)"
    }

    private func actionTitle(_ action: BrokerAction) -> String {
        switch action {
        case .ping: return "连接"
        case .listMetadata: return "查看元数据"
        case .leaseSecret: return "读取 key"
        case .executeProfile: return "执行启动配置"
        case .listProfiles: return "查看启动配置"
        case .createSecret: return "创建 key"
        case .updateSecret: return "修改 key"
        case .deleteSecret: return "删除 key"
        case .listClients: return "查看客户端权限"
        case .revokeClient: return "撤销客户端权限"
        case .listAudit: return "查看审计日志"
        }
    }

    private func rememberLease(_ lease: SecretLease) {
        leasesLock.lock()
        let now = Date()
        leases = leases.filter { $0.value > now }
        if let date = ISO8601DateFormatter().date(from: lease.expiresAt) {
            leases[lease.leaseId] = date
        }
        leasesLock.unlock()
    }
}

extension BrokerService {
    var brokerStatusText: String {
        isRunning ? "本地 Broker 正在运行" : "本地 Broker 未运行"
    }
}

private extension BrokerServiceError {
    var errorCode: String {
        switch self {
        case .brokerUnavailable: return "broker_unavailable"
        case .notRunning: return "broker_not_running"
        case .unsupportedVersion: return "unsupported_version"
        case .invalidRequest: return "invalid_request"
        case .unsignedClient: return "unsigned_client"
        case .pendingApproval: return "pending_approval"
        case .permissionDenied: return "permission_denied"
        case .targetNotFound: return "target_not_found"
        case .profileNotFound: return "profile_not_found"
        }
    }
}
