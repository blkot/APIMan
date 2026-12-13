import Foundation

struct ServerConfig: Codable, Equatable {
    var baseURL: String
    var token: String
}

enum APIError: Error, LocalizedError {
    case invalidURL
    case badStatus(Int)
    case decodingFailed(String)
    case connectionUnreachable
    case connectionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "服务器地址无效"
        case .badStatus(let code):
            return code == 401 ? "鉴权失败，请检查 API Token" : "服务器返回错误（HTTP \(code)）"
        case .decodingFailed(let message): return "响应解析失败：\(message)"
        case .connectionUnreachable:
            return "无法连接到服务器。请确认：Docker 容器已启动且健康（docker ps / compose up）、端口已映射、地址端口正确，并已通过防火墙放行。"
        case .connectionFailed(let message): return message
        }
    }
}

/// Thin async client for the APIMan server API.
struct APIClient {
    let config: ServerConfig

    private var base: URL? {
        URL(string: config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    private func request(_ method: String, path: String) throws -> URLRequest {
        guard let base, let url = URL(string: path, relativeTo: base) else {
            throw APIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        return req
    }

    private func perform(_ req: URLRequest) async throws -> (Data, URLResponse) {
        let method = req.httpMethod ?? "GET"
        let path = req.url?.path ?? "?"
        let start = Date()
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            AppLog.info("\(method) \(path) -> \(status) (\(ms)ms)")
            return (data, resp)
        } catch {
            let mapped = Self.mapRequestError(error)
            AppLog.error("\(method) \(path) failed: \(mapped.localizedDescription) [raw: \(error.localizedDescription)]")
            throw mapped
        }
    }

    private static func mapRequestError(_ error: Error) -> Error {
        guard let urlError = error as? URLError else { return error }
        switch urlError.code {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost:
            return APIError.connectionUnreachable
        case .timedOut:
            return APIError.connectionFailed("连接超时，请检查网络或服务器")
        case .notConnectedToInternet:
            return APIError.connectionFailed("当前没有可用网络连接")
        default:
            return APIError.connectionFailed(urlError.localizedDescription)
        }
    }

    func health() async throws -> HealthInfo {
        let req = try request("GET", path: "api/health")
        let (data, resp) = try await perform(req)
        try validate(resp)
        do {
            return try JSONDecoder.apiman().decode(HealthInfo.self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }
    }

    func listKeys() async throws -> [KeyEntry] {
        let req = try request("GET", path: "api/keys")
        let (data, resp) = try await perform(req)
        try validate(resp)
        do {
            return try JSONDecoder.apiman().decode([KeyEntry].self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }
    }

    func createKey(_ body: CreateKeyRequest) async throws -> KeyEntry {
        var req = try request("POST", path: "api/keys")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        let (data, resp) = try await perform(req)
        try validate(resp)
        return try JSONDecoder.apiman().decode(KeyEntry.self, from: data)
    }

    func updateKey(id: String, body: CreateKeyRequest) async throws -> KeyEntry {
        var req = try request("PUT", path: "api/keys/\(id)")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        let (data, resp) = try await perform(req)
        try validate(resp)
        return try JSONDecoder.apiman().decode(KeyEntry.self, from: data)
    }

    func deleteKey(id: String) async throws {
        let req = try request("DELETE", path: "api/keys/\(id)")
        let (_, resp) = try await perform(req)
        try validate(resp)
    }

    /// Returns nil when the server has no sync metadata (404).
    func getVaultMeta() async throws -> VaultMeta? {
        let req = try request("GET", path: "api/vault")
        let (data, resp) = try await perform(req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 404 {
            return nil
        }
        try validate(resp)
        do {
            return try JSONDecoder.apiman().decode(VaultMeta.self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }
    }

    func putVaultMeta(_ body: PutVaultMetaRequest) async throws -> VaultMeta {
        var req = try request("PUT", path: "api/vault")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        let (data, resp) = try await perform(req)
        try validate(resp)
        return try JSONDecoder.apiman().decode(VaultMeta.self, from: data)
    }

    private func validate(_ resp: URLResponse) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.badStatus(http.statusCode)
        }
    }
}
