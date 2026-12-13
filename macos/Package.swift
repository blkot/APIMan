// swift-tools-version:5.9
// APIMan — macOS menu bar client.
//
// Zero third-party dependencies: SwiftUI for the UI, CryptoKit for AES-GCM,
// Security framework for Keychain storage, URLSession for the API. Build and
// run with `swift run`, or use Scripts/make-app.sh to bundle a proper .app.
import PackageDescription

let package = Package(
    name: "APIMan",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "APIMan", targets: ["APIMan"]),
        .executable(name: "APIManCLI", targets: ["APIManCommand"]),
        .library(name: "APIManCore", targets: ["APIManCore"])
    ],
    targets: [
        .target(
            name: "APIManCore",
            path: "Sources/APIManCore"
        ),
        .executableTarget(
            name: "APIMan",
            dependencies: ["APIManCore"],
            path: "Sources/APIMan",
            resources: [
                // Provider icons: Icons/<slug>.png, see Icons/README.md.
                // .copy (not .process) keeps the Icons/ subdirectory intact.
                .copy("Icons")
            ]
        ),
        .executableTarget(
            name: "APIManCommand",
            dependencies: ["APIManCore"],
            path: "Sources/APIManCommand"
        ),
        .testTarget(
            name: "APIManTests",
            dependencies: ["APIMan", "APIManCore"],
            path: "Tests/APIManTests"
        ),
    ]
)
