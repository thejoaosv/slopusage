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
    .package(url: "https://github.com/swiftlang/swift-toolchain-sqlite", from: "1.0.0"),
    // CryptoKit for Linux and Windows.
    .package(url: "https://github.com/apple/swift-crypto", from: "4.0.0")
]
let sqlite = Target.Dependency.product(
    name: "SwiftToolchainCSQLite", package: "swift-toolchain-sqlite", condition: .when(platforms: [.linux, .windows])
)

let crypto = Target.Dependency.product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux, .windows]))

// What the main machine keeps the accounts and checks their limits with, from the app's own code.
let limitSources = [
    "Models": [
        "Account", "AccountInitials", "BurningFast", "CLIProxyHub", "HistoryRow", "LimitResourceDescriptor", "MenuBarLimit", "MetricKind",
        "MetricLine", "MetricValue", "PriorityLimits", "Provider", "ProviderSnapshot", "ResetDisplayMode", "UnifiedAccounts", "UsageHistory", "WidgetData",
        "WidgetDescriptor", "WidgetDisplayMode"
    ],
    "Phone": ["SharedAccounts", "SharedLimits"],
    "Services": [
        "AccountCredentialVault", "CLIRefresh", "HTTPClient", "HubKeyVault", "OAuthLoginSupport", "ProviderLogin", "ProxyConfig", "RenewableLogins",
        "ResetClaimService"
    ],
    "Sharing": ["AntigravitySignInProtocol", "AntigravitySignInServer", "MainMachine", "SharedSignIn", "SignInJoining", "SignInSharing"],
    "Stats": ["PersistedProviderHistoryStore"],
    "Stores": [
        "AccountStore", "LayoutStoreModels", "LogLevelSetting", "ProviderRefreshDeadline", "ProviderSnapshotCache", "RefreshBackoff",
        "RefreshSetting", "TimeFormatSetting", "UserDefaults+Settings", "WidgetDataStore", "WidgetRegistry"
    ],
    "Support": ["AppInfo", "AppLog", "Formatters", "LogRedaction", "MetricFormatter", "MetricPeriod", "Pace", "PaceNotificationLogic", "ProviderParse"],
    "Views": ["DashboardFamilies"]
].flatMap { folder, files in files.map { "SlopUsage/\(folder)/\($0).swift" } }.sorted()

let limitTests = [
    "TestDoubles", "AmpProviderTests", "AntigravityCLITests", "AntigravityUsageMapperTests", "CapyUsageClientTests", "ClaudeFixtures", "ClaudePlanTests",
    "CodexUsageClientAndMapperTests", "CodexUsageHistoryTests", "CodexWindowClassificationTests",
    "CopilotUsageMapperTests", "CursorFixtures", "CursorTeamPoolTests", "CursorUsageHistoryTests",
    "DevinUsageMapperTests", "GrokUsageMapperTests", "MuseProviderTests", "OAuthRefreshPersistenceTests", "OllamaUsageHistoryTests",
    "OpenCodeUsageMapperTests", "ProviderParseTests", "SecondaryReadCadenceTests", "SignInSharingTests", "UnauthorizedUsageReadTests", "UsageHistoryTests", "ZAIUsageMapperTests"
]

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
            dependencies: [sqlite, crypto],
            path: "Sources",
            exclude: ["Devin/DevinLogin", "ProviderCatalog", "Vercel/VercelLogin"]
                .map { "SlopUsage/Providers/\($0).swift" },
            sources: ["SlopUsage/Stats/Core", "SlopUsage/Providers", "SlopUsageTool"] + limitSources,
            linkerSettings: [.linkedLibrary("Ws2_32", .when(platforms: [.windows]))]
        ),
        .testTarget(
            name: "SlopUsageToolTests",
            dependencies: ["SlopUsageTool"],
            path: "Tests/SlopUsageTests",
            sources: ["StatsCore"] + limitTests.map { "\($0).swift" },
            // The app's own tests, which know this code as SlopUsage.
            swiftSettings: [.define("SLOPUSAGE_TOOL"), .unsafeFlags(["-module-alias", "SlopUsage=SlopUsageTool"])]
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
