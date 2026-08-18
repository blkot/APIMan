import Foundation

struct ServerConfig: Codable, Equatable {
    var baseURL: String
    var token: String
}

enum APIError: Error, LocalizedError {
    case invalidURL
    case badStatus(Int)
    case decodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "服务器地址无效"
        case .badStatus(let code):
            return code == 401 ? "鉴权失败，请检查 API Token" : "服务器返回错误（HTTP \(code)）"
        case .decodingFailed(let message): return "响应解析失败：\(message)"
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

    func listKeys() async throws -> [KeyEntry] {
        let req = try request("GET", path: "api/keys")
        let (data, resp) = try await URLSession.shared.data(for: req)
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
        let (data, resp) = try await URLSession.shared.data(for: req)
        try validate(resp)
        return try JSONDecoder.apiman().decode(KeyEntry.self, from: data)
    }

    func updateKey(id: String, body: CreateKeyRequest) async throws -> KeyEntry {
        var req = try request("PUT", path: "api/keys/\(id)")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        try validate(resp)
        return try JSONDecoder.apiman().decode(KeyEntry.self, from: data)
    }

    func deleteKey(id: String) async throws {
        let req = try request("DELETE", path: "api/keys/\(id)")
        let (_, resp) = try await URLSession.shared.data(for: req)
        try validate(resp)
    }

    private func validate(_ resp: URLResponse) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.badStatus(http.statusCode)
        }
    }
}
