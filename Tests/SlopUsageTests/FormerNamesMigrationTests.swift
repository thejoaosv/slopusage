import XCTest
@testable import SlopUsage

@MainActor
final class FormerNamesMigrationTests: XCTestCase {
    private struct Refused: Error {}

    func testMovesSettingsStatsAndOnlyThisAppsSecretsOnce() throws {
        let defaults = isolatedDefaults()
        let support = FileManager.default.temporaryDirectory.appending(path: "former-names-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: support) }
        let stats = support.appending(path: "OpenUsage/Stats")
        try FileManager.default.createDirectory(at: stats, withIntermediateDirectories: true)
        try Data("cache".utf8).write(to: stats.appending(path: "scan-cache-v1.json"))
        try Data().write(to: support.appending(path: "OpenUsage/theirs"))

        let account = UUID(), hub = UUID()
        defaults.set(Data(#"[{"id":"\#(account.uuidString)","kind":"from-the-future"}]"#.utf8), forKey: AccountStore.storageKey)
        defaults.set(Data(#"[{"id":"\#(hub.uuidString)"}]"#.utf8), forKey: AccountStore.hubsStorageKey)
        defaults.set("old", forKey: "openusage.layout.v3")
        defaults.set("old", forKey: "openusage.kept")
        defaults.set("new", forKey: "slopusage.kept")

        // A refused Keychain move is tried again on the next launch.
        FormerNamesMigration.run(defaults: defaults, support: support) { _, _, _ in throw Refused() }
        XCTAssertFalse(defaults.bool(forKey: FormerNamesMigration.doneKey))

        var moved: [String] = []
        for _ in 0..<2 {
            FormerNamesMigration.run(defaults: defaults, support: support) { id, from, to in moved.append("\(id) \(from) \(to)") }
        }
        XCTAssertEqual(moved, [
            "\(account) com.robinebers.openusage.accounts com.thejoaosv.slopusage.accounts",
            "\(hub) com.robinebers.openusage.cliproxy-hubs com.thejoaosv.slopusage.cliproxy-hubs"
        ])
        XCTAssertEqual(defaults.string(forKey: "slopusage.layout.v3"), "old")
        XCTAssertEqual(defaults.string(forKey: "slopusage.kept"), "new")
        XCTAssertNil(defaults.object(forKey: "openusage.layout.v3"))
        XCTAssertEqual(try String(contentsOf: support.appending(path: "SlopUsage/Stats/scan-cache-v1.json"), encoding: .utf8), "cache")
        XCTAssertTrue(FileManager.default.fileExists(atPath: support.appending(path: "OpenUsage/theirs").path))
    }
}
