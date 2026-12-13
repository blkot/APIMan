import Foundation

/// One environment-variable binding in an APIMan launch profile. Profiles
/// contain only references to vault entries; they never contain secret values.
public struct ProfileBinding: Codable, Identifiable, Hashable {
    public let entryId: String
    public let env: String
    public let required: Bool

    public var id: String { entryId + "\u{1f}" + env }

    public init(entryId: String, env: String, required: Bool = true) {
        self.entryId = entryId
        self.env = env
        self.required = required
    }
}

/// A reusable multi-key launch profile for `apiman exec --profile NAME`.
public struct SecretProfile: Codable, Identifiable, Hashable {
    public let id: String
    public var name: String
    public var bindings: [ProfileBinding]
    public let createdAt: String
    public var updatedAt: String

    public init(id: String = UUID().uuidString,
                name: String,
                bindings: [ProfileBinding],
                createdAt: String = ISO8601DateFormatter().string(from: Date()),
                updatedAt: String = ISO8601DateFormatter().string(from: Date())) {
        self.id = id
        self.name = name
        self.bindings = bindings
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum ProfileValidation {
    public static func isValidEnvironmentName(_ name: String) -> Bool {
        name.range(of: #"^[A-Z_][A-Z0-9_]*$"#, options: .regularExpression) != nil
    }

    public static func validate(_ profile: SecretProfile) throws {
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ProfileError.emptyName }
        guard !profile.bindings.isEmpty else { throw ProfileError.emptyBindings }
        var envs = Set<String>()
        var entryIDAndEnv = Set<String>()
        for binding in profile.bindings {
            guard !binding.entryId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ProfileError.emptyEntryID
            }
            guard isValidEnvironmentName(binding.env) else {
                throw ProfileError.invalidEnvironmentName(binding.env)
            }
            guard envs.insert(binding.env).inserted else {
                throw ProfileError.duplicateEnvironmentName(binding.env)
            }
            let pair = binding.entryId + "\u{1f}" + binding.env
            guard entryIDAndEnv.insert(pair).inserted else {
                throw ProfileError.duplicateBinding
            }
        }
    }
}

public enum ProfileError: Error, LocalizedError {
    case emptyName
    case emptyBindings
    case emptyEntryID
    case invalidEnvironmentName(String)
    case duplicateEnvironmentName(String)
    case duplicateBinding
    case duplicateProfileName(String)
    case profileNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "Profile 名称不能为空"
        case .emptyBindings: return "Profile 至少需要一个 key 绑定"
        case .emptyEntryID: return "Profile 绑定的条目 ID 不能为空"
        case .invalidEnvironmentName(let name): return "环境变量名不合法：\(name)"
        case .duplicateEnvironmentName(let name): return "环境变量名重复：\(name)"
        case .duplicateBinding: return "Profile 中存在重复的 key 绑定"
        case .duplicateProfileName(let name): return "Profile 名称重复：\(name)"
        case .profileNotFound(let name): return "找不到 Profile：\(name)"
        }
    }
}
