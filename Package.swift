// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SlopUsage",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "SlopUsage", targets: ["SlopUsageApp"]),
        .executable(name: "slopusage-cli", targets: ["SlopUsageCLI"])
    ],
    dependencies: [
        // The de-facto standard recorder + global hotkey for Mac apps (System Settings-style field).
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.0.1"),
        // In-app auto-updates (appcast + EdDSA-signed downloads). 2.9.4 fixes the update window opening
        // behind other apps for menu-bar (dockless) apps (sparkle-project/Sparkle#2889).
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.4")
    ],
    targets: [
        .target(
            name: "SlopUsage",
            dependencies: [
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/SlopUsage",
            // script/build_and_run.sh and script/release.sh compile the catalog into the app bundle.
            exclude: ["Localizable.xcstrings"],
            resources: [
                .copy("Resources/ProviderIcons")
            ]
        ),
        .executableTarget(
            name: "SlopUsageApp",
            dependencies: ["SlopUsage"],
            path: "Sources/SlopUsageApp"
        ),
        .executableTarget(
            name: "SlopUsageCLI",
            dependencies: ["SlopUsage"],
            path: "Sources/SlopUsageCLI"
        ),
        .testTarget(
            name: "SlopUsageTests",
            dependencies: ["SlopUsage"],
            path: "Tests/SlopUsageTests"
        ),
        .testTarget(
            name: "SlopUsageCLITests",
            dependencies: ["SlopUsageCLI"],
            path: "Tests/SlopUsageCLITests"
        )
    ]
)
