import APIManCore
import Foundation
import Security

/// Resolves the peer PID of a Unix-domain-socket connection into a stable code
/// signing identity. PID alone is never used for authorization.
enum ClientIdentityResolver {
    static func resolve(pid: Int32) -> ClientIdentity? {
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code) == errSecSuccess,
              let code else {
            return ClientIdentity(pid: pid, name: "PID \(pid)", bundleId: "",
                                  teamId: "", requirement: "", executablePath: "",
                                  signed: false)
        }

        let valid = SecCodeCheckValidity(code, SecCSFlags(), nil) == errSecSuccess
        var staticCode: SecStaticCode?
        _ = SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode)
        guard let staticCode else {
            return ClientIdentity(pid: pid, name: "PID \(pid)", bundleId: "",
                                  teamId: "", requirement: "", executablePath: "",
                                  signed: false)
        }

        var path: CFURL?
        _ = SecCodeCopyPath(staticCode, SecCSFlags(), &path)
        let executablePath = (path as URL?)?.path ?? ""

        var signingInfo: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(
            staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfo)
        let info = signingInfo as? [String: Any] ?? [:]
        let identifier = info[kSecCodeInfoIdentifier as String] as? String ?? ""
        let teamId = info[kSecCodeInfoTeamIdentifier as String] as? String ?? ""
        let bundleId = identifier

        var requirement: SecRequirement?
        var requirementString: CFString?
        if SecCodeCopyDesignatedRequirement(staticCode, SecCSFlags(), &requirement) == errSecSuccess,
           let requirement {
            _ = SecRequirementCopyString(requirement, SecCSFlags(), &requirementString)
        }

        let name = Bundle(path: executablePath)?
            .object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle(path: executablePath)?
            .object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? (identifier.isEmpty
                ? (executablePath.isEmpty ? "PID \(pid)" : URL(fileURLWithPath: executablePath).lastPathComponent)
                : identifier)

        return ClientIdentity(
            pid: pid,
            name: name,
            bundleId: bundleId,
            teamId: teamId,
            requirement: requirementString as String? ?? "",
            executablePath: executablePath,
            signed: valid && infoStatus == errSecSuccess && !identifier.isEmpty)
    }
}
