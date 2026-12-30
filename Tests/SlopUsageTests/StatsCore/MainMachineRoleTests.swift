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
            guard isMac || isServerOn else { return nil }
            let body = request.httpBody ?? Data()
            switch request.url?.path() {
            case MachineServer.shelfPath: return (isMac ? macShelf : role?.shelf)?.answer(body).map { .init(status: 200, body: $0) }
            case MachineServer.mainPath: return .init(status: role?.takeOver(body) == true ? 200 : 400)
            case MachineServer.limitsPath:
                return role?.limits(refreshing: request.httpMethod == "POST", body: body).map { .init(status: 200, body: $0) } ?? .init(status: 501)
            case MachineServer.antigravityPath:
                return role?.handleAntigravity(body).map { .init(status: Int($0.status.prefix(3))!, body: $0.body) } ?? .init(status: 501)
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
    private func makeRole(
        antigravityCLI: AntigravityCLI = AntigravityCLI(),
        http: any HTTPClient = ClaudeFixtures.anthropic(),
        now: @escaping () -> Date = Date.init
    ) -> MainMachineRole {
        let others = SignInSharing.Network(own: Self.server, others: [Self.mac])
        let role = MainMachineRole(
            shelf: SignInShelf(fileURL: folder.appendingPathComponent("server.json")), defaults: isolatedDefaults(),
            keys: .file(folder.appendingPathComponent("main-key")),
            history: PersistedProviderHistoryStore(fileURL: folder.appendingPathComponent("history.json")),
            antigravityURL: folder.appendingPathComponent("antigravity.json"),
            antigravityCLI: antigravityCLI,
            http: http,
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

    func testTargetedAfterResetRefreshRereadsOneAccountImmediately() async throws {
        let grantsReads = TestSwitch(0)
        let http = RoutingHTTPClient { request in
            if request.isClaudeResetGrantsCheck {
                grantsReads.value += 1
                let left = grantsReads.value == 1 ? 1 : 0
                return ClaudeFixtures.grants(resetsLeft: left)
            }
            if request.url.path == "/api/oauth/usage" {
                return .json(#"{"five_hour":{"utilization":\#(grantsReads.value > 1 ? 0 : 88),"resets_at":"2030-01-01T05:00:00Z"}}"#)
            }
            if request.url.path == "/api/oauth/profile" {
                return .json(#"{"account":{"uuid":"u1"},"organization":{"uuid":"\#(ClaudeFixtures.orgUUID)","organization_type":"claude_max"}}"#)
            }
            if request.url.path.contains("/token") {
                return .json(#"{"access_token":"token-b","refresh_token":"refresh-b","expires_in":3600}"#)
            }
            return .status(404)
        }
        makeRole(http: http)
        let (sharing, _, account) = try await makeMac()
        await sharing.choose(machine)
        try await waitUntil { (try? self.limits()?.accounts.elements.first?.snapshot) != nil }
        XCTAssertEqual(grantsReads.value, 1)

        let item = try XCTUnwrap(sharing.item(of: account.id))
        let body = try JSONEncoder().encode(LimitsRefreshRequest(item: item, afterReset: true))
        let answer = try XCTUnwrap(role?.limits(refreshing: true, body: body))
        let initial = try JSONDecoder().decode(SharedLimits.self, from: answer)
        XCTAssertTrue(initial.isRefreshing)

        try await waitUntil {
            guard let current = try? self.limits() else { return false }
            return !current.isRefreshing && current.accounts.elements.first?.snapshot?.resetGrants?.grants.first?.resetsLeft == 0
        }
        XCTAssertEqual(grantsReads.value, 2, "afterReset bypassed the forced reset-grants cooldown")
    }

    #if !os(Windows)
    func testRemoteAntigravitySignInPersistsAcrossRestartAndSurvivesRoleHandoff() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fakeAgy = folder.appendingPathComponent("agy")
        let authURL = "https://accounts.google.com/o/oauth2/auth?redirect_uri=https%3A%2F%2Fantigravity.google%2Foauth-callback&state=tool"
        try """
        #!/bin/sh
        if [ "$*" = --version ]; then echo '1.6.6'; exit 0; fi
        case "$*" in
          'acp --login --disable-telemetry')
            echo '\(authURL)'
            read -r code
            [ "$code" = 'linux-code' ]
            echo 'Logged in as linux@example.com.'
            ;;
          'usage --json')
            echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.75}]}]}}}'
            ;;
          *) exit 1 ;;
        esac
        """.write(to: fakeAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeAgy.path)

        let cli = AntigravityCLI(root: folder.appendingPathComponent("profiles"), executable: fakeAgy, loginTimeout: .seconds(5))
        makeRole(antigravityCLI: cli)
        let remoteLogin = RemoteAntigravityLogin(
            host: Self.server, machineName: "Server", pollInterval: .milliseconds(10), timeout: .seconds(5),
            fetch: { [network = network!] in await network.send($0) }
        )
        let (codes, input) = AsyncStream.makeStream(of: String.self)
        let result = try await remoteLogin.login(prompt: { _ in
            input.yield("linux-code")
            input.finish()
        }, pastedCode: codes)
        XCTAssertEqual(result.label, "linux@example.com")
        try await waitUntil { (try? self.limits()?.accounts.elements.first?.snapshot) != nil }
        let shared = try XCTUnwrap(limits()?.accounts.elements.first)
        XCTAssertEqual(shared.kind, .antigravity)
        XCTAssertNotNil(shared.identity)
        guard case .progress(_, let used, _, _, _, _)? = shared.snapshot?.line(label: "Session") else { return XCTFail("missing Session") }
        XCTAssertEqual(used, 25)

        // Survives restart even without being main machine (acts as fallback source), and advertises `hasMainKey == false`.
        makeRole(antigravityCLI: cli)
        await role?.pass()
        let restartedLimits = try XCTUnwrap(limits())
        XCTAssertEqual(restartedLimits.accounts.elements.map(\.label), ["linux@example.com"])
        XCTAssertEqual(restartedLimits.hasMainKey, false, "tool without sharing key must advertise hasMainKey=false so clients re-handover")
        XCTAssertEqual(restartedLimits.supportsResetSync, true)

        // Replacement with a nonexistent target fails rather than adding a new account.
        let missingTargetLogin = RemoteAntigravityLogin(
            host: Self.server, machineName: "Server", replaceAccountID: "antigravity@missing",
            pollInterval: .milliseconds(10), timeout: .seconds(5),
            fetch: { [network = network!] in await network.send($0) }
        )
        let (codes2, input2) = AsyncStream.makeStream(of: String.self)
        do {
            _ = try await missingTargetLogin.login(prompt: { _ in
                input2.yield("linux-code")
                input2.finish()
            }, pastedCode: codes2)
            XCTFail("missing replacement target must fail")
        } catch {
            XCTAssertEqual(role?.accounts.accounts.count, 1)
        }

        // Replacement with a different Google email fails and leaves the original account intact.
        let wrongEmailAgy = folder.appendingPathComponent("agy-wrong")
        try """
        #!/bin/sh
        if [ "$*" = --version ]; then echo '1.6.6'; exit 0; fi
        case "$*" in
          'acp --login --disable-telemetry')
            echo '\(authURL)'
            read -r code
            echo 'Logged in as other@example.com.'
            ;;
          'usage --json')
            echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.5}]}]}}}'
            ;;
          *) exit 1 ;;
        esac
        """.write(to: wrongEmailAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrongEmailAgy.path)
        let wrongCLI = AntigravityCLI(root: folder.appendingPathComponent("profiles"), executable: wrongEmailAgy, loginTimeout: .seconds(5))
        makeRole(antigravityCLI: wrongCLI)
        let existingCardID = try XCTUnwrap(role?.accounts.accounts.first?.cardID)
        let originalProfileID = try XCTUnwrap(role?.accounts.accounts.first?.antigravityProfile?.id)
        let mismatchLogin = RemoteAntigravityLogin(
            host: Self.server, machineName: "Server", replaceAccountID: existingCardID,
            pollInterval: .milliseconds(10), timeout: .seconds(5),
            fetch: { [network = network!] in await network.send($0) }
        )
        let (codes3, input3) = AsyncStream.makeStream(of: String.self)
        do {
            _ = try await mismatchLogin.login(prompt: { _ in
                input3.yield("linux-code")
                input3.finish()
            }, pastedCode: codes3)
            XCTFail("different email must fail replacement")
        } catch {
            XCTAssertEqual(role?.accounts.accounts.first?.antigravityProfile?.id, originalProfileID, "original profile must stay intact")
            XCTAssertEqual(role?.accounts.accounts.first?.antigravityProfile?.email, "linux@example.com")
        }

        // Remote removal deletes account and profile.
        let cardID = try XCTUnwrap(limits()?.accounts.elements.first?.id)
        let removed = await RemoteAntigravityLogin.remove(accountID: cardID, on: Self.server) { [network = network!] in
            await network.send($0)
        }
        XCTAssertTrue(removed)
        XCTAssertNil(try limits(), "with no shared sign-ins and no local Antigravity accounts, limits is nil")
    }
    #endif
}
#endif
