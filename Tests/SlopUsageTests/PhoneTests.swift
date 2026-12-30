import XCTest
@testable import SlopUsage

/// The iPhone app's side of the link to a Mac, played here by an `AppContainer` that answers in memory.
@MainActor
final class PhoneTests: XCTestCase {
    private let host = "mac.tail1.ts.net"
    private let claudeUsage = RoutingHTTPClient { _ in .json(ProviderFixtures.claudeUsage) }

    private func login(_ identity: String) -> AccountCredential {
        .oauth(OAuthTokens(accessToken: "secret-\(identity)", extras: [OAuthTokens.identityKey: identity]))
    }

    private func snapshot(_ id: String, used: Double, at date: Date = Date()) -> ProviderSnapshot {
        ProviderSnapshot(providerID: id, displayName: "Claude", lines: [
            .progress(label: "Session", used: used, limit: 100, format: .percent, resetsAt: date.addingTimeInterval(3_600), periodDurationMs: 5 * 3_600_000)
        ], refreshedAt: date)
    }

    /// A Mac that shares its limits, with one Claude account per identity.
    private func makeMac(_ identities: String...) async throws -> (container: AppContainer, ids: [String]) {
        let defaults = isolatedDefaults()
        // No server and no network: the tests carry its answers over themselves.
        let directory = MachineDirectory(fileURL: temporaryFile(), network: { nil }, fetch: { _ in nil })
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault())
        let shelf = SignInShelf(fileURL: temporaryFile())
        let mac = AppContainer(
            accounts: accounts, defaults: defaults,
            http: claudeUsage, sharing: MachineSharing(defaults: defaults, directory: directory, shelf: shelf) { _ in nil },
            signIns: SignInSharing(accounts: accounts, shelf: shelf, defaults: defaults, keys: .memory(), network: { [host] in .init(own: host) }, fetch: { _ in nil })
        )
        mac.signIns.turnOn()
        try await waitUntil { mac.signIns.isOn }
        let ids = try identities.map { try mac.accounts.add(kind: .claude, label: $0, credential: login($0)).cardID }
        for id in ids { mac.dataStore.store(snapshot(id, used: 30), for: id) }
        await mac.identities.update(for: mac.accounts.accounts, vault: mac.accounts.credentialVault)
        return (mac, ids)
    }

    private func temporaryFile() -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/file.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        return file
    }

    // MARK: What the Mac shares

    func testTheMacSharesReadingsOnlyOnceTurnedOnAndNeverASignIn() async throws {
        let (mac, ids) = try await makeMac("a")
        var reading = snapshot(ids[0], used: 30)
        reading.resetGrants = ClaudeResetGrantStatus(eligible: true, grants: [.init(id: "grant-1", resetsLeft: 1, clears: [])])
        await mac.signIns.sync()
        mac.dataStore.store(reading, for: ids[0])

        let shared = try XCTUnwrap(mac.sharedLimits(refreshing: false))
        let text = String(decoding: shared, as: UTF8.self)
        XCTAssertFalse(text.contains("secret-a"), "readings carry no sign-in")
        XCTAssertTrue(text.contains("grant-1"), "a device with the sign-in needs it to use a reset")
        let limits = try JSONDecoder().decode(SharedLimits.self, from: shared)
        XCTAssertEqual(limits.accounts.elements.map(\.id), ids)
        XCTAssertEqual(limits.accounts.elements[0].snapshot?.lines, reading.lines)

        mac.signIns.turnOff()
        XCTAssertNil(mac.sharedLimits(refreshing: false))
        XCTAssertNil(makeContainer().sharedLimits(refreshing: false), "nothing is shared until the user turns it on")
    }

    func testAnAccountThisVersionCannotReadLeavesTheOthers() throws {
        let known = SharedAccount(id: "claude", kind: .claude, label: "Work")
        let list = try JSONSerialization.jsonObject(with: JSONEncoder().encode([known])) as! [[String: Any]]
        let mixed = try JSONSerialization.data(withJSONObject: list + [["id": "x", "kind": "future", "label": "New"]])
        XCTAssertEqual(try JSONDecoder().decode(LossyArray<SharedAccount>.self, from: mixed).elements, [known])
    }

    // MARK: The link

    func testOnlyAnAddressInsideATailscaleNetworkIsAccepted() {
        for text in ["mac.tail1.ts.net", " MAC.tail1.ts.net. ", "slopusage://connect?host=mac.tail1.ts.net"] {
            XCTAssertEqual(PhoneLink.host(in: text), host, text)
        }
        let code = String(repeating: "0a", count: 32)
        let link = PhoneLink.link(to: host, code: code).absoluteString
        XCTAssertEqual(PhoneLink.host(in: link), host)
        XCTAssertEqual(PhoneLink.code(in: link), code)
        XCTAssertNil(PhoneLink.code(in: "slopusage://connect?host=\(host)&code=1"))
        XCTAssertNil(PhoneLink.code(in: host))
        for text in ["", "mac", "tail1.ts.net", "example.com", "mac.tail1.ts.net.example.com", "mac.tail1.ts.net/path", "a@mac.tail1.ts.net",
                     "https://mac.tail1.ts.net", "slopusage://stats", "slopusage://connect?host=example.com", "mac..tail1.ts.net"] {
            XCTAssertNil(PhoneLink.host(in: text), text)
        }
    }

    func testTheLinkKeepsTheLastLimitsWhileTheMacIsOff() async throws {
        let (mac, ids) = try await makeMac("a")
        let limits = mac.sharedLimits(refreshing: false)
        let reply = TestSwitch<MachineDirectory.Answer?>(answer(limits))
        let clock = TestClock(Date())
        let (defaults, file) = (isolatedDefaults(), temporaryFile())
        func makeLink() -> PhoneLink { PhoneLink(defaults: defaults, fileURL: file, now: { clock.now }, fetch: { _ in reply.value }) }

        let link = makeLink()
        let connected = await link.connect(to: host)
        XCTAssertEqual(connected, .connected)

        for (now, state) in [(nil, PhoneLink.State.unreachable), (.init(status: 403), .refused), (.init(status: 404), .incompatible)] as [(MachineDirectory.Answer?, PhoneLink.State)] {
            reply.value = now
            clock.set(clock.now.addingTimeInterval(60))
            await link.refresh()
            XCTAssertEqual(link.state, state)
            XCTAssertEqual(link.accounts.map(\.id), ids, "\(state)")
        }
        XCTAssertEqual(makeLink().accounts.map(\.id), ids, "and they outlive the app")

        reply.value = answer(nil)
        clock.set(clock.now.addingTimeInterval(60))
        await link.refresh()
        XCTAssertEqual(link.state, .withoutLimits)
        XCTAssertTrue(link.accounts.isEmpty, "a Mac that stops sharing takes its limits back")

        link.disconnect()
        XCTAssertNil(makeLink().host)
    }

    func testConnectingToAMachineThatDoesNotAnswerChangesNothing() async {
        let link = PhoneLink(defaults: isolatedDefaults(), fileURL: temporaryFile(), fetch: { _ in nil })
        let state = await link.connect(to: host)
        XCTAssertEqual(state, .unreachable)
        XCTAssertNil(link.host)
    }

    func testARequestedRefreshHasTheMacReadAgainAndFollowsItToTheEnd() async throws {
        let (mac, ids) = try await makeMac("a")
        let idle = try XCTUnwrap(mac.sharedLimits(refreshing: false))
        var busy = try JSONDecoder().decode(SharedLimits.self, from: idle)
        busy.isRefreshing = true
        var done = busy
        done.isRefreshing = false
        done.accounts.elements[0].snapshot = snapshot(ids[0], used: 80)
        let replies = try TestSwitch([idle] + [busy, busy, done].map { try JSONEncoder().encode($0) })
        let methods = TestSwitch([String]())
        let link = PhoneLink(defaults: isolatedDefaults(), fileURL: temporaryFile(), pollInterval: .milliseconds(1), fetch: { request in
            methods.value.append(request.httpMethod ?? "GET")
            return .init(status: 200, body: replies.value.count > 1 ? replies.value.removeFirst() : replies.value[0])
        })
        _ = await link.connect(to: host)
        async let first: Void = link.refresh(forced: true)
        async let second: Void = link.refresh(forced: true)
        _ = await (first, second)
        XCTAssertEqual(methods.value, ["GET", "POST", "GET", "GET"], "two at once share one answer")
        XCTAssertEqual(link.accounts[0].snapshot?.lines, done.accounts.elements[0].snapshot?.lines)
    }

    func testAnyMachineThatIsOnNamesTheOthers() async throws {
        let peers = [Tailscale.Peer(id: "n2", name: "server", host: "server.tail1.ts.net", os: "linux", isOnline: true),
                     Tailscale.Peer(id: "n9", name: "odd", host: "example.com", os: "linux", isOnline: true)]
        let body = try JSONEncoder().encode(peers)
        let known = [Machine(id: "n3", name: "pc", os: "windows", state: .ready, host: "pc.tail1.ts.net")]
        let found = await PhoneLink.network(hosts: [host, "server.tail1.ts.net"], known: known) { request in
            request.url?.host() == "server.tail1.ts.net" ? .init(status: 200, body: body) : nil
        }
        XCTAssertEqual(found?.peers.map(\.host), ["server.tail1.ts.net"], "only names inside the network count")
        let alone = await PhoneLink.network(hosts: [host], known: known) { _ in nil }
        XCTAssertEqual(alone?.peers.map(\.host), ["pc.tail1.ts.net"], "with nobody to ask, the known ones are tried")
    }

    // MARK: The whole app

    private func makePhone(
        _ defaults: UserDefaults, vault: InMemoryCredentialVault = .init(), machinesURL: URL? = nil, limitsURL: URL? = nil,
        fetch: @escaping MachineDirectory.Fetch
    ) -> PhoneSession {
        PhoneSession(
            accounts: AccountStore(defaults: defaults, vault: vault, hubKeys: InMemoryHubKeyVault()), defaults: defaults, http: claudeUsage,
            link: PhoneLink(defaults: defaults, fileURL: limitsURL ?? temporaryFile(), fetch: fetch), machinesURL: machinesURL ?? temporaryFile(),
            shelf: SignInShelf(fileURL: temporaryFile()), keys: .memory(), remoteAntigravityURL: temporaryFile(), fetch: fetch
        )
    }

    func testAnAccountSignedInOnBothShowsOnceAsTheIPhonesOwn() async throws {
        let (mac, ids) = try await makeMac("a", "b")
        let limits = mac.sharedLimits(refreshing: false)
        let phone = makePhone(isolatedDefaults()) { $0.url?.path() == MachineServer.limitsPath ? answer(limits) : nil }
        _ = await phone.link.connect(to: host)
        XCTAssertEqual(Set(phone.container.layout.orderedProviders().map(\.id)), Set(ids))
        XCTAssertNotNil(phone.container.dataStore.snapshots[ids[0]])

        let own = try phone.container.accounts.add(kind: .claude, label: "Mine", credential: login("a")).cardID
        try await waitUntil { Set(phone.container.layout.orderedProviders().map(\.id)) == [own, ids[1]] }

        try phone.container.accounts.remove(XCTUnwrap(phone.container.accounts.account(cardID: own)).id)
        try await waitUntil { Set(phone.container.layout.orderedProviders().map(\.id)) == Set(ids) }
    }

    /// Answers as the Mac's server does, until `isOff`.
    private func serve(_ mac: AppContainer, isOff: TestSwitch<Bool> = .init(false), limits: (@MainActor @Sendable () -> Data?)? = nil) -> MachineDirectory.Fetch {
        { request in
            guard !isOff.value else { return nil }
            return await MainActor.run {
                switch request.url?.path() {
                case MachineServer.limitsPath: answer(limits.map { $0() } ?? mac.sharedLimits(refreshing: false))
                case MachineServer.shelfPath: request.httpBody.flatMap(mac.stats.sharing.shelf.answer).map { .init(status: 200, body: $0) }
                case MachineServer.joinPath: mac.signIns.answerJoin(request.httpBody ?? Data(), from: "iphone").map { .init(status: Int($0.status.prefix(3))!, body: $0.body) }
                default: nil
                }
            }
        }
    }

    func testAnAccountSignedInOnBothStaysOneWhenTheMacHasNotReadItsIdentities() async throws {
        let (mac, ids) = try await makeMac("a")
        // A Mac that just started answers before the Keychain does.
        let phone = makePhone(isolatedDefaults(), fetch: serve(mac) {
            for account in mac.accounts.accounts { mac.identities.forget(account.id) }
            return mac.sharedLimits(refreshing: false)
        })
        let own = try phone.container.accounts.add(kind: .claude, label: "Mine", credential: login("a"))
        XCTAssertNotEqual(own.cardID, ids[0])
        await mac.signIns.sync()
        mac.signIns.makeCode()
        _ = await phone.link.connect(to: host, code: mac.signIns.code?.text)
        try await waitUntil { phone.container.signIns.isOn }
        try await waitUntil { phone.container.layout.orderedProviders().map(\.id) == [own.cardID] }

        // Removed once, it is gone from both, and the Mac's copy doesn't show up in its place meanwhile.
        try phone.container.accounts.remove(own.id)
        XCTAssertEqual(phone.container.layout.orderedProviders().map(\.id), [])
        try await waitUntil { mac.accounts.accounts.isEmpty }
    }

    func testAScannedCodeBringsTheMacsAccountsWhichThenNeedNoMac() async throws {
        let (mac, ids) = try await makeMac("a")
        let google = try mac.accounts.add(kind: .antigravity, label: "Google", credential: .antigravity(AntigravityProfile(id: UUID(), email: nil))).cardID
        let isOff = TestSwitch(false)
        let phone = makePhone(isolatedDefaults(), fetch: serve(mac, isOff: isOff))
        mac.signIns.makeCode()
        _ = await phone.link.connect(to: host, code: mac.signIns.code?.text)
        try await waitUntil { phone.container.accounts.accounts.map(\.cardID) == ids }
        XCTAssertEqual(mac.signIns.requests, [], "the code is the approval")
        let expectedGoogle = RemoteAntigravityRecord.cardID(identity: nil, host: host, remoteID: google)
        XCTAssertEqual(Set(phone.container.layout.orderedProviders().map(\.id)), Set(ids + [expectedGoogle]), "each account once, and the Mac's reading of what it can't share")

        isOff.value = true
        phone.container.dataStore.snapshots[ids[0]] = nil
        await phone.container.refreshLimits()
        XCTAssertNotNil(phone.container.dataStore.snapshots[ids[0]])
        XCTAssertNil(phone.container.dataStore.problem(for: ids[0]))

        phone.link.disconnect()
        XCTAssertEqual(phone.container.accounts.accounts, [])
        XCTAssertEqual(mac.accounts.accounts.count, 2)
    }

    func testTheIPhonesOwnLimitsNeedNoMac() async throws {
        let defaults = isolatedDefaults()
        defaults.set(host, forKey: PhoneLink.hostKey)
        let mac = HeldResponse()
        let phone = makePhone(defaults) { _ in
            await mac.hold()
            return nil
        }
        let own = try phone.container.accounts.add(kind: .claude, label: "Mine", credential: login("a")).cardID
        let refresh = Task { await phone.container.refreshLimits() }
        await mac.waitUntilHeld()
        try await waitUntil { phone.container.dataStore.snapshots[own] != nil }
        await mac.release()
        await refresh.value
        XCTAssertEqual(phone.link.state, .unreachable)
    }

    func testEverythingTheOthersSaidIsThereWhenNobodyAnswers() async throws {
        let (mac, ids) = try await makeMac("a")
        let limits = mac.sharedLimits(refreshing: false)
        let record = StatsRecord(
            provider: .claude, timestampMs: Int64(Date().timeIntervalSince1970 * 1_000), model: "claude-opus-4-6", sessionId: "chat",
            tokens: TokenCounts(uncachedInput: 700), dedupeKey: "r"
        )
        let usage = try JSONEncoder().encode(MachineUsage(records: [record]))
        let peers = try JSONEncoder().encode([Tailscale.Peer(id: "n1", name: "mac", host: host, os: "macOS", isOnline: true)])
        let (defaults, machines, saved) = (isolatedDefaults(), temporaryFile(), temporaryFile())
        let phone = makePhone(defaults, machinesURL: machines, limitsURL: saved) { request in
            switch request.url?.path() {
            case MachineServer.limitsPath: answer(limits)
            case MachineServer.machinesPath: .init(status: 200, body: peers)
            default: .init(status: 200, tag: "\"t\"", body: usage)
            }
        }
        _ = await phone.link.connect(to: host)
        try await waitUntil { phone.container.stats.fullSnapshot().tokens.total == 700 && !phone.container.stats.sharing.isRefreshing }

        let offline = makePhone(defaults, machinesURL: machines, limitsURL: saved) { _ in nil }
        try await waitUntil { offline.container.stats.sharing.machines.map(\.state) == [.offline] }
        XCTAssertEqual(offline.container.stats.fullSnapshot().tokens.total, 700)
        await offline.container.refreshLimits()
        XCTAssertEqual(offline.link.state, .unreachable)
        XCTAssertEqual(offline.container.dataStore.snapshots[ids[0]]?.lines, limits.flatMap { try? JSONDecoder().decode(SharedLimits.self, from: $0) }?.accounts.elements[0].snapshot?.lines)
        XCTAssertNil(offline.container.dataStore.problem(for: ids[0]), "a Mac that is off is not the account's problem")
    }
}

private func answer(_ limits: Data?) -> MachineDirectory.Answer { .init(status: limits == nil ? 501 : 200, body: limits ?? Data()) }
