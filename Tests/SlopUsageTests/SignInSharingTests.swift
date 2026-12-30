import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SlopUsage

/// The user's devices sharing sign-ins, over a network of machines that can be off.
@MainActor
final class SignInSharingTests: XCTestCase {
    /// Carries requests to the computers that are on, as `MachineServer` does.
    @MainActor
    private final class Network {
        var shelves: [String: SignInShelf] = [:]
        var sharing: [String: SignInSharing] = [:]
        var off: Set<String> = []
        var isConnected = true

        func send(_ request: URLRequest) -> MachineDirectory.Answer? {
            guard let host = request.url?.host(), !off.contains(host), let shelf = shelves[host], let body = request.httpBody else { return nil }
            switch request.url?.path() {
            case MachineServer.shelfPath: return shelf.answer(body).map { .init(status: 200, body: $0) }
            case MachineServer.joinPath:
                guard let answer = sharing[host]?.answerJoin(body, from: "laptop") else { return .init(status: 501) }
                return .init(status: Int(answer.status.prefix(3))!, body: answer.body)
            default: return nil
            }
        }
    }

    @MainActor
    private final class Device {
        let accounts: AccountStore
        let sharing: SignInSharing
        let shelf: SignInShelf
        var vault: any CredentialVault { accounts.credentialVault }

        init(accounts: AccountStore, sharing: SignInSharing, shelf: SignInShelf) {
            (self.accounts, self.sharing, self.shelf) = (accounts, sharing, shelf)
        }

        func token(of account: Account? = nil) -> String? {
            guard let id = (account ?? accounts.accounts.first)?.id, case .oauth(let tokens)? = try? vault.load(id) else { return nil }
            return tokens.accessToken
        }

        func runtime() -> AccountProviderRuntime {
            let runtime = AccountProviderRuntime(account: accounts.accounts[0], vault: vault)
            runtime.signIns = sharing
            return runtime
        }
    }

    private let network = Network()

