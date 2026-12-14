import Foundation

/// Runtime namespace for UserDefaults/Keychain/Application Support/Broker
/// isolation. Production app and CLI share the default namespace. A test app
/// with a different bundle id automatically gets its own directories and
/// Keychain services, so it can never read or modify the production vault.
public enum AppEnvironment {
    public static let productionBundleId = "com.wangshenhao.APIMan"
    public static let productionCLIBundleId = "com.wangshenhao.APIMan.cli"

    public static var bundleId: String {
        Bundle.main.bundleIdentifier ?? productionBundleId
    }

    public static var namespace: String {
        if let override = ProcessInfo.processInfo.environment["APIMAN_NAMESPACE"],
           !override.isEmpty {
            return sanitize(override)
        }
        return namespace(forBundleId: bundleId)
    }

    public static func namespace(forBundleId id: String) -> String {
        if id == productionBundleId || id == productionCLIBundleId {
            return ""
        }
        let suffix: String
        if id.hasPrefix(productionBundleId + ".") {
            suffix = String(id.dropFirst(productionBundleId.count + 1))
        } else {
            suffix = id.split(separator: ".").last.map(String.init) ?? id
        }
        let sanitized = sanitize(suffix)
        return sanitized.isEmpty ? "isolated" : sanitized
    }

    public static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        let name = namespace.isEmpty ? "APIMan" : "APIMan-\(namespace)"
        return base.appendingPathComponent(name, isDirectory: true)
    }

    public static var keychainServiceSuffix: String {
        namespace.isEmpty ? "" : ".\(namespace)"
    }

    public static var logDirectory: URL {
        let base = FileManager.default.urls(for: .libraryDirectory,
                                            in: .userDomainMask)[0]
        let name = namespace.isEmpty ? "APIMan" : "APIMan-\(namespace)"
        return base.appendingPathComponent("Logs/\(name)", isDirectory: true)
    }

    private static func sanitize(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        return String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}
