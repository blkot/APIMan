import Foundation

/// Release and build versions come from the generated Info.plist so `swift run`
/// and packaged .app builds share one display path. CI/dev fall back to "dev".
enum AppVersion {
    static var short: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
    }

    static var display: String {
        "v\(short) (\(build))"
    }
}
