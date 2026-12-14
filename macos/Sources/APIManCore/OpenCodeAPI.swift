import Foundation

public struct OpenCodeValidation {
    public let workspaceId: String
    public let workspaceName: String
    public let credentialKind: String
    public let serviceAccountId: String?
    public let serviceAccountName: String?
    public let keyId: String
    public let keyPrefix: String?
    public let expiresAt: String?
    public let effectiveRole: String
    public let permissions: String?
    public let scopes: [String]

    public var isServiceAccountKey: Bool { credentialKind == "service_key" }
    public var canIssueKeys: Bool { isServiceAccountKey && scopes.contains("keys:write") }
    public var canRequestModels: Bool {
        scopes.contains("models:request") || scopes.contains("models:read")
    }
}

public struct OpenCodeIssuedKey {
    public let providerKeyId: String
    public let name: String
    public let permissions: String
    public let scopes: [String]
    public let expiresAt: String?
    public let token: String

    public init(providerKeyId: String, name: String, permissions: String,
                scopes: [String], expiresAt: String?, token: String) {
        self.providerKeyId = providerKeyId
        self.name = name
        self.permissions = permissions
        self.scopes = scopes
        self.expiresAt = expiresAt
        self.token = token
    }
}

public struct OpenCodeAccountKey: Decodable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let permissions: String
    public let scopes: [String]
    public let tokenHint: String?
    public let status: String
    public let expiresAt: String?
    public let lastUsedAt: String?
    public let createdAt: String
}

public struct OpenCodeServiceAccountSnapshot {
    public let accountId: String
    public let accountName: String
    public let keys: [OpenCodeAccountKey]

    public var activeKeys: [OpenCodeAccountKey] { keys.filter { $0.status == "active" } }
    public var revokedKeys: [OpenCodeAccountKey] { keys.filter { $0.status == "revoked" } }
}

public enum OpenCodeAPIError: Error, LocalizedError {
    case invalidResponse
    case unauthorized
    case forbidden(String)
    case apiError(status: Int, code: String?, message: String, hint: String?)
    case notServiceAccount(String)
    case missingScope(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "OpenCode 返回了无法解析的响应"
        case .unauthorized:
            return "OpenCode 管理 Key 无效或已过期"
        case .forbidden(let message):
            return "OpenCode 拒绝了请求：\(message)"
        case .apiError(let status, let code, let message, let hint):
            return "OpenCode API 错误 HTTP \(status)\(code.map { " [\($0)]" } ?? ""): \(message)\(hint.map { "；\($0)" } ?? "")"
        case .notServiceAccount(let kind):
            return "该凭据类型为 \(kind)，不是 Service Account Key，不能用于签发"
        case .missingScope(let scope):
            return "管理 Key 缺少必要权限：\(scope)"
        }
    }
}

/// Minimal client for the documented OpenCode Console API. It currently only
/// performs the safe, public introspection call GET /api/v2/me. Issuance and
/// revocation are deliberately not implemented until their HTTP contract is
/// officially published.
public struct OpenCodeAPIClient {
    public let baseURL: URL
    public let session: URLSession

    public init(baseURL: URL = URL(string: "https://opencode.ai")!,
                session: URLSession? = nil) {
        self.baseURL = baseURL
        if let session {
            self.session = session
        } else {
            // Never let URLSession cache credential-introspection responses.
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
        }
    }

