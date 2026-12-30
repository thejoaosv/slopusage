import SwiftUI

// What the shared code asks for that only a computer has: agents' log files and the Antigravity CLI.

/// An iPhone has no coding agents, so its Stats come from the user's computers.
actor StatsScannerActor {
    struct ScanOutput: Sendable {
        let records: [StatsRecord]
        let sources: [StatsSourceReport]
    }

    func scanAll(ignoreCache: Bool = false) -> ScanOutput { ScanOutput(records: [], sources: []) }
}

/// Antigravity signs in through its own command, so its accounts come from the Mac.
struct AntigravityCLI: Sendable {
    private static let unavailable = ProviderError.unavailable("Add Antigravity on your Mac. It appears here once this iPhone is connected.")

    func create(profile: UUID) throws { throw Self.unavailable }
    func markPending(_ id: UUID) throws { throw Self.unavailable }
    func accept(_ id: UUID) throws {}
    func remove(profile: UUID) throws {}
    func usage(profile: UUID) async throws -> Data { throw Self.unavailable }
    func signIn(
        profile: UUID, prompt: @Sendable (LoginPrompt) async -> Void, pastedCode: AsyncStream<String>
    ) async throws -> Data { throw Self.unavailable }
}

/// Privacy Mode's signal: the screen is being recorded, mirrored or shared.
@MainActor
enum ScreenCaptureProbe {
    static func isScreenCaptured() -> Bool {
        #if WIDGETS
        false
        #else
        UIApplication.shared.connectedScenes.contains { ($0 as? UIWindowScene)?.traitCollection.sceneCaptureState == .active }
        #endif
    }

    static func installChangeNotifications(_ onChange: @escaping @Sendable () -> Void) {}
}

#if SLOPUSAGE_DEVELOPMENT
enum DevelopmentDataMode {
    static let demoBundleID = "com.thejoaosv.slopusage.mobile.demo"
}
#endif
