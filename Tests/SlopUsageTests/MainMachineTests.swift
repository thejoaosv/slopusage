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
                return container.sharedLimits(refreshing: request.httpMethod == "POST", body: request.httpBody ?? Data())
                    .map { .init(status: 200, body: $0) } ?? .init(status: 501)
            case MachineServer.antigravityPath:
                return container.stats.sharing.antigravity(request.httpBody ?? Data())
                    .map { .init(status: Int($0.status.prefix(3))!, body: $0.body) } ?? .init(status: 501)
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

    private func makeMac(_ host: String, http: any HTTPClient, now: @escaping () -> Date = Date.init) -> AppContainer {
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
            }, fetch: { await network.send($0) }, now: now, pause: { _ in try? await Task.sleep(for: .milliseconds(5)) }),
            now: now, mainPollInterval: .milliseconds(10), remoteAntigravityURL: temporaryFile()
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

    func testAResetClaimUpdatesTheMainMachineImmediatelyAndFallsBackWhenOff() async throws {
        let account = Account(kind: .claude, label: "Work")
        let vault = InMemoryCredentialVault()
        try vault.save(login("me"), for: account.id)
        let http = ClaudeFixtures.anthropic(claim: { _ in .json(#"{"result":"reset","resets_left":0,"cleared":["five_hour"]}"#) })
        let clock = TestClock(Date())
        let runtime = AccountProviderRuntime(account: account, vault: vault, http: http, now: { clock.now })
        let afterResetCalls = TestSwitch(0)
        let mainOnline = TestSwitch(true)
        let mainUsed = TestSwitch(99.0)
        runtime.mainReading = { _, _, afterReset in
            if afterReset {
                afterResetCalls.value += 1
                mainUsed.value = 0
            }
            guard mainOnline.value else { return nil }
            var snapshot = self.reading(account.cardID, used: mainUsed.value, at: clock.now)
            snapshot.resetGrants = ClaudeResetGrantStatus(
                eligible: true,
                grants: [.init(id: "g", resetsLeft: afterResetCalls.value > 0 ? 0 : 1, clears: [])]
            )
            return snapshot
        }
        func usedNow() async throws -> Double? {
            guard case .progress(_, let used, _, _, _, _)? = try await runtime.refresh().get().line(label: "Session") else { return nil }
            return used
        }
        let first = try await usedNow()
        XCTAssertEqual(first, 99)

        // With the main machine on, claiming a reset refreshes the main machine right away.
        let outcome = await runtime.claimReset(.claudeGrant("g"), requestID: "request")
        XCTAssertEqual(outcome, .success, "a reading from the main machine is enough to use a reset")
        runtime.markResetClaimed()
        clock.set(clock.now + 10)
        let after = try await usedNow()
        XCTAssertEqual(afterResetCalls.value, 1)
        XCTAssertEqual(after, 0, "the device gets the updated post-reset reading straight from the main machine")
        XCTAssertEqual(runtime.claudeResetGrants(runtime.claude.session)?.grants.first?.resetsLeft, 0)

        // When the main machine is off, the device reads locally and resumes using the main machine as soon as it returns with a newer reading (no 1-hour lockout).
        mainOnline.value = false
        clock.set(clock.now + 10)
        let offlineRead = try await usedNow()
        XCTAssertEqual(offlineRead, 42)
        mainOnline.value = true
        mainUsed.value = 12
        clock.set(clock.now + 10)
        let backOnline = try await usedNow()
        XCTAssertEqual(backOnline, 12, "resumes using main machine immediately once it has a newer reading")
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
        mac.mainLimits.didRead(limits, Date())
        try await waitUntil { mac.stats.apiHistory.contains(day.with(accountID: macID)) }
        XCTAssertFalse(mac.stats.apiHistory.contains { $0.accountID == "claude-unknown" })
        await mac.stats.apiHistoryStore.clear()
    }

    func testZAIReadsThroughMainMachineAndClaimsResetsWithImmediateMainRefresh() async throws {
        let resetsRemaining = TestSwitch(1)
        let sessionUsed = TestSwitch(80)
        let macZAIRequests = TestSwitch(0)
        let zaiServerHTTP = RoutingHTTPClient { request in
            if request.url.path.contains("/quota/limit") {
                return .json("""
                {"success":true,"data":{"limits":[
                  {"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":\(sessionUsed.value),"nextResetTime":1900000000000},
                  {"type":"TOKENS_LIMIT","unit":6,"number":1,"percentage":20,"nextResetTime":1900500000000}
                ]}}
                """)
            }
            if request.url.path.contains("/customer-package-reset/list") {
                let record = resetsRemaining.value > 0
                    ? #"[{"recordId":42,"expireTime":"2030-01-01 00:00:00","grantType":"BONUS","available":true}]"#
                    : "[]"
                return .json(#"{"success":true,"data":{"fiveHourResets":\#(record),"weekResets":[]}}"#)
            }
            if request.url.path.contains("/subscription") {
                return .json(#"{"success":true,"data":{"planName":"GLM Coding Pro"}}"#)
            }
            return .status(404)
        }
        let zaiMacHTTP = RoutingHTTPClient { request in
            macZAIRequests.value += 1
            if request.url.path.contains("/customer-package-reset/list") {
                return .json(#"{"success":true,"data":{"fiveHourResets":[{"recordId":42,"expireTime":"2030-01-01 00:00:00","grantType":"BONUS","available":true}],"weekResets":[]}}"#)
            }
            if request.url.path.contains("/customer-package-reset/use") {
                resetsRemaining.value = 0
                sessionUsed.value = 0
                return .json(#"{"success":true}"#)
            }
            return .status(500)
        }

        let main = makeMac(Self.main, http: zaiServerHTTP)
        let mac = makeMac(Self.mac, http: zaiMacHTTP)
        let mainID = try main.accounts.add(kind: .zai, label: "Z.ai", credential: .apiKey("zai-secret")).cardID
        main.signIns.turnOn()
        try await waitUntil { main.signIns.isOn }
        main.signIns.makeCode()
        mac.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { mac.signIns.isOn }
        await mac.signIns.sync()
        try await waitUntil { mac.accounts.accounts.count == 1 }
        let macID = mac.accounts.accounts[0].cardID

        await mac.signIns.choose(studio)
        await main.signIns.sync()
        await main.dataStore.refresh(providerID: mainID, force: true, rereadHourly: true)
        XCTAssertEqual(main.dataStore.snapshots[mainID]?.zaiResets?.count, 1)

        // Mac reads Z.ai from the main machine without calling Z.ai itself.
        macZAIRequests.value = 0
        await mac.dataStore.refresh(providerID: macID, force: true)
        XCTAssertEqual(macZAIRequests.value, 0, "Z.ai should be read from the main machine")
        XCTAssertEqual(used(mac, macID), 80)
        let service = try XCTUnwrap(mac.resetClaim(for: macID))
        let item = try XCTUnwrap(service.items.first, "Mac can claim a Z.ai reset using the records from the main machine")

        // Claiming the reset executes on the tapping device and immediately refreshes the main machine.
        let outcome = await service.claim(item, requestID: "req-zai-1")
        XCTAssertEqual(outcome, .success)
        try await waitUntil {
            self.used(mac, macID) == 0 && self.used(main, mainID) == 0
        }
        XCTAssertEqual(main.dataStore.snapshots[mainID]?.zaiResets?.count, 0, "main machine reread Z.ai resets right away")
        XCTAssertEqual(mac.dataStore.snapshots[macID]?.zaiResets?.count, 0)
    }

    func testClaudeResetClaimBypassesMainMachinesGrantsCooldown() async throws {
        let grantsLeft = TestSwitch(1)
        let grantsReads = TestSwitch(0)
        let sessionUsed = TestSwitch(90.0)
        let mainHTTP = RoutingHTTPClient { request in
            if request.isClaudeResetGrantsCheck {
                grantsReads.value += 1
                return ClaudeFixtures.grants(resetsLeft: grantsLeft.value, endsAt: Date().addingTimeInterval(3_600))
            }
            if request.url.path == "/api/oauth/usage" {
                return .json(#"{"five_hour":{"utilization":\#(sessionUsed.value),"resets_at":"2030-01-01T05:00:00Z"}}"#)
            }
            if request.url.path == "/api/oauth/profile" {
                return .json(#"{"account":{"uuid":"u1"},"organization":{"uuid":"\#(ClaudeFixtures.orgUUID)","organization_type":"claude_max"}}"#)
            }
            return .status(404)
        }
        let macHTTP = ClaudeFixtures.anthropic(claim: { _ in
            grantsLeft.value = 0
            sessionUsed.value = 0
            return .json(#"{"result":"reset","resets_left":0,"cleared":["five_hour"]}"#)
        })

        let main = makeMac(Self.main, http: mainHTTP)
        let mac = makeMac(Self.mac, http: macHTTP)
        let mainID = try main.accounts.add(kind: .claude, label: "Work", credential: login("me")).cardID
        main.signIns.turnOn()
        try await waitUntil { main.signIns.isOn }
        main.signIns.makeCode()
        mac.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { mac.signIns.isOn }
        await mac.signIns.sync()
        try await waitUntil { mac.accounts.accounts.count == 1 }
        let macID = mac.accounts.accounts[0].cardID

        await mac.signIns.choose(studio)
        await main.signIns.sync()
        // Main machine reads usage and reset grants just now (so it is well inside the 15-minute cooldown).
        await main.dataStore.refresh(providerID: mainID, force: true, rereadHourly: true)
        XCTAssertEqual(grantsReads.value, 1)

        await mac.dataStore.refresh(providerID: macID, force: true)
        XCTAssertEqual(used(mac, macID), 90)
        let service = try XCTUnwrap(mac.resetClaim(for: macID))
        let item = try XCTUnwrap(service.items.first)

        // Claiming on Mac tells main machine to recheck immediately, bypassing Claude's 15-minute grants cooldown.
        let outcome = await service.claim(item, requestID: "req-claude-1")
        XCTAssertEqual(outcome, .success)
        try await waitUntil {
            grantsReads.value == 2 && self.used(main, mainID) == 0 && self.used(mac, macID) == 0
        }
        XCTAssertEqual(main.dataStore.snapshots[mainID]?.resetGrants?.grants.first?.resetsLeft, 0)
        XCTAssertEqual(mac.dataStore.snapshots[macID]?.resetGrants?.grants.first?.resetsLeft, 0)
    }

    func testAntigravityFallbackOrderMainThenLocalThenPeerThenCached() async throws {
        let clock = TestClock(Date())
        let peerHost = "server.t.ts.net"
        let main = makeMac(Self.main, http: http, now: { clock.now })
        let mac = makeMac(Self.mac, http: http, now: { clock.now })
        let peer = makeMac(peerHost, http: http, now: { clock.now })

        let email = "dev@example.com"
        let mainProfile = AntigravityProfile(id: UUID(), email: email)
        let macProfile = AntigravityProfile(id: UUID(), email: email)
        let peerProfile = AntigravityProfile(id: UUID(), email: email)

        let mainID = try main.accounts.add(kind: .antigravity, label: email, credential: .antigravity(mainProfile)).cardID
        let macID = try mac.accounts.add(kind: .antigravity, label: email, credential: .antigravity(macProfile)).cardID
        let peerID = try peer.accounts.add(kind: .antigravity, label: email, credential: .antigravity(peerProfile)).cardID

        main.signIns.turnOn()
        try await waitUntil { main.signIns.isOn }
        main.signIns.makeCode()
        mac.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { mac.signIns.isOn }
        main.signIns.makeCode()
        peer.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { peer.signIns.isOn }
        await mac.signIns.choose(studio)
        mac.extraPeerMachines = { [(peerHost, "Peer")] }

        func agySnapshot(_ id: String, profile: UUID, used: Double, at date: Date) -> ProviderSnapshot {
            var snap = ProviderSnapshot(providerID: id, displayName: "Antigravity", lines: [.percent("Session", used)], refreshedAt: date)
            snap.antigravityProfileID = profile
            return snap
        }

        main.dataStore.store(agySnapshot(mainID, profile: mainProfile.id, used: 15, at: clock.now), for: mainID)
        peer.dataStore.store(agySnapshot(peerID, profile: peerProfile.id, used: 55, at: clock.now), for: peerID)

        let macRuntime = try XCTUnwrap(mac.dataStore.providersByID[macID] as? AccountProviderRuntime)
        let localCalls = TestSwitch(0)
        let localShouldFail = TestSwitch(false)
        macRuntime.antigravityUsage = { _ in
            localCalls.value += 1
            if localShouldFail.value { throw ProviderError.unavailable("local agy unavailable") }
            return Data(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.65}]}]}}}"#.utf8)
        }

        // 1. Main machine first (no local agy call, no duplicate remote card).
        await mac.dataStore.refresh(providerID: macID, force: true)
        XCTAssertEqual(used(mac, macID), 15)
        XCTAssertEqual(localCalls.value, 0, "main machine answers first")
        XCTAssertEqual(mac.layout.orderedProviders().filter { $0.kind == .antigravity }.count, 1, "same-email Antigravity must not duplicate")

        // 2. Main machine off -> falls back to local agy on this device.
        network.off = [Self.main]
        clock.set(clock.now + 15)
        await mac.dataStore.refresh(providerID: macID, force: true)
        XCTAssertEqual(used(mac, macID), 35, "falls back to local agy")
        XCTAssertEqual(localCalls.value, 1)

        // 3. Main machine off AND local agy fails -> falls back to another signed-in machine.
        localShouldFail.value = true
        clock.set(clock.now + 15)
        peer.dataStore.store(agySnapshot(peerID, profile: peerProfile.id, used: 55, at: clock.now), for: peerID)
        await mac.dataStore.refresh(providerID: macID, force: true)
        XCTAssertEqual(used(mac, macID), 55, "falls back to another signed-in machine")
        XCTAssertEqual(localCalls.value, 2)

        // 4. All machines off AND local fails -> keeps last saved reading.
        network.off = [Self.main, peerHost]
        clock.set(clock.now + 15)
        await mac.dataStore.refresh(providerID: macID, force: true)
        XCTAssertEqual(used(mac, macID), 55, "keeps last saved numbers when nothing is reachable")
    }

    func testRemoteAntigravityMergesSameEmailAcrossMachinesAndFailsOver() async throws {
        let clock = TestClock(Date())
        let peerHost = "server.t.ts.net"
        let main = makeMac(Self.main, http: http, now: { clock.now })
        let viewer = makeMac(Self.mac, http: http, now: { clock.now })
        let peer = makeMac(peerHost, http: http, now: { clock.now })

        let email = "shared@example.com"
        let mainProfile = AntigravityProfile(id: UUID(), email: email)
        let peerProfile = AntigravityProfile(id: UUID(), email: email)
        let mainID = try main.accounts.add(kind: .antigravity, label: email, credential: .antigravity(mainProfile)).cardID
        let peerID = try peer.accounts.add(kind: .antigravity, label: email, credential: .antigravity(peerProfile)).cardID
        (main.dataStore.providersByID[mainID] as? AccountProviderRuntime)?.antigravityUsage = { _ in
            Data(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.9}]}]}}}"#.utf8)
        }
        (peer.dataStore.providersByID[peerID] as? AccountProviderRuntime)?.antigravityUsage = { _ in
            Data(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.4}]}]}}}"#.utf8)
        }

        main.signIns.turnOn()
        try await waitUntil { main.signIns.isOn }
        main.signIns.makeCode()
        viewer.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { viewer.signIns.isOn }
        main.signIns.makeCode()
        peer.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { peer.signIns.isOn }
        try await waitUntil { main.dataStore.refreshingProviderIDs.isEmpty && peer.dataStore.refreshingProviderIDs.isEmpty }
        await viewer.signIns.choose(studio)
        viewer.extraPeerMachines = { [(peerHost, "Peer")] }

        main.dataStore.store(ProviderSnapshot(providerID: mainID, displayName: "Antigravity", lines: [.percent("Session", 10)], refreshedAt: clock.now), for: mainID)
        peer.dataStore.store(ProviderSnapshot(providerID: peerID, displayName: "Antigravity", lines: [.percent("Session", 60)], refreshedAt: clock.now), for: peerID)

        await viewer.remoteAntigravity.discover(forced: true)
        try await waitUntil { viewer.dataStore.refreshingProviderIDs.isEmpty }
        let remoteProviders = viewer.layout.orderedProviders().filter { $0.kind == .antigravity }
        XCTAssertEqual(remoteProviders.count, 1, "same Google email on two machines merges into one card")
        let cardID = remoteProviders[0].id
        XCTAssertEqual(Set(remoteProviders[0].remoteMachineNames), ["Studio", "Peer"])

        // Prefers main machine.
        clock.set(clock.now + 15)
        await viewer.dataStore.refresh(providerID: cardID, force: true)
        XCTAssertEqual(used(viewer, cardID), 10)

        // Main machine off -> fails over to peer.
        network.off = [Self.main]
        clock.set(clock.now + 15)
        peer.dataStore.store(ProviderSnapshot(providerID: peerID, displayName: "Antigravity", lines: [.percent("Session", 60)], refreshedAt: clock.now), for: peerID)
        XCTAssertEqual(used(peer, peerID), 60)
        await viewer.dataStore.refresh(providerID: cardID, force: true)
        XCTAssertEqual(used(viewer, cardID), 60)

        // Both off -> keeps last saved reading.
        network.off = [Self.main, peerHost]
        clock.set(clock.now + 15)
        await viewer.dataStore.refresh(providerID: cardID, force: true)
        XCTAssertEqual(used(viewer, cardID), 60)
    }

    func testRemoteAntigravitySignInAndRemovalOverNetwork() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "RemoteAgy-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let fakeAgy = dir.appending(path: "agy")
        let authURL = "https://accounts.google.com/o/oauth2/auth?redirect_uri=https%3A%2F%2Fantigravity.google%2Foauth-callback&state=remote"
        try """
        #!/bin/sh
        if [ "$*" = --version ]; then echo '1.6.6'; exit 0; fi
        case "$*" in
          'acp --login --disable-telemetry')
            echo '\(authURL)'
            read -r code
            [ "$code" = 'test-code-123' ]
            echo 'Logged in as remote@example.com.'
            ;;
          'usage --json')
            echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.8}]}]}}}'
            ;;
          *) exit 1 ;;
        esac
        """.write(to: fakeAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeAgy.path)

        let cli = AntigravityCLI(root: dir.appending(path: "Profiles"), executable: fakeAgy, loginTimeout: .seconds(5))
        let defaults = isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault(), removeProfile: { try cli.remove(profile: $0) })
        let server = AntigravitySignInServer(
            makeLogin: { AntigravityLogin(cli: cli) },
            saveAccount: { label, credential, _ in try accounts.add(kind: .antigravity, label: label, credential: credential) },
            removeAccount: { cardID in
                guard let acc = accounts.account(cardID: cardID) else { return false }
                try accounts.remove(acc.id)
                return true
            },
            finishSignIn: { accounts.finishSignIn($0, cli: $1) }
        )

        let remoteLogin = RemoteAntigravityLogin(
            host: Self.main, machineName: "Server", pollInterval: .milliseconds(10), timeout: .seconds(5),
            fetch: { request in
                await MainActor.run {
                    let reply = server.handle(request.httpBody ?? Data())
                    return .init(status: Int(reply.status.prefix(3))!, body: reply.body)
                }
            }
        )
        let (codes, input) = AsyncStream.makeStream(of: String.self)
        let result = try await remoteLogin.login(prompt: { prompt in
            guard case .browser(let url, acceptsPastedCode: true) = prompt else { return XCTFail("expected browser prompt") }
            XCTAssertEqual(url.absoluteString, authURL)
            input.yield("test-code-123")
            input.finish()
        }, pastedCode: codes)
        XCTAssertEqual(result.label, "remote@example.com")
        XCTAssertEqual(accounts.accounts.count, 1)
        XCTAssertEqual(accounts.accounts[0].antigravityProfile?.email, "remote@example.com")

        let removed = await RemoteAntigravityLogin.remove(accountID: accounts.accounts[0].cardID, on: Self.main) { request in
            await MainActor.run {
                let reply = server.handle(request.httpBody ?? Data())
                return .init(status: Int(reply.status.prefix(3))!, body: reply.body)
            }
        }
        XCTAssertTrue(removed)
        XCTAssertTrue(accounts.accounts.isEmpty)
    }

    func testZAILocalFallbackDoesNotOverrideMainMachineEmptyResets() async throws {
        let clock = TestClock(Date())
        let account = Account(kind: .zai, label: "Z.ai")
        let vault = InMemoryCredentialVault()
        try vault.save(.apiKey("zai-key"), for: account.id)
        let localHTTP = RoutingHTTPClient { request in
            if request.url.path.contains("/quota/limit") {
                return .json(#"{"success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":50,"nextResetTime":1900000000000}]}}"#)
            }
            if request.url.path.contains("/customer-package-reset/list") {
                return .json(#"{"success":true,"data":{"fiveHourResets":[{"recordId":7,"expireTime":"2030-01-01 00:00:00","grantType":"BONUS","available":true}],"weekResets":[]}}"#)
            }
            if request.url.path.contains("/subscription") {
                return .json(#"{"success":true,"data":{"planName":"Pro"}}"#)
            }
            return .status(404)
        }
        let runtime = AccountProviderRuntime(account: account, vault: vault, http: localHTTP, now: { clock.now })
        // 1. Local fallback populates `zaiResetsRead.value` with 1 reset.
        _ = try await runtime.refresh().get()
        XCTAssertEqual(runtime.unexpiredZAIResets?.count, 1)

        // 2. Main machine returns an updated snapshot with 0 resets (after a claim).
        clock.set(clock.now + 30)
        var mainSnap = ProviderSnapshot(providerID: account.cardID, displayName: "Z.ai", lines: [.percent("Session", 0)], refreshedAt: clock.now)
        mainSnap.zaiResets = []
        runtime.mainReading = { _, _, _ in mainSnap }
        _ = try await runtime.refresh().get()
        XCTAssertEqual(runtime.unexpiredZAIResets, [], "main machine empty list must clear older local reset cache")
        XCTAssertEqual(runtime.resetClaimService(refreshAccount: { .refreshed })?.items, [])
    }

    func testLegacy015ServerFallsBackLocallyForZAIAndAfterReset() async throws {
        let clock = TestClock(Date())
        let (_, mac, _, _) = try await makePair()
        let zai = try mac.accounts.add(kind: .zai, label: "Z.ai", credential: .apiKey("zai-secret"))
        let claude = mac.accounts.accounts[0]
        await mac.signIns.sync()
        await mac.signIns.choose(studio)
        let zaiItem = try XCTUnwrap(mac.signIns.item(of: zai.id))
        let claudeItem = try XCTUnwrap(mac.signIns.item(of: claude.id))

        // 0.15.0 response omits `supportsResetSync` (nil).
        let legacyLimits = SharedLimits(
            isRefreshing: false,
            supportsResetSync: nil,
            hasMainKey: nil,
            accounts: LossyArray([
                SharedAccount(id: "z", kind: .zai, label: "Z.ai", item: zaiItem, snapshot: reading("z", used: 50, at: clock.now)),
                SharedAccount(id: "c", kind: .claude, label: "Work", item: claudeItem, snapshot: reading("c", used: 40, at: clock.now)),
            ]),
            apiHistory: LossyArray([]),
            layout: LayoutState()
        )
        let encoded = try JSONEncoder().encode(legacyLimits)
        let limits = MainLimits(signIns: mac.signIns, fetch: { _ in .init(status: 200, body: encoded) }, now: { clock.now }, pollInterval: .milliseconds(10))

        // Z.ai must fall back locally when server lacks `supportsResetSync`.
        let zaiSnap = await limits.reading(of: zai, forced: false)
        XCTAssertNil(zaiSnap)
        // Normal Claude read still works on 0.15.0.
        let claudeSnap = await limits.reading(of: claude, forced: false)
        XCTAssertNotNil(claudeSnap)
        // Post-reset read on 0.15.0 falls back locally AND holds local reads for an hour.
        let postReset = await limits.reading(of: claude, forced: true, afterReset: true)
        XCTAssertNil(postReset)
        clock.set(clock.now + 60)
        let held = await limits.reading(of: claude, forced: false)
        XCTAssertNil(held, "legacy server keeps checking claimed account locally during the 1-hour hold")
    }

    func testPostResetRefreshRejectsIncompleteOrUnchangedMainResponse() async throws {
        let clock = TestClock(Date())
        let (_, mac, _, _) = try await makePair()
        let claude = mac.accounts.accounts[0]
        await mac.signIns.choose(studio)
        let claudeItem = try XCTUnwrap(mac.signIns.item(of: claude.id))

        let postSeen = TestSwitch(false)
        let sameGenLimits = SharedLimits(
            isRefreshing: false,
            supportsResetSync: true,
            hasMainKey: true,
            accounts: LossyArray([
                SharedAccount(id: "c", kind: .claude, label: "Work", item: claudeItem, refreshGeneration: 1, snapshot: reading("c", used: 90, at: clock.now)),
            ]),
            apiHistory: LossyArray([]),
            layout: LayoutState()
        )
        var stillRefreshing = sameGenLimits
        stillRefreshing.isRefreshing = true
        let initialBody = try JSONEncoder().encode(stillRefreshing)
        let finalBody = try JSONEncoder().encode(sameGenLimits)

        // 1. Server returns same refreshGeneration (e.g. main refresh backed off or failed) -> rejected.
        let unchanged = MainLimits(signIns: mac.signIns, fetch: { req in
            if req.httpMethod == "POST" {
                postSeen.value = true
                return .init(status: 200, body: initialBody)
            }
            return .init(status: 200, body: finalBody)
        }, now: { clock.now }, pollInterval: .milliseconds(5))
        let rejected = await unchanged.reading(of: claude, forced: true, afterReset: true)
        XCTAssertTrue(postSeen.value)
        XCTAssertNil(rejected, "unchanged refreshGeneration must fall back locally")

        // 2. Poll GET fails while `isRefreshing == true` -> rejected.
        let failingPoll = MainLimits(signIns: mac.signIns, fetch: { req in
            if req.httpMethod == "POST" { return .init(status: 200, body: initialBody) }
            return nil
        }, now: { clock.now }, pollInterval: .milliseconds(5))
        // 3. Snapshot generation advanced, but resetsGeneration stayed unchanged (e.g. grants fetch failed) -> rejected.
        let initialWithResets = SharedLimits(
            isRefreshing: true, supportsResetSync: true, hasMainKey: true,
            accounts: LossyArray([
                SharedAccount(id: "c", kind: .claude, label: "Work", item: claudeItem, refreshGeneration: 1, resetsGeneration: 1, snapshot: reading("c", used: 90, at: clock.now)),
            ]),
            apiHistory: LossyArray([]), layout: LayoutState()
        )
        let finalWithoutResetAdvance = SharedLimits(
            isRefreshing: false, supportsResetSync: true, hasMainKey: true,
            accounts: LossyArray([
                SharedAccount(id: "c", kind: .claude, label: "Work", item: claudeItem, refreshGeneration: 2, resetsGeneration: 1, snapshot: reading("c", used: 0, at: clock.now + 1)),
            ]),
            apiHistory: LossyArray([]), layout: LayoutState()
        )
        let initialResetBody = try JSONEncoder().encode(initialWithResets)
        let finalResetBody = try JSONEncoder().encode(finalWithoutResetAdvance)
        let staleResets = MainLimits(signIns: mac.signIns, fetch: { req in
            if req.httpMethod == "POST" { return .init(status: 200, body: initialResetBody) }
            return .init(status: 200, body: finalResetBody)
        }, now: { clock.now }, pollInterval: .milliseconds(5))
        let rejectedStaleResets = await staleResets.reading(of: claude, forced: true, afterReset: true)
        XCTAssertNil(rejectedStaleResets, "post-reset refresh whose reset-list fetch failed must fall back locally")
    }

    func testOfflineClaimHoldsAgainstReturning015ServerAndClearsFor016Server() async throws {
        let clock = TestClock(Date())
        let (_, mac, _, _) = try await makePair()
        let claude = mac.accounts.accounts[0]
        await mac.signIns.choose(studio)
        let claudeItem = try XCTUnwrap(mac.signIns.item(of: claude.id))

        let serverMode = TestSwitch("offline")
        let legacyBody = try JSONEncoder().encode(SharedLimits(
            isRefreshing: false, supportsResetSync: nil, hasMainKey: nil,
            accounts: LossyArray([SharedAccount(id: "c", kind: .claude, label: "Work", item: claudeItem, snapshot: reading("c", used: 90, at: clock.now + 30))]),
            apiHistory: LossyArray([]), layout: LayoutState()
        ))
        let modernBody = try JSONEncoder().encode(SharedLimits(
            isRefreshing: false, supportsResetSync: true, hasMainKey: true,
            accounts: LossyArray([SharedAccount(id: "c", kind: .claude, label: "Work", item: claudeItem, snapshot: reading("c", used: 10, at: clock.now + 60))]),
            apiHistory: LossyArray([]), layout: LayoutState()
        ))
        let limits = MainLimits(signIns: mac.signIns, fetch: { _ in
            switch serverMode.value {
            case "legacy": return .init(status: 200, body: legacyBody)
            case "modern": return .init(status: 200, body: modernBody)
            default: return nil
            }
        }, now: { clock.now }, pollInterval: .milliseconds(5))

        // Main is offline during claim -> establishes hold.
        let duringOffline = await limits.reading(of: claude, forced: true, afterReset: true)
        XCTAssertNil(duringOffline)

        // A returning 0.15.0 server is held off for the hour.
        serverMode.value = "legacy"
        clock.set(clock.now + 30)
        let fromLegacy = await limits.reading(of: claude, forced: false)
        XCTAssertNil(fromLegacy, "returning 0.15.0 server must not override local post-claim reading")

        // A returning 0.16.0 server (supportsResetSync == true) clears the hold immediately.
        serverMode.value = "modern"
        clock.set(clock.now + 60)
        let fromModern = await limits.reading(of: claude, forced: false)
        XCTAssertNotNil(fromModern, "returning 0.16.0 server clears hold immediately")
    }

    func testPeer501PrunesGhostRemoteAntigravityCard() async throws {
        let clock = TestClock(Date())
        let peerHost = "server.t.ts.net"
        let mac = makeMac(Self.mac, http: http, now: { clock.now })
        mac.signIns.turnOn()
        try await waitUntil { mac.signIns.isOn }

        let peerEmpty = TestSwitch(false)
        let email = "ghost@example.com"
        let identity = SharedAccount.identity(of: .antigravity(AntigravityProfile(id: UUID(), email: email)), kind: .antigravity, organization: nil)!
        let body = try JSONEncoder().encode(SharedLimits(
            supportsResetSync: true, hasMainKey: false,
            accounts: LossyArray([SharedAccount(id: "antigravity@g1", kind: .antigravity, label: email, identity: identity, snapshot: reading("antigravity@g1", used: 15, at: clock.now))]),
            apiHistory: LossyArray([]), layout: LayoutState()
        ))
        let remote = RemoteAntigravity(
            signIns: mac.signIns, mainLimits: mac.mainLimits,
            peerMachines: { [(peerHost, "Server")] },
            fileURL: temporaryFile(),
            fetch: { _ in peerEmpty.value ? .init(status: 501) : .init(status: 200, body: body) },
            now: { clock.now }, pollInterval: .milliseconds(5)
        )
        await remote.discover(forced: true)
        XCTAssertEqual(remote.records.count, 1)

        // Last account removed on fallback tool -> tool returns HTTP 501 -> ghost card is pruned.
        peerEmpty.value = true
        clock.set(clock.now + 60)
        await remote.discover(forced: true)
        XCTAssertTrue(remote.records.isEmpty, "authoritative HTTP 501 from fallback peer must prune its ghost card")
    }

    func testToolHostingAntigravityReHandsOverKeyWhenHasMainKeyIsFalse() async throws {
        let clock = TestClock(Date())
        let (_, mac, _, _) = try await makePair()
        let server = MainMachine(host: "server.t.ts.net", name: "Server", os: "linux")
        network.handover = 200
        await mac.signIns.choose(server)
        let beforeHandovers = network.handedOver.count

        // Server lost its main key, but still returns HTTP 200 with `hasMainKey: false` because it hosts Antigravity.
        let noKeyLimits = SharedLimits(
            isRefreshing: false, supportsResetSync: true, hasMainKey: false,
            accounts: LossyArray([]), apiHistory: LossyArray([]), layout: LayoutState()
        )
        let body = try JSONEncoder().encode(noKeyLimits)
        let limits = MainLimits(signIns: mac.signIns, fetch: { [network] req in
            if req.url?.path() == MachineServer.limitsPath { return .init(status: 200, body: body) }
            return await network.send(req)
        }, now: { clock.now }, pollInterval: .milliseconds(10))
        let result = await limits.reading(of: mac.accounts.accounts[0], forced: false)
        XCTAssertNil(result)
        XCTAssertEqual(limits.isAnswering, false)
        try await waitUntil { self.network.handedOver.count == beforeHandovers + 1 }
    }

    func testRemoteAntigravityPartialRemovalRetainsOfflineHostAndClearsSucceeded() async throws {
        let clock = TestClock(Date())
        let peerA = "server-a.t.ts.net", peerB = "server-b.t.ts.net"
        let mac = makeMac(Self.mac, http: http, now: { clock.now })
        mac.signIns.turnOn()
        try await waitUntil { mac.signIns.isOn }

        let removedHosts = TestSwitch<[String]>([])
        let remote = RemoteAntigravity(
            signIns: mac.signIns,
            mainLimits: mac.mainLimits,
            peerMachines: { [(peerA, "Server A"), (peerB, "Server B")] },
            fileURL: temporaryFile(),
            fetch: { req in
                guard let host = req.url?.host() else { return nil }
                if host == peerA {
                    removedHosts.value.append(host)
                    return .init(status: 200, body: Data(#"{"state":"removed"}"#.utf8))
                }
                return nil // peerB is offline
            },
            now: { clock.now }
        )
        let email = "two@example.com"
        let identity = SharedAccount.identity(of: .antigravity(AntigravityProfile(id: UUID(), email: email)), kind: .antigravity, organization: nil)!
        let sharedA = SharedAccount(id: "antigravity@aaaa", kind: .antigravity, label: email, identity: identity, snapshot: reading("antigravity@aaaa", used: 10, at: clock.now))
        let sharedB = SharedAccount(id: "antigravity@bbbb", kind: .antigravity, label: email, identity: identity, snapshot: reading("antigravity@bbbb", used: 20, at: clock.now))
        remote.ingest(SharedLimits(accounts: LossyArray([sharedA]), apiHistory: LossyArray([]), layout: LayoutState()), from: peerA, name: "Server A")
        remote.ingest(SharedLimits(accounts: LossyArray([sharedB]), apiHistory: LossyArray([]), layout: LayoutState()), from: peerB, name: "Server B")
        XCTAssertEqual(remote.records.count, 1)
        let recordID = remote.records[0].id

        let failed = await remote.remove(recordID: recordID)
        XCTAssertEqual(failed, ["Server B"])
        XCTAssertEqual(removedHosts.value, [peerA])
        XCTAssertEqual(remote.record(id: recordID)?.sources.map(\.host), [peerB], "offline host source must remain until deleted")
    }

    func testPreferredRemoteHostNeverSelectsArbitraryPeerOrInactiveSharing() async throws {
        let mac = makeMac(Self.mac, http: http)
        let remote = RemoteAntigravity(
            signIns: mac.signIns,
            mainLimits: mac.mainLimits,
            peerMachines: { [("tagged.t.ts.net", "Tagged")] },
            trustedRemoteHost: { ("linked.t.ts.net", "Linked Mac") },
            fileURL: temporaryFile()
        )
        XCTAssertNil(remote.preferredRemoteHost, "requires sharing to be active")
        mac.signIns.turnOn()
        try await waitUntil { mac.signIns.isOn }
        XCTAssertEqual(remote.preferredRemoteHost?.host, "linked.t.ts.net", "picks explicitly trusted host, never arbitrary peer")

        let macOnly = RemoteAntigravity(
            signIns: mac.signIns,
            mainLimits: mac.mainLimits,
            peerMachines: { [("tagged.t.ts.net", "Tagged")] },
            fileURL: temporaryFile()
        )
        XCTAssertNil(macOnly.preferredRemoteHost, "without main machine or trusted host, never auto-picks arbitrary peer")
    }

    func testNoEmailAntigravityRecordsStayHostScopedAndHealthyPeerBeatsDegradedMain() async throws {
        let clock = TestClock(Date())
        let peerHost = "server.t.ts.net"
        let main = makeMac(Self.main, http: http, now: { clock.now })
        let viewer = makeMac(Self.mac, http: http, now: { clock.now })
        let peer = makeMac(peerHost, http: http, now: { clock.now })

        main.signIns.turnOn()
        try await waitUntil { main.signIns.isOn }
        main.signIns.makeCode()
        viewer.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { viewer.signIns.isOn }
        main.signIns.makeCode()
        peer.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { peer.signIns.isOn }
        await viewer.signIns.choose(studio)
        viewer.extraPeerMachines = { [(peerHost, "Peer")] }

        // 1. No-email accounts with identical remoteID on two different hosts produce two separate records.
        let sameID = "antigravity@12345678"
        let noEmailA = SharedAccount(id: sameID, kind: .antigravity, label: "Antigravity", identity: nil, snapshot: reading(sameID, used: 11, at: clock.now))
        let noEmailB = SharedAccount(id: sameID, kind: .antigravity, label: "Antigravity", identity: nil, snapshot: reading(sameID, used: 22, at: clock.now))
        viewer.remoteAntigravity.ingest(SharedLimits(accounts: LossyArray([noEmailA]), apiHistory: LossyArray([]), layout: LayoutState()), from: Self.main, name: "Studio")
        viewer.remoteAntigravity.ingest(SharedLimits(accounts: LossyArray([noEmailB]), apiHistory: LossyArray([]), layout: LayoutState()), from: peerHost, name: "Peer")
        XCTAssertEqual(viewer.remoteAntigravity.records.count, 2, "no-email records are host-scoped and never merge")

        // 2. Healthy peer reading beats a degraded main-machine reading (problem != nil).
        let email = "healthy@example.com"
        let identity = SharedAccount.identity(of: .antigravity(AntigravityProfile(id: UUID(), email: email)), kind: .antigravity, organization: nil)!
        let mainDegraded = SharedAccount(id: "antigravity@m1", kind: .antigravity, label: email, identity: identity, problem: "Sign in again", snapshot: reading("antigravity@m1", used: 99, at: clock.now))
        let peerHealthy = SharedAccount(id: "antigravity@p1", kind: .antigravity, label: email, identity: identity, problem: nil, snapshot: reading("antigravity@p1", used: 25, at: clock.now))
        let degradedBody = try JSONEncoder().encode(SharedLimits(supportsResetSync: true, hasMainKey: true, accounts: LossyArray([mainDegraded]), apiHistory: LossyArray([]), layout: LayoutState()))
        let healthyBody = try JSONEncoder().encode(SharedLimits(supportsResetSync: true, hasMainKey: true, accounts: LossyArray([peerHealthy]), apiHistory: LossyArray([]), layout: LayoutState()))
        let customMainLimits = MainLimits(signIns: viewer.signIns, fetch: { _ in .init(status: 200, body: degradedBody) }, now: { clock.now }, pollInterval: .milliseconds(5))
        let remote = RemoteAntigravity(
            signIns: viewer.signIns,
            mainLimits: customMainLimits,
            peerMachines: { [(peerHost, "Peer")] },
            fileURL: temporaryFile(),
            fetch: { req in
                if req.url?.host() == peerHost { return .init(status: 200, body: healthyBody) }
                return .init(status: 200, body: degradedBody)
            },
            now: { clock.now }
        )
        remote.ingest(try JSONDecoder().decode(SharedLimits.self, from: degradedBody), from: Self.main, name: "Studio")
        remote.ingest(try JSONDecoder().decode(SharedLimits.self, from: healthyBody), from: peerHost, name: "Peer")
        let recordID = try XCTUnwrap(remote.records.first?.id)
        let refreshed = try await remote.refresh(recordID: recordID, forced: false).get()
        if case .progress(_, let used, _, _, _, _)? = refreshed.line(label: "Session") {
            XCTAssertEqual(used, 25, "healthy peer beats degraded main reading")
        } else {
            XCTFail("missing Session line")
        }
    }

    func testAccountLocationReportsMergedAntigravityHostsAndRemovesSingleMachine() async throws {
        let clock = TestClock(Date())
        let main = makeMac(Self.main, http: http, now: { clock.now })
        let mac = makeMac(Self.mac, http: http, now: { clock.now })

        let email = "multi@example.com"
        let mainProfile = AntigravityProfile(id: UUID(), email: email)
        let macProfile = AntigravityProfile(id: UUID(), email: email)
        let mainID = try main.accounts.add(kind: .antigravity, label: email, credential: .antigravity(mainProfile)).cardID
        let macID = try mac.accounts.add(kind: .antigravity, label: email, credential: .antigravity(macProfile)).cardID

        main.signIns.turnOn()
        try await waitUntil { main.signIns.isOn }
        main.signIns.makeCode()
        mac.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { mac.signIns.isOn }
        await mac.signIns.choose(studio)

        main.dataStore.store(ProviderSnapshot(providerID: mainID, displayName: "Antigravity", lines: [.percent("Session", 10)], refreshedAt: clock.now), for: mainID)
        await mac.remoteAntigravity.discover(forced: true)

        let entries = mac.antigravityHostEntries(for: macID)
        XCTAssertEqual(entries.map(\.name), ["Studio", "This Mac"])
        XCTAssertEqual(entries.map(\.role), [.main, .fallback])
        XCTAssertEqual(mac.antigravityExpectedEmail(for: macID), email)
        XCTAssertEqual(mac.antigravityAccountCount(on: Self.main), 1)
        XCTAssertEqual(mac.antigravityAccountCount(on: nil), 1)

        let provider = try XCTUnwrap(mac.layout.provider(id: macID))
        let summary = mac.accountSyncSummary(for: provider)
        XCTAssertEqual(summary.listSubtitle, "Studio · This Mac")
        XCTAssertEqual(summary.checkedBy, "Studio (Main)")

        // Neither Studio nor This Mac should be offered again when adding a fallback for this account.
        XCTAssertTrue(mac.antigravityAvailableTargets(excluding: macID).isEmpty)

        // Removing only This Mac leaves Studio intact as a remote Antigravity account.
        let thisMacEntry = try XCTUnwrap(entries.first { $0.target == .thisMac })
        let error = await mac.removeAntigravity(from: thisMacEntry, providerID: macID)
        XCTAssertNil(error)
        XCTAssertEqual(mac.antigravityAccountCount(on: nil), 0)
        XCTAssertEqual(mac.antigravityAccountCount(on: Self.main), 1)
        XCTAssertEqual(mac.remoteAntigravity.records.count, 1)
    }

    func testDirectAntigravityTargetOpensSignInImmediately() async throws {
        let store = makeAccountStore()
        let url = try XCTUnwrap(URL(string: "https://accounts.google.com/o/oauth2/auth"))
        let started = TestSwitch(false)
        let flow = AddAccountFlow(
            store: store,
            openURL: { _ in },
            login: { _, _, _, _ in
                started.value = true
                return StubLogin(prompt: .browser(url, acceptsPastedCode: true)) { input in
                    var it = input.makeAsyncIterator()
                    _ = await it.next()
                    throw LoginError.cancelled
                }
            },
            initialAntigravityTarget: .thisMac,
            expectedAntigravityEmail: "dev@example.com"
        )
        defer { flow.cancel() }
        XCTAssertTrue(flow.isDirectEntry)
        XCTAssertFalse(flow.isChoosingAntigravityTarget)
        XCTAssertEqual(flow.antigravityTarget, .thisMac)
        XCTAssertEqual(flow.expectedAntigravityEmail, "dev@example.com")
        flow.startSigningInAgain()
        try await waitUntil { flow.prompt != nil }
        XCTAssertTrue(started.value)
    }

    func testCancelInFlightPreservesMainAnsweringAndAskOthersRecovers() async throws {
        let clock = TestClock(Date())
        let studio = MainMachine(host: Self.main, name: "Studio", os: "macOS")
        let main = makeMac(Self.main, http: http, now: { clock.now })
        let mac = makeMac(Self.mac, http: http, now: { clock.now })

        main.signIns.turnOn()
        try await waitUntil { main.signIns.isOn }
        main.signIns.makeCode()
        mac.signIns.join(Self.main, code: main.signIns.code?.text)
        try await waitUntil { mac.signIns.isOn }
        await mac.signIns.choose(studio)

        // 1. Real unreachable failure sets isAnswering = false, and askOthers(forced: false) recovers it
        // once the main machine is reachable again — even without forcing account refreshes.
        network.off.insert(Self.main)
        _ = await mac.mainLimits.latestLimits(forced: false)
        XCTAssertEqual(mac.mainLimits.isAnswering, false)

        network.off.remove(Self.main)
        await mac.askOthers(forced: false)
        XCTAssertEqual(mac.mainLimits.isAnswering, true)

        // 2. Cancelling an in-flight read (e.g. moving to background) must NOT poison isAnswering to false.
        let started = TestSwitch(false)
        let net = network
        let stalled = MainLimits(signIns: mac.signIns, fetch: { req in
            if req.url?.path() == MachineServer.limitsPath {
                started.value = true
                try? await Task.sleep(for: .seconds(60))
                return nil
            }
            return await net.send(req)
        }, now: { clock.now }, pollInterval: .milliseconds(10))

        let inFlight = Task { await stalled.latestLimits(forced: false) }
        try await waitUntil { started.value }
        stalled.cancelInFlight()
        _ = await inFlight.value
        XCTAssertNil(stalled.isAnswering)
    }
}
