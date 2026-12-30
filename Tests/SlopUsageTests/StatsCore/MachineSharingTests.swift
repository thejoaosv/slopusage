import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SlopUsage

final class MachineSharingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func record(
        _ id: String, chat: String = "chat", model: String = "claude-opus-4-6", minutesAgo: Int = 0, input: Int = 1_000, cost: Double? = nil
    ) -> StatsRecord {
        StatsRecord(
            provider: .claude, timestampMs: Int64(now.timeIntervalSince1970 * 1_000) - Int64(minutesAgo) * 60_000, model: model,
            sessionId: chat, tokens: TokenCounts(uncachedInput: input, cachedInput: 50, cacheCreation: 20, output: 300, reasoning: 100),
            cacheCreation1hTokens: 5, reportedCostUsd: cost, dedupeKey: id
        )
    }

    private func aggregate(_ records: [StatsRecord]) -> StatsSnapshot {
        StatsAggregator.aggregate(localRecords: records, apiHistory: [], sources: [], rates: .bundled, range: .allTime, now: now, calendar: calendar)
    }

    private func sharedAndReceived(_ records: [StatsRecord]) throws -> [StatsRecord] {
        try JSONDecoder().decode(MachineUsage.self, from: JSONEncoder().encode(MachineUsage(records: records))).statsRecords
    }

    // MARK: Usage

    func testSharedUsageGivesTheSameTotalsAsTheLogs() throws {
        let records = [
            record("a"), record("a"), record("b", minutesAgo: 1), record("c", chat: "other", minutesAgo: 90),
            record("d", model: "claude-haiku-4-5", minutesAgo: 60 * 24 * 3), record("e", input: 250_000), record("f", cost: 1.25)
        ]
        let direct = aggregate(records)
        let shared = aggregate(try sharedAndReceived(records))

        XCTAssertEqual(shared.tokens, direct.tokens)
        XCTAssertEqual(shared.totalCostUsd, direct.totalCostUsd, accuracy: 0.000_001)
        XCTAssertGreaterThan(direct.totalCostUsd, 1.25)
        XCTAssertEqual(shared.totalSessions, direct.totalSessions)
        XCTAssertEqual(shared.streak, direct.streak)
    }

    func testAChatOnTwoMachinesCountsOnceAndDifferentChatsAdd() throws {
        let synced = [record("a"), record("b", chat: "other")]
        let once = try sharedAndReceived(synced)
        XCTAssertEqual(aggregate(once + once).tokens, aggregate(once).tokens)

        let elsewhere = try sharedAndReceived([record("c", chat: "third")])
        XCTAssertEqual(aggregate(once + elsewhere).tokens.total, aggregate(synced).tokens.total + elsewhere[0].tokens.total)
    }

    func testSharedUsageNamesNoChat() throws {
        let body = String(decoding: try JSONEncoder().encode(MachineUsage(records: [record("private-key", chat: "private-chat")])), as: UTF8.self)
        XCTAssertFalse(body.contains("private"))
    }

    func testImpossibleCountsAndUnknownProvidersAreLeftOut() throws {
        func rows(_ change: (inout [String: Any]) -> Void) throws -> Int {
            let data = try JSONEncoder().encode(MachineUsage(records: [record("a")]))
            var usage = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var row = try XCTUnwrap((usage["rows"] as? [[String: Any]])?.first)
            change(&row)
            usage["rows"] = [row]
            return try JSONDecoder().decode(MachineUsage.self, from: JSONSerialization.data(withJSONObject: usage)).statsRecords.count
        }
        XCTAssertEqual(try rows { _ in }, 1)
        XCTAssertEqual(try rows { $0["input"] = -1 }, 0)
        XCTAssertEqual(try rows { $0["input"] = Int.max }, 0)
        XCTAssertEqual(try rows { $0["slot"] = Int64.max }, 0)
        XCTAssertEqual(try rows { $0["provider"] = "somethingNew" }, 0)
    }

    // MARK: Tailscale

    private let statusJSON = Data("""
    {"BackendState":"Running",
     "Self":{"ID":"n1","HostName":"mac","DNSName":"mac.tail1.ts.net.","OS":"macOS","UserID":7,"TailscaleIPs":["fd7a::1","100.64.0.1"]},
     "Peer":{
      "a":{"ID":"n2","HostName":"server","DNSName":"server.tail1.ts.net.","OS":"linux","UserID":7,"Online":true},
      "b":{"ID":"n3","HostName":"localhost","DNSName":"phone.tail1.ts.net.","OS":"iOS","UserID":7,"Online":true},
      "c":{"ID":"n4","HostName":"friend","DNSName":"friend.tail2.ts.net.","OS":"linux","UserID":8,"Online":true},
      "d":{"ID":"n5","HostName":"tagged","DNSName":"tagged.tail1.ts.net.","OS":"linux","UserID":9,"Tags":["tag:server"],"Online":false},
      "e":{"ID":"n6","HostName":"exit","DNSName":"exit.mullvad.ts.net.","OS":"linux","UserID":9,"Tags":["tag:mullvad-exit-node"],"Online":true}}}
    """.utf8)

    func testOnlyTheUsersComputersAreAsked() throws {
        let status = try XCTUnwrap(Tailscale.parseStatus(statusJSON))
        XCTAssertEqual(status.address, "100.64.0.1")
        XCTAssertFalse(status.isTagged)
        XCTAssertEqual(status.peers.map(\.host), ["server.tail1.ts.net", "tagged.tail1.ts.net"])
        XCTAssertEqual(status.peers.map(\.isOnline), [true, false])
        XCTAssertNil(Tailscale.parseStatus(Data(#"{"BackendState":"Stopped"}"#.utf8)))
        XCTAssertEqual(status.own, Tailscale.Peer(id: "n1", name: "mac", host: "mac.tail1.ts.net", os: "macOS", isOnline: true))
    }

    func testOnlyTheOwnerIsAnswered() throws {
        let owner = try XCTUnwrap(Tailscale.parseOwner(Data(#"{"Node":{},"UserProfile":{"ID":7,"LoginName":"Me@example.com"}}"#.utf8)))
        let other = Tailscale.Owner(userID: 8, login: "other@example.com")
        let status = Tailscale.Status(address: "100.64.0.1", userID: 7, isTagged: false, peers: [])
        let tagged = Tailscale.Status(address: "100.64.0.1", userID: 7, isTagged: true, peers: [])

        XCTAssertTrue(MachineServer.allows(owner, on: status, allowedLogin: nil))
        XCTAssertFalse(MachineServer.allows(other, on: status, allowedLogin: nil))
        XCTAssertFalse(MachineServer.allows(nil, on: status, allowedLogin: nil))
        XCTAssertFalse(MachineServer.allows(owner, on: tagged, allowedLogin: nil))
        XCTAssertTrue(MachineServer.allows(owner, on: tagged, allowedLogin: "me@example.com"))
        XCTAssertFalse(MachineServer.allows(other, on: tagged, allowedLogin: "me@example.com"))
    }

    // MARK: Server

    private func answer(_ server: MachineServer, _ head: String, isAllowed: Bool = true) -> String {
        String(decoding: server.respond(to: head, caller: { isAllowed ? "laptop" : nil }), as: UTF8.self)
    }

    func testServerAnswersOnlyAllowedCallersAndSkipsUnchangedUsage() throws {
        let records = [record("a")]
        let source = SharedUsageSource { $0.publish(records) }
        let server = MachineServer(source: source, version: "0.12.0") { false }
        let request = "GET /v1/usage HTTP/1.1\r\nHost: server.tail1.ts.net:47613\r\n"

        XCTAssertTrue(answer(server, request + "\r\n", isAllowed: false).hasPrefix("HTTP/1.1 403"))
        XCTAssertTrue(answer(server, "GET /other HTTP/1.1\r\nHost: 100.64.0.1\r\n\r\n").hasPrefix("HTTP/1.1 404"))
        XCTAssertTrue(answer(server, "POST /v1/usage HTTP/1.1\r\nHost: 100.64.0.1\r\n\r\n").hasPrefix("HTTP/1.1 400"))
        XCTAssertTrue(answer(server, "").hasPrefix("HTTP/1.1 400"))
        // A web page that points its own name here.
        XCTAssertTrue(answer(server, "GET /v1/usage HTTP/1.1\r\nHost: example.com:47613\r\n\r\n").hasPrefix("HTTP/1.1 400"))

        XCTAssertTrue(answer(server, request + "\r\n").hasPrefix("HTTP/1.1 200"))
        let tag = try XCTUnwrap(source.latest(patience: 0)?.tag)
        XCTAssertTrue(answer(server, request + "If-None-Match: \(tag)\r\n\r\n").hasPrefix("HTTP/1.1 304"))
    }

    func testOnlyTheOwnersOwnAppCanStartAnUpdate() {
        let started = expectation(description: "The update starts once")
        let source = SharedUsageSource { _ in }
        let server = MachineServer(source: source, version: "0.12.0") { started.fulfill(); return true }
        let head = "/v1/update HTTP/1.1\r\nHost: server.tail1.ts.net:47613\r\n"
        let asked = "POST \(head)SlopUsage-Update: 1\r\n\r\n"

        XCTAssertTrue(answer(server, "POST \(head)\r\n").hasPrefix("HTTP/1.1 400"), "a web page can't send the header")
        XCTAssertTrue(answer(server, "OPTIONS \(head)\r\n").hasPrefix("HTTP/1.1 400"))
        XCTAssertTrue(answer(server, asked.replacingOccurrences(of: "server.tail1.ts.net", with: "example.com")).hasPrefix("HTTP/1.1 400"))
        let refused = answer(server, asked, isAllowed: false)
        XCTAssertTrue(refused.hasPrefix("HTTP/1.1 403"))
        XCTAssertFalse(refused.contains("0.12.0"), "strangers don't learn the version")
        XCTAssertTrue(answer(server, "GET \(head)\r\n").contains("SlopUsage-Version: 0.12.0\r\n"))

        XCTAssertTrue(answer(server, asked).hasPrefix("HTTP/1.1 202"))
        wait(for: [started], timeout: 1)
        XCTAssertTrue(answer(MachineServer(source: source, version: "dev") { false }, asked).hasPrefix("HTTP/1.1 501"))
    }

    func testAnIPhoneGetsTheMachinesAndTheLimitsOnlyWhenTheyAreShared() throws {
        let status = try XCTUnwrap(Tailscale.parseStatus(statusJSON))
        let source = SharedUsageSource { _ in }
        let server = MachineServer(source: source, version: "0.13.0", network: { status }, limits: { refreshing, _ in Data((refreshing ? "read again" : "limits").utf8) }) { false }
        func request(_ line: String, _ headers: String = "") -> String { "\(line) HTTP/1.1\r\nHost: mac.tail1.ts.net\r\n\(headers)\r\n" }

        XCTAssertTrue(answer(server, request("GET /v1/limits"), isAllowed: false).hasPrefix("HTTP/1.1 403"))
        XCTAssertTrue(answer(server, request("GET /v1/machines"), isAllowed: false).hasPrefix("HTTP/1.1 403"))
        XCTAssertTrue(answer(server, request("POST /v1/limits")).hasPrefix("HTTP/1.1 400"), "a web page can't start a read")

        XCTAssertTrue(answer(server, request("GET /v1/limits")).hasSuffix("\r\n\r\nlimits"))
        XCTAssertTrue(answer(server, request("POST /v1/limits", "SlopUsage-Update: 1\r\n")).hasSuffix("\r\n\r\nread again"))

        let machines = try XCTUnwrap(answer(server, request("GET /v1/machines")).components(separatedBy: "\r\n\r\n").last)
        XCTAssertEqual(try JSONDecoder().decode([Tailscale.Peer].self, from: Data(machines.utf8)), [try XCTUnwrap(status.own)] + status.peers)

        let silent = MachineServer(source: source, version: "0.13.0", network: { nil }) { false }
        XCTAssertTrue(answer(silent, request("GET /v1/limits")).hasPrefix("HTTP/1.1 501"))
        XCTAssertTrue(answer(silent, request("GET /v1/machines")).hasPrefix("HTTP/1.1 503"))
    }

    func testAnIPhoneThatDisconnectsSaysSo() throws {
        let left = expectation(description: "The Mac hears of it once")
        let server = MachineServer(source: SharedUsageSource { _ in }, version: "0.14.0", phone: { name, isLeaving in
            XCTAssertEqual(name, "laptop")
            XCTAssertTrue(isLeaving)
            left.fulfill()
        }) { false }
        let head = "POST /v1/leave HTTP/1.1\r\nHost: mac.tail1.ts.net\r\n"
        XCTAssertTrue(answer(server, head + "SlopUsage-Update: 1\r\n\r\n", isAllowed: false).hasPrefix("HTTP/1.1 403"))
        XCTAssertTrue(answer(server, head + "\r\n").hasPrefix("HTTP/1.1 400"), "a web page can't send the header")
        XCTAssertTrue(answer(server, head + "SlopUsage-Update: 1\r\n\r\n").hasPrefix("HTTP/1.1 200"))
        wait(for: [left], timeout: 1)

        let phone = Tailscale.parseOwner(Data(#"{"Node":{"ComputedName":"iphone","Hostinfo":{"OS":"iOS"}},"UserProfile":{"ID":7,"LoginName":"me@example.com"}}"#.utf8))
        XCTAssertEqual(phone?.os, "iOS")
    }

    func testAFirstCountThatIsStillRunningGivesNothingYet() {
        XCTAssertNil(SharedUsageSource { _ in }.latest(patience: 0.05))
    }

    func testSocketCarriesARequestAndStopsWhenClosed() async throws {
        let port = UInt16.random(in: 50_000...60_000)
        let listener = try XCTUnwrap(TCPSocket.listen(address: "127.0.0.1", port: port))
        let ended = expectation(description: "The server loop ends")
        let records = [record("a")]
        let server = MachineServer(source: SharedUsageSource { $0.publish(records) }, version: "0.12.0", join: { body, machine in ("202 Accepted", Data("\(machine) \(body.count)".utf8)) }) { false }
        Thread {
            while let (connection, peer) = listener.accept() {
                XCTAssertTrue(peer.hasPrefix("127.0.0.1:"))
                let request = MachineServer.readRequest(from: connection)
                connection.send(server.respond(to: request.head, body: request.body, caller: { "laptop" }))
                connection.close()
            }
            ended.fulfill()
        }.start()

        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(MachineServer.path)")), cachePolicy: .reloadIgnoringLocalCacheData)
        let first = await MachineDirectory.download(request)
        XCTAssertEqual(first?.status, 200)
        XCTAssertEqual(try JSONDecoder().decode(MachineUsage.self, from: XCTUnwrap(first?.body)).statsRecords.count, 1)
        XCTAssertEqual(first?.version, "0.12.0")
        request.setValue(first?.tag, forHTTPHeaderField: "If-None-Match")
        let second = await MachineDirectory.download(request)
        XCTAssertEqual(second?.status, 304)

        // A body comes whole, however many pieces it takes. Swift's own client stalls on Windows past about 130 KB.
        #if os(Windows)
        let size = 60_000
        #else
        let size = 300_000
        #endif
        var post = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(MachineServer.joinPath)")))
        post.httpMethod = "POST"
        post.httpBody = Data(count: size)
        let refused = await MachineDirectory.download(post)
        XCTAssertEqual(refused?.status, 400, "a web page can't send the header")
        post.setValue("1", forHTTPHeaderField: MachineServer.updateHeader)
        let joined = await MachineDirectory.download(post)
        XCTAssertEqual(joined?.status, 202)
        XCTAssertEqual(joined?.body, Data("laptop \(size)".utf8))

        listener.close()
        await fulfillment(of: [ended], timeout: 5)
    }

    // MARK: Directory

    func testAMachineThatIsOffKeepsItsLastUsageUntilRemoved() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/machines.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let body = try JSONEncoder().encode(MachineUsage(records: [record("a")]))

        func status(_ peers: [Tailscale.Peer]) -> Tailscale.Status {
            Tailscale.Status(address: "100.64.0.1", userID: 7, isTagged: false, peers: peers)
        }
        func peer(isOnline: Bool) -> Tailscale.Peer {
            Tailscale.Peer(id: "n2", name: "server", host: "server.tail1.ts.net", os: "linux", isOnline: isOnline)
        }
        func directory(_ peers: [Tailscale.Peer], _ answer: MachineDirectory.Answer?) -> MachineDirectory {
            let status = status(peers)
            return MachineDirectory(fileURL: file, network: { status }, fetch: { _ in answer })
        }

        let unset = await directory([peer(isOnline: true)], nil).refresh()
        XCTAssertEqual(unset.machines.map(\.state), [.notSetUp])
        let ready = await directory([peer(isOnline: true)], .init(status: 200, tag: "\"t\"", version: "0.12.0", body: body)).refresh()
        XCTAssertEqual(ready.machines.map(\.state), [.ready])
        XCTAssertEqual(ready.machines.map(\.version), ["0.12.0"])
        let newer = await directory([peer(isOnline: true)], .init(status: 200, body: Data(#"{"version":2,"rows":[]}"#.utf8))).refresh()
        XCTAssertEqual(newer.machines.map(\.state), [.incompatible])
        let off = await directory([peer(isOnline: false)], nil).refresh()
        XCTAssertEqual(off.machines.map(\.state), [.offline])
        XCTAssertEqual(off.machines.first?.usage?.statsRecords.count, 1)

        let gone = directory([], nil)
        let left = await gone.refresh()
        XCTAssertEqual(left.machines.compactMap(\.usage).count, 1)
        let removed = await gone.remove("n2")
        XCTAssertTrue(removed.isEmpty)
        let reopened = await directory([], nil).saved()
        XCTAssertTrue(reopened.isEmpty)
    }

    func testAMachineThatIsOffCountsWithWhatAnotherOneSaved() async throws {
        let usage = MachineUsage(records: [record("a")])
        func date(_ minutesAgo: Double) -> Date { Date(timeIntervalSinceNow: -minutesAgo * 60) }
        func server(savedAt date: Date) -> MachineServer {
            MachineServer(source: SharedUsageSource { $0.publish([]) }, version: "0.14.0", saved: {
                [Machine(id: "desk", name: "desk", os: "windows", state: .ready, updatedAt: date, tag: "\"t\"", usage: usage, version: "0.13.0"),
                 Machine(id: "new", name: "new", os: "linux", state: .notSetUp)]
            }) { false }
        }
        let (older, newer) = (date(90), date(60))
        let servers = ["mac.t.ts.net": server(savedAt: older), "studio.t.ts.net": server(savedAt: newer)]
        actor Asked {
            var paths: [String] = []
            func add(_ path: String) { paths.append(path) }
        }
        let asked = Asked()
        func directory(_ file: URL) -> MachineDirectory {
            MachineDirectory(fileURL: file, network: {
                Tailscale.Status(address: "100.64.0.1", userID: 7, isTagged: false, peers: [
                    .init(id: "mac", name: "mac", host: "mac.t.ts.net", os: "macOS", isOnline: true),
                    .init(id: "studio", name: "studio", host: "studio.t.ts.net", os: "macOS", isOnline: true),
                    .init(id: "desk", name: "desk", host: "desk.t.ts.net", os: "windows", isOnline: false),
                    .init(id: "new", name: "new", host: "new.t.ts.net", os: "linux", isOnline: false)
                ])
            }, fetch: { request in
                let url = request.url!
                await asked.add(url.host()! + url.path())
                guard let server = servers[url.host()!] else { return nil }
                let answer = server.respond(to: "GET \(url.path()) HTTP/1.1\r\nHost: \(url.host()!)\r\n\r\n", caller: { "iphone" })
                let end = answer.range(of: Data("\r\n\r\n".utf8))!
                return .init(status: Int(String(decoding: answer[9..<12], as: UTF8.self))!, body: Data(answer[end.upperBound...]))
            })
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/machines.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let phone = directory(file)
        let machines = await phone.refresh().machines
        let desk = try XCTUnwrap(machines.first { $0.id == "desk" })
        XCTAssertEqual(desk.usage, usage)
        XCTAssertEqual(desk.state, .offline)
        XCTAssertEqual(desk.version, "0.13.0")
        XCTAssertEqual(try XCTUnwrap(desk.updatedAt).timeIntervalSince(newer), 0, accuracy: 0.01, "the newest copy wins")
        XCTAssertNil(machines.first { $0.id == "new" }?.usage)

        _ = await phone.refresh()
        let sent = await asked.paths.filter { $0.hasSuffix("/desk") }
        XCTAssertEqual(sent, ["studio.t.ts.net/v1/saved/desk"], "a copy it has isn't sent again")

        _ = await phone.remove("desk")
        let again = await directory(file).refresh().machines.first { $0.id == "desk" }
        XCTAssertNotNil(again)
        XCTAssertNil(again?.usage, "what the user removed doesn't come back")
    }

    func testTheMainMachineAnswersForTheOthersWhileItsCopyIsFresh() async throws {
        let usage = MachineUsage(records: [record("a")])
        actor World {
            var savedAt = Date()
            var paths: [String] = []
            func set(_ date: Date) { savedAt = date }
            func ask(_ path: String) -> Date { paths.append(path); return savedAt }
            func takePaths() -> [String] { defer { paths = [] }; return paths.sorted() }
        }
        let world = World()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/machines.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let directory = MachineDirectory(fileURL: file, network: {
            Tailscale.Status(address: "100.64.0.1", userID: 7, isTagged: false, peers: [
                .init(id: "main", name: "main", host: "main.t.ts.net", os: "linux", isOnline: true),
                .init(id: "desk", name: "desk", host: "desk.t.ts.net", os: "windows", isOnline: true)
            ])
        }, fetch: { request in
            let url = request.url!
            let savedAt = await world.ask(url.host()! + url.path())
            let server = MachineServer(source: SharedUsageSource { $0.publish([]) }, version: "0.15.0", saved: {
                [Machine(id: "desk", name: "desk", os: "windows", state: .ready, updatedAt: savedAt, tag: "\"t\"", usage: usage, version: "0.15.0")]
            }) { false }
            let answer = server.respond(to: "GET \(url.path()) HTTP/1.1\r\nHost: \(url.host()!)\r\n\r\n", caller: { "iphone" })
            let end = answer.range(of: Data("\r\n\r\n".utf8))!
            return .init(status: Int(String(decoding: answer[9..<12], as: UTF8.self))!, version: "0.15.0", body: Data(answer[end.upperBound...]))
        })
        let list = "main.t.ts.net/v1/saved", own = "main.t.ts.net/v1/usage"

        let first = await directory.refresh(through: "main.t.ts.net").machines.first { $0.id == "desk" }
        XCTAssertEqual(first?.usage, usage)
        XCTAssertEqual(first?.state, .ready)
        var asked = await world.takePaths()
        XCTAssertEqual(asked, [list, "\(list)/desk", own], "desk itself wasn't asked")

        await world.set(Date())
        _ = await directory.refresh(through: "main.t.ts.net")
        asked = await world.takePaths()
        XCTAssertEqual(asked, [list, own], "usage it has isn't sent again")

        await world.set(Date(timeIntervalSinceNow: -20 * 60))
        _ = await directory.refresh(through: "main.t.ts.net")
        asked = await world.takePaths()
        XCTAssertEqual(asked, ["desk.t.ts.net/v1/usage", list, own], "an old copy isn't good enough")
    }

    func testRefreshSaysWhenTailscaleIsNotConnected() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)/machines.json")
        let directory = MachineDirectory(fileURL: file, network: { nil }, fetch: { _ in nil })
        let result = await directory.refresh()
        XCTAssertFalse(result.isConnected)
    }

    // MARK: Versions

    func testOnlyANewerStableReleaseInstalls() {
        XCTAssertTrue(ReleaseVersion.isNewer("0.10.0", than: "0.9.1"))
        XCTAssertTrue(ReleaseVersion.isNewer("0.10.0", than: "0.10.0-test.2"))
        XCTAssertFalse(ReleaseVersion.isNewer("0.10.0", than: "0.10.0"))
        XCTAssertFalse(ReleaseVersion.isNewer("0.9.9", than: "0.10.0"))
        XCTAssertFalse(ReleaseVersion.isNewer("0.11.0-beta.1", than: "0.10.0"))
        XCTAssertFalse(ReleaseVersion.isNewer("9.9.9", than: "dev"))
        XCTAssertFalse(ReleaseVersion.isNewer("<html>", than: "0.10.0"))
    }

    func testOnlyAVersionIsReadFromTheReleaseFile() {
        XCTAssertEqual(ReleaseVersion.parse(Data("0.12.0\n".utf8)), "0.12.0")
        XCTAssertNil(ReleaseVersion.parse(Data("<html>".utf8)))
    }
}
