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
}

/// Finds the user's other machines on Tailscale and keeps the last usage each one shared, so a machine
/// that is off still counts.
actor MachineDirectory {
    typealias Fetch = @Sendable (_ url: URL, _ tag: String?) async -> (status: Int, tag: String?, body: Data)?

    private let fileURL: URL
    private let network: @Sendable () -> Tailscale.Status?
    private let fetch: Fetch
    private var stored: [Machine]?

    init(
        fileURL: URL = StatsStoragePaths.machinesURL(),
        network: @escaping @Sendable () -> Tailscale.Status? = Tailscale.status,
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
        guard let status = await Task.detached(operation: { network() }).value else { return (before, false) }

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
        guard peer.isOnline, let url = URL(string: "http://\(peer.host):\(MachineServer.port)\(MachineServer.path)") else {
            machine.state = .offline
            return machine
        }
        let answer = await fetch(url, machine.usage == nil ? nil : machine.tag)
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

    @Sendable static func download(_ url: URL, tag: String?) async -> (status: Int, tag: String?, body: Data)? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if let tag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
        guard let (body, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return nil }
        return (http.statusCode, http.value(forHTTPHeaderField: "ETag"), body)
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
