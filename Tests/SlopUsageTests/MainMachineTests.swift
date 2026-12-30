import XCTest
@testable import SlopUsage

/// A Mac and the main machine the user chose, which is another Mac here. What the tool does as one is in
/// `MainMachineRoleTests`.
@MainActor
final class MainMachineTests: XCTestCase {
    private static let main = "studio.t.ts.net", mac = "laptop.t.ts.net"

    @MainActor
    private final class Network {
        var containers: [String: AppContainer] = [:]
        var off: Set<String> = []
        /// What the tool answers a handover with, for a machine that isn't here.
        var handover: Int?
        var handedOver: [MainHandover] = []

        func send(_ request: URLRequest) async -> MachineDirectory.Answer? {
            guard let host = request.url?.host(), !off.contains(host) else { return nil }
            if request.url?.path() == MachineServer.mainPath, let handover {
                handedOver += request.httpBody.flatMap { try? JSONDecoder().decode(MainHandover.self, from: $0) }.map { [$0] } ?? []
                return .init(status: handover)
            }
            guard let container = containers[host] else { return nil }
            switch request.url?.path() {
            case MachineServer.shelfPath: return container.stats.sharing.shelf.answer(request.httpBody!).map { .init(status: 200, body: $0) }
            case MachineServer.joinPath: return container.signIns.answerJoin(request.httpBody!, from: "laptop").map { .init(status: Int($0.status.prefix(3))!, body: $0.body) }
            case MachineServer.limitsPath:
                return container.sharedLimits(refreshing: request.httpMethod == "POST").map { .init(status: 200, body: $0) } ?? .init(status: 501)
            default: return nil
            }
        }
    }

    private let network = Network()
    private let http = ClaudeFixtures.anthropic()

