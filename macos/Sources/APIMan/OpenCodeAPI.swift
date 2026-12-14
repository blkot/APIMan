import Foundation

struct OpenCodeValidation {
    let workspaceId: String
    let workspaceName: String
    let credentialKind: String
    let serviceAccountId: String?
    let serviceAccountName: String?
    let keyId: String
    let keyPrefix: String?
    let expiresAt: String?
    let effectiveRole: String
    let permissions: String?
    let scopes: [String]

    var isServiceAccountKey: Bool { credentialKind == "service_key" }
    var canIssueKeys: Bool { isServiceAccountKey && scopes.contains("keys:write") }
    var canRequestModels: Bool {
        scopes.contains("models:request") || scopes.contains("models:read")
    }
}

enum OpenCodeAPIError: Error, LocalizedError {
    case invalidResponse
    case unauthorized
    case forbidden(String)
    case apiError(status: Int, code: String?, message: String, hint: String?)
    case notServiceAccount(String)
    case missingScope(String)

    var errorDescription: String? {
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
struct OpenCodeAPIClient {
    let baseURL: URL
    let session: URLSession

    init(baseURL: URL = URL(string: "https://opencode.ai")!,
         session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    func validateManagementKey(_ token: String) async throws -> OpenCodeValidation {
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
            throw OpenCodeAPIError.invalidResponse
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
