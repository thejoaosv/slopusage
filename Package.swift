// swift-tools-version: 6.2
import PackageDescription

// The app needs macOS. Linux and Windows build only `slopusage`, the tool that shares a machine's stats, from
// the app's own `Stats/Core`. SLOPUSAGE_TOOL=1 builds that tool on a Mac, to try it or to cross-compile it.
#if os(macOS)
let buildsTool = Context.environment["SLOPUSAGE_TOOL"] == "1"
#else
let buildsTool = true
#endif

// One list for both, so they share Package.resolved.
let dependencies: [Package.Dependency] = [
    // The de-facto standard recorder + global hotkey for Mac apps (System Settings-style field).
    .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.0.1"),
    // In-app auto-updates (appcast + EdDSA-signed downloads). 2.9.4 fixes the update window opening
    // behind other apps for menu-bar (dockless) apps (sparkle-project/Sparkle#2889).
    .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.4"),
    // SQLite for Linux and Windows. macOS has it built in.
    .package(url: "https://github.com/swiftlang/swift-toolchain-sqlite", from: "1.0.0")
]
let sqlite = Target.Dependency.product(
    name: "SwiftToolchainCSQLite", package: "swift-toolchain-sqlite", condition: .when(platforms: [.linux, .windows])
)

// Computed, because SwiftPM takes the last Package created, whatever its name.
var toolPackage: Package { Package(
    name: "SlopUsage",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "slopusage-tool", targets: ["SlopUsageTool"])
    ],
    dependencies: dependencies,
    targets: [
        .executableTarget(
            name: "SlopUsageTool",
            dependencies: [sqlite],
            path: "Sources",
            exclude: ["SlopUsageApp", "SlopUsageCLI", "SlopUsage/Localizable.xcstrings"]
                + ["PersistedProviderHistoryStore", "StatsHeatmapModel", "StatsLabels", "StatsStore"].map { "SlopUsage/Stats/\($0).swift" }
                + ["App", "Development", "Models", "Providers", "Resources", "Services", "Stores", "Support", "Views"].map { "SlopUsage/\($0)" },
            sources: ["SlopUsage/Stats/Core", "SlopUsageTool"],
            linkerSettings: [.linkedLibrary("Ws2_32", .when(platforms: [.windows]))]
        ),
        .testTarget(
            name: "SlopUsageToolTests",
            dependencies: ["SlopUsageTool"],
            path: "Tests/SlopUsageTests/StatsCore"
        )
    ]
) }

var appPackage: Package { Package(
    name: "SlopUsage",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "SlopUsage", targets: ["SlopUsageApp"]),
        .executable(name: "slopusage-cli", targets: ["SlopUsageCLI"])
    ],
    dependencies: dependencies,
    targets: [
        .target(
            name: "SlopUsage",
            dependencies: [
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Sparkle", package: "Sparkle"),
                sqlite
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
) }

let package = buildsTool ? toolPackage : appPackage
