import Foundation

/// Persistent store for multi-key launch profiles. Profiles only reference
/// vault entry IDs and environment names; secret values never pass through
/// this file.
public final class ProfileStore {
    private let fileURL: URL
    private let lock = NSLock()
    private var profiles: [SecretProfile]
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? BrokerProtocol.applicationSupportDirectory
            .appendingPathComponent("profiles.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        self.decoder = JSONDecoder()
        self.profiles = []
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let value = try? decoder.decode([SecretProfile].self, from: data) else { return }
        profiles = value
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let data = try encoder.encode(profiles)
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                  ofItemAtPath: fileURL.path)
        } catch {
            // Profiles are convenience metadata; failing to persist should not
            // crash the broker. The in-memory value remains usable until exit.
        }
    }

    public func all() -> [SecretProfile] {
        lock.lock(); defer { lock.unlock() }
        return profiles.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public func profile(named name: String) -> SecretProfile? {
        lock.lock(); defer { lock.unlock() }
        return profiles.first {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    public func profile(id: String) -> SecretProfile? {
        lock.lock(); defer { lock.unlock() }
        return profiles.first { $0.id == id }
    }

    @discardableResult
    public func upsert(_ profile: SecretProfile) throws -> SecretProfile {
        try ProfileValidation.validate(profile)
        lock.lock(); defer { lock.unlock() }
        if profiles.contains(where: {
            $0.id != profile.id &&
            $0.name.caseInsensitiveCompare(profile.name) == .orderedSame
        }) {
            throw ProfileError.duplicateProfileName(profile.name)
        }
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            var updated = profile
            updated.updatedAt = ISO8601DateFormatter().string(from: Date())
            profiles[index] = updated
            persist()
            return updated
        }
        var created = profile
        created.updatedAt = ISO8601DateFormatter().string(from: Date())
        profiles.append(created)
        persist()
        return created
    }

    public func delete(id: String) {
        lock.lock(); defer { lock.unlock() }
        profiles.removeAll { $0.id == id }
        persist()
    }
}
