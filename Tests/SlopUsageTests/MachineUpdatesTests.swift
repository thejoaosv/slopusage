import XCTest
@testable import SlopUsage

@MainActor
final class MachineUpdatesTests: XCTestCase {
    /// The other machines, by host: the version each runs and how it takes an update.
    private actor Network {
        enum Behavior { case updates, cannot, silent, stuck }
        let machines: [String: Behavior]
        private var updated: Set<String> = []

        init(_ machines: [String: Behavior]) { self.machines = machines }

        func answer(_ request: URLRequest) -> MachineDirectory.Answer? {
            let host = request.url!.host()!
            let behavior = machines[host]!
            guard request.httpMethod == "POST" else {
                return .init(status: request.url!.path() == MachineServer.updatePath ? 200 : 503, version: updated.contains(host) ? "2.0.0" : "1.0.0")
            }
            switch behavior {
            case .updates: updated.insert(host); return .init(status: 202)
            case .stuck: return .init(status: 202)
            case .cannot: return .init(status: 501)
            case .silent: return nil
            }
        }
    }

    private func makeUpdates(_ machines: [String: Network.Behavior], currentVersion: String = "1.0.0") async throws -> (MachineUpdates, MachineSharing) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/machines.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let peers = machines.keys.map { Tailscale.Peer(id: $0, name: $0, host: $0, os: "linux", isOnline: true) }
        let status = Tailscale.Status(address: "100.64.0.1", userID: 7, isTagged: false, peers: peers)
        let network = Network(machines)
        let sharing = MachineSharing(
            defaults: isolatedDefaults(), directory: MachineDirectory(fileURL: file, network: { status }, fetch: { await network.answer($0) }),
            makeServer: { _ in nil }
        )
        let updates = MachineUpdates(sharing: sharing, currentVersion: currentVersion, pollInterval: .milliseconds(5), patience: .milliseconds(200)) { "2.0.0" }
        sharing.setEnabled(true)
        try await waitUntil { sharing.machines.count == machines.count }
        await updates.check()
        return (updates, sharing)
    }

    func testUpdateAllUpdatesEveryMachineThenThisMac() async throws {
        let (updates, sharing) = try await makeUpdates(["a": .updates, "b": .updates])
        var phasesAtRestart: [String: MachineUpdates.Phase]?
        var fail: ((String) -> Void)?
        updates.canUpdateThisMac = { true }
        updates.updateThisMac = {
            phasesAtRestart = updates.phases
            fail = $0
        }
        XCTAssertEqual(updates.outdated.map(\.id), ["a", "b"])
        XCTAssertTrue(updates.isThisMacOutdated)

        await updates.updateAll()
        XCTAssertEqual(phasesAtRestart, [:], "this Mac restarts only after the others are done")
        XCTAssertEqual(updates.thisMacPhase, .updating)
        XCTAssertEqual(sharing.machines.map(\.version), ["2.0.0", "2.0.0"])
        XCTAssertTrue(updates.outdated.isEmpty)

        fail?("No space")
        XCTAssertEqual(updates.thisMacPhase, .failed("No space"))
    }

    func testAMachineThatFailsSaysWhyAndDoesNotStopTheOthers() async throws {
        let (updates, _) = try await makeUpdates(["cannot": .cannot, "fine": .updates, "silent": .silent, "stuck": .stuck], currentVersion: "2.0.0")
        updates.canUpdateThisMac = { true }
        updates.updateThisMac = { _ in XCTFail("this Mac is up to date") }
        await updates.updateAll()
        XCTAssertEqual(updates.phases.keys.sorted(), ["cannot", "silent", "stuck"])
        XCTAssertFalse(updates.phases.values.contains(.updating))
        XCTAssertFalse(updates.isRunning)
        XCTAssertNil(updates.thisMacPhase)
    }

    func testADevelopmentCopyNeverOffersToUpdateItself() async throws {
        let (updates, _) = try await makeUpdates(["a": .updates])
        updates.hasFoundUpdate = { true }
        XCTAssertFalse(updates.isThisMacOutdated)
    }
}
