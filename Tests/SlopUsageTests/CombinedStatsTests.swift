import XCTest
@testable import SlopUsage

@MainActor
final class CombinedStatsTests: XCTestCase {
    private func record(_ id: String, chat: String, tokens: Int) -> StatsRecord {
        StatsRecord(
            provider: .claude, timestampMs: Int64(Date().timeIntervalSince1970 * 1_000), model: "claude-opus-4-6", sessionId: chat,
            tokens: TokenCounts(uncachedInput: tokens), dedupeKey: id
        )
    }

    private func makeSharing(_ defaults: UserDefaults, sharing records: [StatsRecord]) throws -> MachineSharing {
        let body = try JSONEncoder().encode(MachineUsage(records: records))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/machines.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let peer = Tailscale.Peer(id: "n2", name: "server", host: "server.tail1.ts.net", os: "linux", isOnline: true)
        let status = Tailscale.Status(address: "100.64.0.1", userID: 7, isTagged: false, peers: [peer])
        let directory = MachineDirectory(fileURL: file, network: { status }, fetch: { _ in .init(status: 200, tag: "\"t\"", body: body) })
        return MachineSharing(defaults: defaults, directory: directory, makeServer: { _ in nil })
    }

    func testStatsShowsAllMachinesOrTheOneTheUserPicksUntilSharingIsOff() async throws {
        let defaults = isolatedDefaults()
        let synced = record("a", chat: "synced", tokens: 1_000)
        let sharing = try makeSharing(defaults, sharing: [synced, record("b", chat: "server only", tokens: 500)])
        let stats = StatsStore(defaults: defaults, sharing: sharing)
        stats.loadSynthetic(records: [synced, record("c", chat: "mac only", tokens: 20)])

        XCTAssertFalse(sharing.isEnabled, "nothing is shared until the user turns it on")
        XCTAssertTrue(stats.otherMachines.isEmpty)
        XCTAssertEqual(stats.snapshot.tokens.total, 1_020)

        sharing.setEnabled(true)
        try await waitUntil { !stats.otherMachines.isEmpty }
        XCTAssertEqual(stats.snapshot.tokens.total, 1_520, "the synced chat counts once")
        XCTAssertEqual(stats.snapshot.totalSessions, 3)

        stats.scope = .thisMac
        XCTAssertEqual(stats.snapshot.tokens.total, 1_020)
        stats.scope = .machine("n2")
        XCTAssertEqual(stats.snapshot.tokens.total, 1_500)
        XCTAssertEqual(defaults.enumValue(forKey: StatsStore.scopeKey, default: StatsScope.thisMac), .machine("n2"), "the choice is saved")
        stats.scope = .allMachines
        XCTAssertEqual(stats.snapshot.tokens.total, 1_520)

        sharing.setLeftOut(true, sharing.machines[0])
        XCTAssertTrue(stats.otherMachines.isEmpty)
        XCTAssertEqual(stats.snapshot.tokens.total, 1_020)
        XCTAssertEqual(try makeSharing(defaults, sharing: []).leftOut, ["n2"], "the choice is saved")
        sharing.setLeftOut(false, sharing.machines[0])
        XCTAssertEqual(stats.snapshot.tokens.total, 1_520)

        stats.scope = .machine("n2")
        sharing.setEnabled(false)
        XCTAssertEqual(stats.scope, .allMachines, "a machine that is gone can't stay picked")
        XCTAssertTrue(stats.otherMachines.isEmpty)
        XCTAssertEqual(stats.snapshot.tokens.total, 1_020)
    }

    func testAConnectedIPhoneShowsUntilItLeavesOrIsNotUsedForAMonth() throws {
        let defaults = isolatedDefaults()
        let sharing = try makeSharing(defaults, sharing: [])
        sharing.heard(from: "iphone")
        XCTAssertTrue(sharing.phones.isEmpty, "nothing is shared yet")

        sharing.setEnabled(true)
        sharing.heard(from: "iphone")
        sharing.heard(from: "ipad")
        XCTAssertEqual(sharing.phones.map(\.name), ["ipad", "iphone"])
        XCTAssertEqual(try makeSharing(defaults, sharing: []).phones.map(\.name), ["ipad", "iphone"], "it stays while it is away")
        sharing.heard(from: "ipad", isLeaving: true)
        XCTAssertEqual(sharing.phones.map(\.name), ["iphone"])

        let old = ConnectedPhone(name: "old", seenAt: Date(timeIntervalSinceNow: -31 * 24 * 60 * 60))
        defaults.set(try JSONEncoder().encode(sharing.phones + [old]), forKey: MachineSharing.phonesKey)
        XCTAssertEqual(try makeSharing(defaults, sharing: []).phones.map(\.name), ["iphone"])

        sharing.setEnabled(false)
        XCTAssertTrue(sharing.phones.isEmpty)
    }
}