    public func validateManagementKey(_ token: String) async throws -> OpenCodeValidation {
        let url = baseURL.appendingPathComponent("console/api/v2/me")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OpenCodeAPIError.apiError(
                status: 0, code: "transport_error",
                message: error.localizedDescription, hint: nil)
        }
        guard let http = response as? HTTPURLResponse else {
            throw OpenCodeAPIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw OpenCodeAPIError.unauthorized }
            let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data)
            if http.statusCode == 403 {
                throw OpenCodeAPIError.forbidden(envelope?.error.message ?? "forbidden")
            }
            throw OpenCodeAPIError.apiError(
                status: http.statusCode,
                code: envelope?.error.code,
                message: envelope?.error.message ?? "HTTP \(http.statusCode)",
                hint: envelope?.error.hint)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let me: MeResponse
        do {
            me = try decoder.decode(MeResponse.self, from: data)
        } catch {
            throw OpenCodeAPIError.invalidResponse
        }

        let validation = OpenCodeValidation(
            workspaceId: me.workspace.id,
            workspaceName: me.workspace.name,
            credentialKind: me.credential.kind,
            serviceAccountId: me.credential.serviceAccount?.id,
            serviceAccountName: me.credential.serviceAccount?.name,
            keyId: me.credential.keyId ?? "",
            keyPrefix: me.credential.keyPrefix,
            expiresAt: me.credential.expiresAt,
            effectiveRole: me.effectiveRole,
            permissions: me.permissions,
            scopes: me.scopes)
        guard validation.isServiceAccountKey else {
            throw OpenCodeAPIError.notServiceAccount(validation.credentialKind)
        }
        return validation
    }
    /// Safe, read-only discovery probe for the browser Console key endpoint.
    /// It first resolves workspace/service-account identity via the documented
    /// /api/v2/me call, then sends only GET and OPTIONS with the management key.
    /// It never POSTs, so it cannot create a key.
    public func probeConsoleManagementAccess(
        token: String
    ) async throws -> (validation: OpenCodeValidation, probes: [OpenCodeConsoleProbe]) {
        let validation = try await validateManagementKey(token)
        guard let serviceAccountId = validation.serviceAccountId else {
            throw OpenCodeAPIError.invalidResponse
        }
        let url = baseURL.appendingPathComponent(
            "console/api/service-accounts/\(serviceAccountId)/keys")
        var probes: [OpenCodeConsoleProbe] = []
        for method in ["GET", "OPTIONS"] {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = 30
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(validation.workspaceId, forHTTPHeaderField: "x-org-id")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await session.data(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data)
                let shape = jsonShape(data)
                probes.append(OpenCodeConsoleProbe(
                    method: method,
                    status: status,
                    ok: (200..<300).contains(status),
                    responseKind: shape.kind,
                    itemCount: shape.count,
                    errorCode: envelope?.error.code,
                    errorMessage: envelope?.error.message,
                    errorHint: envelope?.error.hint,
                    allow: http?.value(forHTTPHeaderField: "Allow")))
            } catch {
                probes.append(OpenCodeConsoleProbe(
                    method: method, status: 0, ok: false,
                    responseKind: nil, itemCount: nil,
                    errorCode: "transport_error",
                    errorMessage: error.localizedDescription,
                    errorHint: nil, allow: nil))
            }
        }
        return (validation, probes)
    }

    private func jsonShape(_ data: Data) -> (kind: String?, count: Int?) {
        guard !data.isEmpty,
              let value = try? JSONSerialization.jsonObject(with: data) else {
            return (nil, nil)
        }
        if let array = value as? [Any] {
            return ("array", array.count)
        }
        if let object = value as? [String: Any] {
            let count = (object["keys"] as? [Any])?.count
                ?? (object["data"] as? [Any])?.count
            return ("object", count)
        }
        return ("other", nil)
    }


    public func issueKey(managementToken: String,
                         name: String,
                         scopes: [String],
                         expiresAt: String) async throws -> OpenCodeIssuedKey {
        let validation = try await validateManagementKey(managementToken)
        guard validation.canIssueKeys else {
            throw OpenCodeAPIError.missingScope("keys:write")
        }
        guard let serviceAccountId = validation.serviceAccountId else {
            throw OpenCodeAPIError.invalidResponse
        }
        let url = baseURL.appendingPathComponent(
            "console/api/service-accounts/\(serviceAccountId)/keys")
        let body = IssueKeyBody(
            name: name,
            permissions: "restricted",
            scopes: scopes,
            expiresAt: expiresAt)
        let data = try await sendPrivateJSON(
            url: url,
            method: "POST",
            managementToken: managementToken,
            workspaceId: validation.workspaceId,
            body: try JSONEncoder().encode(body))

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response: IssueKeyResponse
        do {
            response = try decoder.decode(IssueKeyResponse.self, from: data)
        } catch {
            throw OpenCodeAPIError.invalidResponse
        }
        return OpenCodeIssuedKey(
            providerKeyId: response.key.id,
            name: response.key.name,
            permissions: response.key.permissions,
            scopes: response.key.scopes,
            expiresAt: response.key.expiresAt,
            token: response.token)
    }

    public func revokeKey(managementToken: String, providerKeyId: String) async throws {
        let validation = try await validateManagementKey(managementToken)
        guard validation.canIssueKeys else {
            throw OpenCodeAPIError.missingScope("keys:write")
        }
        let url = baseURL.appendingPathComponent(
            "console/api/service-accounts/keys/\(providerKeyId)/revoke")
        _ = try await sendPrivateJSON(
            url: url,
            method: "POST",
            managementToken: managementToken,
            workspaceId: validation.workspaceId,
            body: Data("{}".utf8))
    }

    public func serviceAccountSnapshot(
        managementToken: String
    ) async throws -> OpenCodeServiceAccountSnapshot {
        let validation = try await validateManagementKey(managementToken)
        guard let serviceAccountId = validation.serviceAccountId else {
            throw OpenCodeAPIError.invalidResponse
        }
        let url = baseURL.appendingPathComponent(
            "console/api/service-accounts/\(serviceAccountId)")
        let data = try await sendPrivateJSON(
            url: url,
            method: "GET",
            managementToken: managementToken,
            workspaceId: validation.workspaceId,
            body: nil)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response: ServiceAccountResponse
        do {
            response = try decoder.decode(ServiceAccountResponse.self, from: data)
        } catch {
            throw OpenCodeAPIError.invalidResponse
        }
        return OpenCodeServiceAccountSnapshot(
            accountId: response.account.id,
            accountName: response.account.name,
            keys: response.keys)
    }

    private func sendPrivateJSON(url: URL,
                                 method: String,
                                 managementToken: String,
                                 workspaceId: String,
                                 body: Data?) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(managementToken)", forHTTPHeaderField: "Authorization")
        request.setValue(workspaceId, forHTTPHeaderField: "x-org-id")
        request.setValue("https://opencode.ai", forHTTPHeaderField: "Origin")
        request.setValue("https://opencode.ai/console/", forHTTPHeaderField: "Referer")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OpenCodeAPIError.apiError(
                status: 0, code: "transport_error",
                message: error.localizedDescription, hint: nil)
        }
        guard let http = response as? HTTPURLResponse else {
            throw OpenCodeAPIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw OpenCodeAPIError.unauthorized }
            let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data)
            let privateError = try? JSONDecoder().decode(PrivateErrorEnvelope.self, from: data)
            let message = envelope?.error.message
                ?? privateError?._tag
                ?? String(data: data, encoding: .utf8)
                ?? "HTTP \(http.statusCode)"
            if http.statusCode == 403 {
                throw OpenCodeAPIError.forbidden(message)
            }
            throw OpenCodeAPIError.apiError(
                status: http.statusCode,
                code: envelope?.error.code ?? privateError?._tag,
                message: message,
                hint: envelope?.error.hint)
        }
        return data
    }

}