    private func temporaryFile() -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/file.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        return file
    }

    private func login(_ identity: String) -> AccountCredential {
        .oauth(OAuthTokens(accessToken: "token-a", extras: [OAuthTokens.identityKey: identity]))
    }

    private func makeMac(_ host: String, http: any HTTPClient) -> AppContainer {
        let defaults = isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault())
        let shelf = SignInShelf(fileURL: temporaryFile())
        let network = network
        let others = [Self.main, Self.mac, "server.t.ts.net"].filter { $0 != host }
        let container = AppContainer(
            accounts: accounts, defaults: defaults, http: http,
            sharing: MachineSharing(defaults: defaults, directory: MachineDirectory(fileURL: temporaryFile(), network: { nil }, fetch: { _ in nil }), shelf: shelf) { _ in nil },
            signIns: SignInSharing(accounts: accounts, shelf: shelf, defaults: defaults, keys: .memory(), network: {
                .init(own: host, others: others, trusted: others)
            }, fetch: { await network.send($0) }, pause: { _ in try? await Task.sleep(for: .milliseconds(5)) })
        )
        network.containers[host] = container
        return container
    }

    /// Two Macs that share one Claude account each signed in to by itself, so its ID differs.
    private func makePair() async throws -> (main: AppContainer, mac: AppContainer, mainID: String, macID: String) {
        let refused = RoutingHTTPClient { _ in .status(500) }
        let main = makeMac(Self.main, http: refused), mac = makeMac(Self.mac, http: http)
        let mainID = try main.accounts.add(kind: .claude, label: "Work", credential: login("me")).cardID
        main.signIns.turnOn()
        try await waitUntil { main.signIns.isOn }
        main.signIns.makeCode()
        let macID = try mac.accounts.add(kind: .claude, label: "Work", credential: login("me")).cardID
        mac.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { mac.signIns.isOn }
        await mac.signIns.sync()
        try await waitUntil { mac.dataStore.refreshingProviderIDs.isEmpty }
        XCTAssertNotEqual(mainID, macID)
        return (main, mac, mainID, macID)
    }

    private func reading(_ id: String, used: Double, at date: Date = Date()) -> ProviderSnapshot {
        ProviderSnapshot(providerID: id, displayName: "Claude", plan: "Max", lines: [.percent("Session", used)], refreshedAt: date)
    }

    private func used(_ container: AppContainer, _ id: String) -> Double? {
        guard case .progress(_, let used, _, _, _, _)? = container.dataStore.snapshots[id]?.line(label: "Session") else { return nil }
        return used
    }

    private func usageReads() -> Int { http.requests.count { $0.url.path == "/api/oauth/usage" && !$0.isClaudeResetGrantsCheck } }

    private let studio = MainMachine(host: main, name: "Studio", os: "macOS")

    func testAnAccountIsReadOnceByTheMainMachineAndByTheMacWhenThatIsOff() async throws {
        let (main, mac, mainID, macID) = try await makePair()
        await mac.signIns.choose(studio)
        await main.signIns.sync()
        XCTAssertEqual(main.signIns.main, studio, "every device learns the choice")

        main.dataStore.store(reading(mainID, used: 71), for: mainID)
        let before = usageReads()
        await mac.dataStore.refresh(providerID: macID, force: true)
        XCTAssertEqual(used(mac, macID), 71)
        XCTAssertEqual(mac.dataStore.snapshots[macID]?.providerID, macID)
        XCTAssertEqual(usageReads(), before, "the Mac didn't ask Claude")
        XCTAssertEqual(mac.mainLimits.isAnswering, true)

        network.off = [Self.main]
        let limits = MainLimits(signIns: mac.signIns, fetch: { [network] in await network.send($0) })
        let missing = await limits.reading(of: mac.accounts.accounts[0], forced: false)
        XCTAssertNil(missing)
        XCTAssertEqual(limits.isAnswering, false)
    }

    func testAnOldReadingOrAMainMachineThatIsThisOneIsNotUsed() async throws {
        let (main, mac, mainID, macID) = try await makePair()
        await mac.signIns.choose(studio)
        main.dataStore.store(reading(mainID, used: 71, at: Date(timeIntervalSinceNow: -8 * 60)), for: mainID)
        let before = usageReads()
        await mac.dataStore.refresh(providerID: macID, force: true)
        XCTAssertEqual(used(mac, macID), 42, "it read the account itself")
        XCTAssertEqual(usageReads(), before + 1)

        await main.signIns.sync()
        main.dataStore.store(reading(mainID, used: 71), for: mainID)
        let own = await main.mainLimits.reading(of: main.accounts.accounts[0], forced: false)
        XCTAssertNil(own, "the main machine asks nobody")
    }

    func testAResetUsedHereIsNotUndoneByAReadingFromBefore() async throws {
        let account = Account(kind: .claude, label: "Work")
        let vault = InMemoryCredentialVault()
        try vault.save(login("me"), for: account.id)
        let http = ClaudeFixtures.anthropic(claim: { _ in .json(#"{"result":"reset","resets_left":0,"cleared":["five_hour"]}"#) })
        let clock = TestClock(Date())
        let runtime = AccountProviderRuntime(account: account, vault: vault, http: http, now: { clock.now })
        let stale = reading(account.cardID, used: 99)
        runtime.mainReading = { _, _ in
            var snapshot = stale
            snapshot.refreshedAt = clock.now
            snapshot.resetGrants = ClaudeResetGrantStatus(eligible: true, grants: [.init(id: "g", resetsLeft: 1, clears: [])])
            return snapshot
        }
        func usedNow() async throws -> Double? {
            guard case .progress(_, let used, _, _, _, _)? = try await runtime.refresh().get().line(label: "Session") else { return nil }
            return used
        }
        let first = try await usedNow()
        XCTAssertEqual(first, 99)

        let outcome = await runtime.claimReset(.claudeGrant("g"), requestID: "request")
        XCTAssertEqual(outcome, .success, "a reading from the main machine is enough to use a reset")
        clock.set(clock.now + 10)
        let after = try await usedNow()
        XCTAssertEqual(after, 42)
        clock.set(clock.now + 2 * 60 * 60)
        let later = try await usedNow()
        XCTAssertEqual(later, 99)
    }

    func testAMachineThatRunsTheToolGetsTheKeyWhenTheUserChoosesIt() async throws {
        let (_, mac, _, _) = try await makePair()
        let server = MainMachine(host: "server.t.ts.net", name: "Server", os: "linux")

        await mac.signIns.choose(server)
        XCTAssertEqual(mac.signIns.mainProblem, "Server didn’t answer.")
        network.handover = 404
        await mac.signIns.choose(server)
        XCTAssertEqual(mac.signIns.mainProblem, "Update SlopUsage on Server first.")
        XCTAssertNil(mac.signIns.main, "one that can't be it isn't chosen")
        XCTAssertEqual(network.handedOver.count, 1)

        network.handover = 200
        await mac.signIns.choose(server)
        XCTAssertNil(mac.signIns.mainProblem)
        XCTAssertEqual(mac.signIns.main, server)
        XCTAssertEqual(network.handedOver.last?.key, mac.signIns.key?.data)

        mac.setSharing(false)
        XCTAssertNil(mac.signIns.main)
        XCTAssertFalse(mac.signIns.isOn)
    }

    func testUsageTheProvidersReportToTheMainMachineIsKeptUnderTheAccountHere() async throws {
        let (main, mac, mainID, macID) = try await makePair()
        let day = PersistedAPIDay(day: "2026-12-01", provider: .claude, accountID: mainID, totals: .init(tokens: .init(uncachedInput: 5, output: 0), requests: 1), byModel: [:])
        await main.stats.apiHistoryStore.record([day])
        await mac.signIns.choose(studio)
        var limits = try JSONDecoder().decode(SharedLimits.self, from: XCTUnwrap(main.sharedLimits(refreshing: false)))
        limits.apiHistory = LossyArray([day, day.with(accountID: "claude-unknown")])
        mac.mainLimits.didRead(limits)
        try await waitUntil { mac.stats.apiHistory.contains(day.with(accountID: macID)) }
        XCTAssertFalse(mac.stats.apiHistory.contains { $0.accountID == "claude-unknown" })
        await mac.stats.apiHistoryStore.clear()
    }
}
