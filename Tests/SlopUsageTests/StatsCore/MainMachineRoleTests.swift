// Only in the Linux and Windows package.
#if SLOPUSAGE_TOOL
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SlopUsage

/// The tool as the main machine of a Mac, which is played by its `SignInSharing`.
@MainActor
final class MainMachineRoleTests: XCTestCase {
    private static let mac = "mac.tail1.ts.net", server = "server.tail1.ts.net"

    /// Carries requests to the two machines, as `MachineServer` does.
    @MainActor
    private final class Network {
        let macShelf: SignInShelf
        var role: MainMachineRole?
        var isServerOn = true

        init(macShelf: SignInShelf) { self.macShelf = macShelf }

        func send(_ request: URLRequest) -> MachineDirectory.Answer? {
            let isMac = request.url?.host() == mac
            guard let body = request.httpBody, isMac || isServerOn else { return nil }
            switch request.url?.path() {
            case MachineServer.shelfPath: return (isMac ? macShelf : role?.shelf)?.answer(body).map { .init(status: 200, body: $0) }
            case MachineServer.mainPath: return .init(status: role?.takeOver(body) == true ? 200 : 400)
            default: return nil
            }
        }
    }

    private var folder = URL(fileURLWithPath: "/")
    private var network: Network!
    private var role: MainMachineRole? { network.role }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)")
        network = Network(macShelf: SignInShelf(fileURL: folder.appendingPathComponent("mac.json")))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    private func makeRole(now: @escaping () -> Date = Date.init) -> MainMachineRole {
        let others = SignInSharing.Network(own: Self.server, others: [Self.mac])
        let role = MainMachineRole(
            shelf: SignInShelf(fileURL: folder.appendingPathComponent("server.json")), defaults: isolatedDefaults(),
            keys: .file(folder.appendingPathComponent("main-key")),
            history: PersistedProviderHistoryStore(fileURL: folder.appendingPathComponent("history.json")), http: ClaudeFixtures.anthropic(),
            network: { others }, fetch: { [network = network!] in await network.send($0) }, gatherUsage: {}, now: now
        )
        network.role = role
        return role
    }

    /// A Mac that shares one Claude account whose access token ran out.
    private func makeMac() async throws -> (sharing: SignInSharing, accounts: AccountStore, account: Account) {
        let defaults = isolatedDefaults()
        let accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault())
        let account = try accounts.add(kind: .claude, label: "Work", credential: .oauth(OAuthTokens(
            accessToken: "token-a", refreshToken: "refresh-a", expiresAt: Date().addingTimeInterval(-60), extras: [OAuthTokens.identityKey: "me"]
        )))
        let others = SignInSharing.Network(own: Self.mac, others: [Self.server])
        let sharing = SignInSharing(
            accounts: accounts, shelf: network.macShelf, defaults: defaults, keys: .memory(), network: { others },
            fetch: { [network = network!] in await network.send($0) }
        )
        sharing.turnOn()
        try await waitUntil { sharing.isOn }
        return (sharing, accounts, account)
    }

    private var machine: MainMachine { MainMachine(host: Self.server, name: "Server", os: "linux", timeZone: "Asia/Tokyo") }

    private func limits() throws -> SharedLimits? {
        try role?.limits(refreshing: false).map { try JSONDecoder().decode(SharedLimits.self, from: $0) }
    }

    private func token(of account: Account, in accounts: AccountStore) throws -> String? {
        guard case .oauth(let tokens)? = try accounts.credential(for: account.id) else { return nil }
        return tokens.accessToken
    }

    func testTheChosenMachineChecksTheAccountsAndRenewsForTheMac() async throws {
        makeRole()
        XCTAssertNil(try limits(), "nobody chose it")
        let (sharing, accounts, account) = try await makeMac()

        let isChosen = await sharing.choose(machine)
        XCTAssertTrue(isChosen)
        try await waitUntil { (try? self.limits()?.accounts.elements.first?.snapshot) != nil }
        let shared = try XCTUnwrap(limits()?.accounts.elements.first)
        XCTAssertEqual(shared.item, sharing.item(of: account.id))
        XCTAssertEqual(shared.label, "Work")
        guard case .progress(_, let used, _, _, _, _)? = shared.snapshot?.line(label: "Session") else { return XCTFail("no reading") }
        XCTAssertEqual(used, 42)

        await sharing.sync()
        XCTAssertEqual(try token(of: account, in: accounts), "token-b", "the Mac has the sign-in the server renewed")
    }

    func testItCarriesOnAfterARestartAndForgetsAllOnceItIsReplaced() async throws {
        makeRole()
        let (sharing, _, _) = try await makeMac()
        await sharing.choose(machine)
        let key = folder.appendingPathComponent("main-key")
        XCTAssertTrue(FileManager.default.fileExists(atPath: key.path))
        #if !os(Windows)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: key.path)[.posixPermissions] as? Int, 0o600)
        #endif

        makeRole()
        await role?.pass()
        XCTAssertEqual(try limits()?.accounts.elements.map(\.label), ["Work"])

        // It hears of it late, because it was off.
        network.isServerOn = false
        await sharing.choose(nil)
        network.isServerOn = true
        await role?.pass()
        XCTAssertNil(try limits())
        XCTAssertFalse(FileManager.default.fileExists(atPath: key.path))
    }

    func testTheMacTurningSharingOffEndsItAtOnceWhateverThreadAsks() async throws {
        makeRole()
        let (sharing, _, _) = try await makeMac()
        await sharing.choose(machine)
        await role?.signIns.sync()

        // As the server asks, which has a thread of its own.
        let role = try XCTUnwrap(role)
        let answer = await withCheckedContinuation { continuation in
            Thread { continuation.resume(returning: SlopUsageTool.onMainActor { role.limits(refreshing: false) }) }.start()
        }
        XCTAssertNotNil(answer)

        sharing.releaseMain()
        sharing.turnOff()
        try await waitUntil { !role.signIns.isOn }
        XCTAssertNil(try limits())
    }

    func testItGivesUpWhenNoDeviceAsksAnyMore() async throws {
        let clock = TestClock(Date())
        let role = makeRole { clock.now }
        let (sharing, _, _) = try await makeMac()
        await sharing.choose(machine)
        await role.pass()
        XCTAssertTrue(role.signIns.isOn)

        clock.set(Date().addingTimeInterval(8 * 24 * 60 * 60))
        await role.pass()
        XCTAssertFalse(role.signIns.isOn)
    }

    func testARequestWithoutAKeyChangesNothing() throws {
        makeRole()
        XCTAssertEqual(role?.takeOver(Data("{}".utf8)), false)
        XCTAssertNil(try limits())
    }
}
#endif
