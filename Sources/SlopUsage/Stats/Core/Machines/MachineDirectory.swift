import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One of the user's other computers, with the usage it last shared.
struct Machine: Codable, Hashable, Sendable, Identifiable {
    enum State: String, Codable, Sendable {
        case ready
        /// Its first count is still running.
        case counting
        case offline
        case notSetUp
        /// It answered, but not for this user.
        case refused
        /// It shares in a format this version can't read, so one of the two needs an update.
        case incompatible
    }

    let id: String
    var name: String
    var os: String
    var state: State
    var updatedAt: Date?
    var tag: String?
    var usage: MachineUsage?
    /// The name to reach it by. Nil for a machine an older version saved, until it is asked again.
    var host: String?
    /// The SlopUsage it runs. Nil before it answered, and for 0.11 and older, which don't say.
    var version: String?
}

/// Finds the user's other machines on Tailscale and keeps the last usage each one shared, so a machine
/// that is off still counts.
actor MachineDirectory {
    struct Answer: Sendable {
        let status: Int
        var tag: String?
        var version: String?
        var body = Data()
    }

    typealias Fetch = @Sendable (URLRequest) async -> Answer?

    private let fileURL: URL
    private let network: @Sendable () async -> Tailscale.Status?
    private let fetch: Fetch
    private var stored: [Machine]?

    init(
        fileURL: URL = StatsStoragePaths.machinesURL(),
        network: @escaping @Sendable () async -> Tailscale.Status? = Tailscale.status,
        fetch: @escaping Fetch = MachineDirectory.download
    ) {
        self.fileURL = fileURL
        self.network = network
        self.fetch = fetch
    }

    /// The machines as last saved, without asking any of them.
    func saved() -> [Machine] {
        if let stored { return stored }
        let machines = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([Machine].self, from: $0) } ?? []
        stored = machines
        return machines
    }

    /// Asks every machine for its usage. `isConnected` is false when Tailscale isn't running here.
    func refresh() async -> (machines: [Machine], isConnected: Bool) {
        let before = saved()
        let network = network
        guard let status = await Task.detached(operation: { await network() }).value else { return (before, false) }

        let known = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let fetch = fetch
        var machines = await withTaskGroup(of: Machine.self) { group in
            for peer in status.peers {
                group.addTask { await Self.ask(peer, known: known[peer.id], fetch: fetch) }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        // A machine that left the network keeps its usage until the user removes it.
        let present = Set(status.peers.map(\.id))
        machines += saved().filter { !present.contains($0.id) && $0.usage != nil }.map {
            var gone = $0
            gone.state = .offline
            return gone
        }
        machines.sort { $0.name.lowercased() < $1.name.lowercased() }
        save(machines)
        return (machines, true)
    }

    func remove(_ id: String) -> [Machine] {
        save(saved().filter { $0.id != id })
        return saved()
    }

    /// Asks a machine to install the newest release. Nil when it doesn't answer.
    func requestUpdate(of machine: Machine) async -> Int? {
        guard let host = machine.host, let request = Self.request(host: host, path: MachineServer.updatePath, posts: true) else { return nil }
        return await fetch(request)?.status
    }

    /// The version a machine runs now, without counting its usage. Nil when it doesn't answer.
    func version(of machine: Machine) async -> String? {
        guard let host = machine.host, let request = Self.request(host: host, path: MachineServer.updatePath) else { return nil }
        return await fetch(request)?.version
    }

    private func save(_ machines: [Machine]) {
        guard machines != stored else { return }
        stored = machines
        do {
            try StatsStoragePaths.ensureParentDirectory(for: fileURL)
            try JSONEncoder().encode(machines).write(to: fileURL, options: .atomic)
        } catch {
            AppLog.warn(.cache, "saving other machines' stats failed: \(error.logDescription)")
        }
    }

    private static func ask(_ peer: Tailscale.Peer, known: Machine?, fetch: Fetch) async -> Machine {
        var machine = known ?? Machine(id: peer.id, name: peer.name, os: peer.os, state: .offline)
        machine.name = peer.name
        machine.os = peer.os
        machine.host = peer.host
        guard peer.isOnline, var request = request(host: peer.host, path: MachineServer.path) else {
            machine.state = .offline
            return machine
        }
        if machine.usage != nil, let tag = machine.tag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
        let answer = await fetch(request)
        if let answer, answer.status != 403 { machine.version = answer.version }
        switch answer?.status {
        case 200:
            guard let answer, let usage = try? JSONDecoder().decode(MachineUsage.self, from: answer.body),
                  usage.version == MachineUsage.currentVersion
            else {
                machine.state = .incompatible
                return machine
            }
            machine.usage = usage
            machine.tag = answer.tag
            machine.state = .ready
            machine.updatedAt = Date()
        case 304:
            machine.state = .ready
            machine.updatedAt = Date()
        case 503:
            machine.state = .counting
        case 403:
            machine.state = .refused
        case nil:
            // It is on, but SlopUsage didn't answer.
            machine.state = machine.usage == nil ? .notSetUp : .offline
        default:
            machine.state = .incompatible
        }
        return machine
    }

    static func request(host: String, path: String, posts: Bool = false, body: Data? = nil, timeout: TimeInterval = timeout) -> URLRequest? {
        URL(string: "http://\(host):\(MachineServer.port)\(path)").map {
            var request = URLRequest(url: $0, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            if posts || body != nil {
                request.httpMethod = "POST"
                request.httpBody = body
                request.setValue("1", forHTTPHeaderField: MachineServer.updateHeader)
            }
            return request
        }
    }

    @Sendable static func download(_ request: URLRequest) async -> Answer? {
        guard let (body, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return nil }
        return Answer(
            status: http.statusCode, tag: http.value(forHTTPHeaderField: "ETag"),
            version: http.value(forHTTPHeaderField: MachineServer.versionHeader), body: body
        )
    }

    /// Longer than the server waits for a count, and short enough that a machine that ignores us isn't in the way.
    private static let timeout: TimeInterval = 10
    private static let session = {
        let configuration = URLSessionConfiguration.ephemeral
        // Linux ignores the request's own timeout.
        configuration.timeoutIntervalForRequest = timeout
        return URLSession(configuration: configuration)
    }()
}