public struct OpenCodeConsoleProbe: Encodable {
    public let method: String
    public let status: Int
    public let ok: Bool
    public let responseKind: String?
    public let itemCount: Int?
    public let errorCode: String?
    public let errorMessage: String?
    public let errorHint: String?
    public let allow: String?

}

private struct ServiceAccountResponse: Decodable {
    let account: Account
    let keys: [OpenCodeAccountKey]

    struct Account: Decodable {
        let id: String
        let name: String
    }
}

private struct IssueKeyBody: Encodable {
    let name: String
    let permissions: String
    let scopes: [String]
    let expiresAt: String
}

private struct IssueKeyResponse: Decodable {
    let key: Key
    let token: String

    struct Key: Decodable {
        let id: String
        let name: String
        let permissions: String
        let scopes: [String]
        let expiresAt: String?
    }
}

private struct PrivateErrorEnvelope: Decodable {
    let _tag: String
}

private struct APIErrorEnvelope: Decodable {
    let error: APIErrorBody
}

private struct APIErrorBody: Decodable {
    let code: String?
    let message: String
    let hint: String?
}

private struct MeResponse: Decodable {
    let workspace: Workspace
    let credential: Credential
    let effectiveRole: String
    let permissions: String?
    let scopes: [String]

    struct Workspace: Decodable {
        let id: String
        let name: String
    }

    struct Credential: Decodable {
        let kind: String
        let serviceAccount: ServiceAccount?
        let user: User?
        let keyId: String?
        let keyPrefix: String?
        let expiresAt: String?
    }

    struct ServiceAccount: Decodable {
        let id: String
        let name: String
    }

    struct User: Decodable {
        let id: String
        let email: String?
    }
}