    private func temporaryFile() -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/file.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        return file
    }

    /// A Mac when it has a host, and an iPhone, which nobody can reach, when it has none.
    private func makeDevice(_ host: String?, defaults: UserDefaults? = nil, now: @escaping () -> Date = Date.init) -> Device {
        let shelf = SignInShelf(fileURL: temporaryFile())
        let defaults = defaults ?? isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault())
        let network = network
        let sharing = SignInSharing(accounts: accounts, shelf: shelf, defaults: defaults, keys: .memory(), network: {
            await MainActor.run {
                let others = network.shelves.keys.filter { $0 != host }
                return .init(own: network.isConnected ? host : nil, others: others, trusted: others)
            }
        }, fetch: { await network.send($0) }, now: now, pause: { _ in try? await Task.sleep(for: .milliseconds(5)) })
        if let host {
            network.shelves[host] = shelf
            network.sharing[host] = sharing
        }
        accounts.didChange = { [weak sharing] in Task { await sharing?.sync() } }
        return Device(accounts: accounts, sharing: sharing, shelf: shelf)
    }

    private func login(_ access: String, refresh: String? = nil, identity: String? = "me", expiresAt: Date? = nil) -> AccountCredential {
        .oauth(OAuthTokens(accessToken: access, refreshToken: refresh, expiresAt: expiresAt, extras: identity.map { [OAuthTokens.identityKey: $0] } ?? [:]))
    }

    /// A Mac that started sharing, and an iPhone that joined it with the code.
    private func makePair() async throws -> (mac: Device, phone: Device) {
        let mac = makeDevice("mac.t.ts.net")
        mac.sharing.turnOn()
        try await waitUntil { mac.sharing.isOn }
        let phone = makeDevice(nil)
        try await join(phone, "mac.t.ts.net", mac)
        return (mac, phone)
    }

    private func join(_ device: Device, _ host: String, _ mac: Device) async throws {
        mac.sharing.makeCode()
        device.sharing.join(host, code: mac.sharing.code?.text)
        try await waitUntil { device.sharing.isOn }
        await device.sharing.sync()
    }

    // MARK: Joining

    func testTheFirstDeviceStartsAndTheNextWaitsForItsApproval() async throws {
        let mac = makeDevice("mac.t.ts.net")
        let studio = makeDevice("studio.t.ts.net")
        mac.sharing.turnOn()
        try await waitUntil { mac.sharing.isOn }

        studio.sharing.turnOn()
        try await waitUntil { mac.sharing.requests.count == 1 }
        XCTAssertEqual(mac.sharing.requests.first?.machine, "laptop", "the name comes from Tailscale")
        XCTAssertEqual(studio.sharing.state, .waiting)
        XCTAssertNil(studio.sharing.key)
        mac.sharing.approve(mac.sharing.requests[0])
        try await waitUntil { studio.sharing.isOn }
        XCTAssertEqual(studio.sharing.key, mac.sharing.key)

        studio.sharing.turnOff()
        XCTAssertNil(studio.sharing.key)
        studio.sharing.turnOn()
        try await waitUntil { mac.sharing.requests.count == 1 }
        mac.sharing.deny(mac.sharing.requests[0])
        try await waitUntil { studio.sharing.state == .off }
        XCTAssertNotNil(studio.sharing.problem)
    }

    func testSharingTurnsOnOnceTailscaleIsConnected() async throws {
        network.isConnected = false
        let mac = makeDevice("mac.t.ts.net")
        mac.sharing.resume()
        XCTAssertEqual(mac.sharing.state, .off, "the user turns it on")
        mac.sharing.turnOn()
        try await waitUntil { mac.sharing.state == .off }

        network.isConnected = true
        mac.sharing.resume()
        try await waitUntil { mac.sharing.isOn }
        mac.sharing.turnOff()
        mac.sharing.resume()
        XCTAssertEqual(mac.sharing.state, .off)
    }

    func testACodeLetsOneDeviceInOnce() async throws {
        let mac = makeDevice("mac.t.ts.net")
        mac.sharing.turnOn()
        try await waitUntil { mac.sharing.isOn }
        mac.sharing.makeCode()
        let code = try XCTUnwrap(mac.sharing.code?.text)
        func ask(_ code: String?) throws -> String? {
            let body = SignInSharing.JoinBody(token: String(repeating: "\(Int.random(in: 0...9))", count: 64), code: code)
            return mac.sharing.answerJoin(try JSONEncoder().encode(body), from: "phone")?.status
        }
        XCTAssertEqual(try ask(String(repeating: "0", count: 64)), "202 Accepted", "a wrong code asks the user")
        XCTAssertEqual(try ask(code), "200 OK")
        XCTAssertNil(mac.sharing.code, "the QR code closes once it is used")
        XCTAssertEqual(try ask(code), "202 Accepted")
        XCTAssertNil(makeDevice("other.t.ts.net").sharing.answerJoin(Data(), from: "phone"), "a Mac that shares nothing has no key to give")
    }

    // MARK: Accounts

    func testAnAccountAddedOnOneDeviceIsOnTheOthersWithItsNameAndID() async throws {
        let (mac, phone) = try await makePair()
        let added = try mac.accounts.add(kind: .claude, label: "Work", credential: login("one"))
        try mac.accounts.add(kind: .openrouter, label: "Key", credential: .apiKey("sk"))
        await mac.sharing.sync()
        await phone.sharing.sync()
        XCTAssertEqual(phone.accounts.accounts.map(\.label), ["Work", "Key"])
        XCTAssertEqual(phone.accounts.accounts.first?.id, added.id, "its place and settings carry over")
        XCTAssertEqual(phone.token(), "one")

        phone.accounts.rename(added.id, to: "Job")
        await phone.sharing.sync()
        await mac.sharing.sync()
        XCTAssertEqual(mac.accounts.accounts.first?.label, "Job")
        XCTAssertEqual(mac.token(), "one")
    }

    func testRemovingAnAccountRemovesItEverywhereAndItCanComeBack() async throws {
        let (mac, phone) = try await makePair()
        let id = try mac.accounts.add(kind: .claude, label: "Work", credential: login("one")).id
        await mac.sharing.sync()
        await phone.sharing.sync()
        try phone.accounts.remove(id)
        await phone.sharing.sync()
        await mac.sharing.sync()
        XCTAssertEqual(mac.accounts.accounts, [])
        XCTAssertNil(try mac.vault.load(id))

        try mac.accounts.add(kind: .claude, label: "Work", credential: login("two"))
        await mac.sharing.sync()
        await phone.sharing.sync()
        XCTAssertEqual(phone.token(), "two")
        XCTAssertEqual(phone.accounts.accounts.count, 1)
    }

    func testTheSameAccountOnTwoDevicesBecomesOne() async throws {
        let mac = makeDevice("mac.t.ts.net")
        let phone = makeDevice(nil)
        try mac.accounts.add(kind: .claude, label: "Work", credential: login("mac"))
        try phone.accounts.add(kind: .claude, label: "Mine", credential: login("phone"))
        mac.sharing.turnOn()
        try await waitUntil { mac.sharing.isOn }
        await mac.sharing.sync()
        try await join(phone, "mac.t.ts.net", mac)
        await mac.sharing.sync()
        for device in [mac, phone] {
            XCTAssertEqual(device.accounts.accounts.map(\.label), ["Work"])
            XCTAssertEqual(device.token(), "mac", "one sign-in for both, the one already shared")
        }
    }

    func testWhatCannotBeSharedStays() async throws {
        let (mac, phone) = try await makePair()
        try mac.accounts.add(kind: .antigravity, label: "Google", credential: .antigravity(AntigravityProfile(id: UUID(), email: "a@example.com")))
        await mac.sharing.sync()
        await phone.sharing.sync()
        XCTAssertEqual(phone.accounts.accounts, [])
    }

    func testTurningItOffKeepsOnlyWhatWasSignedInToHere() async throws {
        let (mac, phone) = try await makePair()
        try mac.accounts.add(kind: .claude, label: "Work", credential: login("mac"))
        try phone.accounts.add(kind: .codex, label: "Mine", credential: login("phone"))
        await phone.sharing.sync()
        await mac.sharing.sync()
        await phone.sharing.sync()
        XCTAssertEqual(phone.accounts.accounts.count, 2)
        phone.sharing.turnOff()
        XCTAssertEqual(phone.accounts.accounts.map(\.label), ["Mine"])
        await mac.sharing.sync()
        XCTAssertEqual(mac.accounts.accounts.count, 2, "leaving removes nothing from the others")
    }

    func testAnUnreadableKeychainRemovesNothing() async throws {
        let (mac, phone) = try await makePair()
        let id = try mac.accounts.add(kind: .claude, label: "Work", credential: login("one")).id
        await mac.sharing.sync()
        await phone.sharing.sync()
        try phone.vault.delete(id)
        await phone.sharing.sync()
        await mac.sharing.sync()
        XCTAssertEqual(mac.token(), "one")
        XCTAssertEqual(phone.accounts.accounts.count, 1)
    }

    // MARK: Renewing

    /// Takes each refresh token once, as providers that rotate them do.
    private actor Provider {
        private var used: Set<String> = []
        private(set) var renewals = 0

        func grant(_ refresh: String) async throws -> OAuthGrant {
            guard used.insert(refresh).inserted else { throw ProviderError.signInExpired(.claude) }
            renewals += 1
            let number = renewals
            try await Task.sleep(for: .milliseconds(30))
            return OAuthGrant(accessToken: "access-\(number)", refreshToken: "refresh-\(number)", expiresAt: Date().addingTimeInterval(3_600))
        }
    }

    func testTwoDevicesAtOnceRenewASignInOnlyOnce() async throws {
        let (mac, phone) = try await makePair()
        try mac.accounts.add(kind: .claude, label: "Work", credential: login("old", refresh: "refresh-0", expiresAt: Date()))
        await mac.sharing.sync()
        await phone.sharing.sync()
        let provider = Provider()
        let grant: @Sendable (String, any HTTPClient, Date) async throws -> OAuthGrant = { refresh, _, _ in try await provider.grant(refresh) }
        let runtimes = [mac.runtime(), phone.runtime()]
        async let first = runtimes[0].freshTokens(runtimes[0].loadCredential(), grant: grant)
        async let second = runtimes[1].freshTokens(runtimes[1].loadCredential(), grant: grant)
        let tokens = try await [first.accessToken, second.accessToken]
        XCTAssertEqual(tokens, ["access-1", "access-1"])
        let renewals = await provider.renewals
        XCTAssertEqual(renewals, 1)
    }

    func testADeviceAloneRenewsAndAnotherTakesItOverLater() async throws {
        let (mac, phone) = try await makePair()
        try mac.accounts.add(kind: .claude, label: "Work", credential: login("old", refresh: "refresh-0", expiresAt: Date()))
        await mac.sharing.sync()
        await phone.sharing.sync()
        let provider = Provider()
        network.off = ["mac.t.ts.net"]
        let runtime = phone.runtime()
        let renewed = try await runtime.freshTokens(runtime.loadCredential(), grant: { refresh, _, _ in try await provider.grant(refresh) })
        XCTAssertEqual(renewed.accessToken, "access-1", "the limits work with every other device off")

        network.off = []
        await phone.sharing.sync()
        await mac.sharing.sync()
        XCTAssertEqual(mac.token(), "access-1")
    }

    func testARefusedRenewalTakesTheSignInTheOthersRenewed() async throws {
        let (mac, phone) = try await makePair()
        try mac.accounts.add(kind: .claude, label: "Work", credential: login("old", refresh: "refresh-0", expiresAt: Date()))
        await mac.sharing.sync()
        await phone.sharing.sync()
        network.off = ["mac.t.ts.net"]
        let runtime = phone.runtime()
        let newer = login("newer", refresh: "refresh-1")
        let tokens = try await runtime.freshTokens(runtime.loadCredential()) { [network, mac] _, _, _ in
            // The Mac renewed it unseen, and comes back as the provider refuses.
            try await MainActor.run {
                try mac.vault.save(newer, for: mac.accounts.accounts[0].id)
                network.off = []
            }
            await mac.sharing.sync()
            throw ProviderError.signInExpired(.claude)
        }
        XCTAssertEqual(tokens.accessToken, "newer")
    }

    func testAMachineWithoutTheKeyPassesASignInOn() async throws {
        let (mac, phone) = try await makePair()
        let server = SignInShelf(fileURL: temporaryFile())
        network.shelves["server.t.ts.net"] = server
        try mac.accounts.add(kind: .claude, label: "Work", credential: login("one-secret"))
        await mac.sharing.sync()
        network.off = ["mac.t.ts.net"]
        await phone.sharing.sync()
        XCTAssertEqual(phone.token(), "one-secret")

        let group = try XCTUnwrap(mac.sharing.key?.group)
        let held = try JSONEncoder().encode(server.items(in: group))
        XCTAssertFalse(String(decoding: held, as: UTF8.self).contains("secret"))
        let (id, item) = try XCTUnwrap(server.items(in: group).first)
        XCTAssertNil(String(decoding: item.box, as: UTF8.self).range(of: "secret"))
        XCTAssertNil(SharingKey().open(item, id: id) as SharedSignIn?)
        XCTAssertNil(mac.sharing.key?.open(.init(version: item.version + 1, box: item.box), id: id) as SharedSignIn?, "an old sign-in can't be passed off as new")
    }

    func testSharingCarriesOnAfterARestart() async throws {
        let defaults = isolatedDefaults()
        let keys = SharingKeyStore.memory()
        func makeSharing() -> SignInSharing {
            SignInSharing(accounts: AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault()),
                          shelf: SignInShelf(fileURL: temporaryFile()), defaults: defaults, keys: keys, network: { .init(own: "mac.t.ts.net") }, fetch: { _ in nil })
        }
        let first = makeSharing()
        first.turnOn()
        try await waitUntil { first.isOn }
        XCTAssertEqual(makeSharing().key, first.key)
        first.turnOff()
        XCTAssertFalse(makeSharing().isOn)
        XCTAssertNil(try keys.load())
    }

    func testNothingStartsWithoutANetwork() async throws {
        let accounts = AccountStore(defaults: isolatedDefaults(), vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault())
        let sharing = SignInSharing(accounts: accounts, shelf: SignInShelf(fileURL: temporaryFile()), defaults: isolatedDefaults(), keys: .memory(),
                                    network: { .init() }, fetch: { _ in nil })
        sharing.turnOn()
        XCTAssertEqual(sharing.state, .asking)
        try await waitUntil { sharing.state == .off }
        XCTAssertNil(sharing.key, "another device may share already, and nobody could say so")
    }
}
