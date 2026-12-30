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
    /// When the user removed its usage. Another machine's older copy doesn't bring that back.
    var removedAt: Date?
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
    func saved() -> [Machine] { all().filter { $0.removedAt == nil } }

    private func all() -> [Machine] {
        if let stored { return stored }
        let machines = Self.read(fileURL)
        stored = machines
        return machines
    }

    private static let readCacheLock = NSLock()
    private nonisolated(unsafe) static var readCache: [String: (fingerprint: StatsFileFingerprint, machines: [Machine])] = [:]

    static func read(_ fileURL: URL = StatsStoragePaths.machinesURL()) -> [Machine] {
        let key = fileURL.path
        let diskFingerprint = StatsFileFingerprint.measure(at: fileURL)
        if let diskFingerprint {
            readCacheLock.lock()
            let hit = readCache[key]
            readCacheLock.unlock()
            if let hit, hit.fingerprint == diskFingerprint {
                return hit.machines
            }
        }
        let decoded = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([Machine].self, from: $0) } ?? []
        if let diskFingerprint {
            readCacheLock.lock()
            readCache[key] = (diskFingerprint, decoded)
            readCacheLock.unlock()
        }
        return decoded
    }

    /// How old the main machine's copy can be to stand in for asking the machine itself.
    private static let copyFreshFor: TimeInterval = 7 * 60

    /// Asks every machine for its usage, or the main one for what it gathered from the others just before.
    /// `isConnected` is false when Tailscale isn't running here.
    func refresh(through main: String? = nil) async -> (machines: [Machine], isConnected: Bool) {
        let before = all()
        let network = network
        guard let status = await Task.detached(operation: { await network() }).value else { return (saved(), false) }

        let known = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let fetch = fetch
        let mainOnline = status.peers.contains { $0.host == main && $0.isOnline } ? main : nil
        let gathered = await Self.gathered(by: mainOnline, fetch: fetch)
        var machines = await withTaskGroup(of: Machine.self) { group in
            for peer in status.peers {
                group.addTask {
                    if let main, let copy = gathered[peer.id], peer.isOnline, peer.host != main,
                       let machine = await Self.take(copy, of: peer, from: main, known: known[peer.id], fetch: fetch) { return machine }
                    return await Self.ask(peer, known: known[peer.id], fetch: fetch)
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        machines = await Self.fillIn(machines, preGathered: mainOnline.map { ($0, Array(gathered.values)) }, fetch: fetch)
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
        save(all().map {
            guard $0.id == id else { return $0 }
            var removed = $0
            (removed.usage, removed.tag, removed.updatedAt, removed.removedAt) = (nil, nil, nil, Date())
            return removed
        })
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
            if let fp = StatsFileFingerprint.measure(at: fileURL) {
                Self.readCacheLock.lock()
                Self.readCache[fileURL.path] = (fp, machines)
                Self.readCacheLock.unlock()
            }
        } catch {
            AppLog.warn(.cache, "saving other machines' stats failed: \(error.logDescription)")
        }
    }

    /// The usage a machine saved of the others, by machine. Without the usage itself.
    private static func gathered(by host: String?, fetch: Fetch) async -> [String: Machine] {
        guard let host, let request = request(host: host, path: MachineServer.savedPath, timeout: 4), let answer = await fetch(request), answer.status == 200,
              let machines = try? JSONDecoder().decode([Machine].self, from: answer.body) else { return [:] }
        return Dictionary(machines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The machine as the main one last saw it. Nil when that is too long ago, or when this device knows better.
    private static func take(_ copy: Machine, of peer: Tailscale.Peer, from main: String, known: Machine?, fetch: Fetch) async -> Machine? {
        guard copy.state == .ready, let updatedAt = copy.updatedAt, abs(updatedAt.timeIntervalSinceNow) < copyFreshFor, updatedAt >= known?.updatedAt ?? known?.removedAt ?? .distantPast,
              // It was updated since.
              known?.version.map({ ReleaseVersion.isNewer($0, than: copy.version ?? "0") }) != true else { return nil }
        var machine = known ?? copy
        if known?.usage == nil || copy.tag == nil || known?.tag != copy.tag {
            guard let saved = await savedCopy(of: peer.id, from: main, fetch: fetch) else { return nil }
            (machine.usage, machine.tag, machine.removedAt) = (saved.usage, saved.tag, nil)
        }
        (machine.name, machine.os, machine.host, machine.version) = (peer.name, peer.os, peer.host, copy.version)
        (machine.state, machine.updatedAt) = (.ready, min(updatedAt, Date()))
        return machine
    }

    /// One machine's usage, from another that saved it.
    private static func savedCopy(of id: String, from host: String, fetch: Fetch) async -> Machine? {
        // An ID that isn't Tailscale's own could make another path of this one.
        guard id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              let request = request(host: host, path: "\(MachineServer.savedPath)/\(id)"), let answer = await fetch(request), answer.status == 200,
              let copy = try? JSONDecoder().decode(Machine.self, from: answer.body), copy.id == id, copy.usage?.version == MachineUsage.currentVersion
        else { return nil }
        return copy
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
            machine.removedAt = nil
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

    /// Gives the machines that didn't answer the newest usage any of the others saved of them.
    private static func fillIn(
        _ machines: [Machine],
        preGathered: (host: String, copies: [Machine])? = nil,
        fetch: @escaping Fetch
    ) async -> [Machine] {
        func isSilent(_ machine: Machine) -> Bool { machine.state == .offline || machine.state == .notSetUp }
        guard machines.contains(where: isSilent) else { return machines }
        let preHost = preGathered?.host
        var copies: [(host: String, copy: Machine)] = preGathered.map { pre in pre.copies.map { (pre.host, $0) } } ?? []
        let remainingHosts = machines.filter { $0.state == .ready }.compactMap(\.host).filter { $0 != preHost }
        if !remainingHosts.isEmpty {
            let fetchedCopies = await withTaskGroup(of: [(host: String, copy: Machine)].self) { group in
                for host in remainingHosts {
                    group.addTask {
                        guard let request = request(host: host, path: MachineServer.savedPath), let answer = await fetch(request), answer.status == 200 else { return [] }
                        return ((try? JSONDecoder().decode([Machine].self, from: answer.body)) ?? []).map { (host, $0) }
                    }
                }
                return await group.reduce(into: []) { $0 += $1 }
            }
            copies += fetchedCopies
        }
        var targets: [(index: Int, id: String, host: String, updatedAt: Date)] = []
        for index in machines.indices where isSilent(machines[index]) {
            let machine = machines[index]
            let known = machine.updatedAt ?? machine.removedAt ?? .distantPast
            let newest = copies.filter { $0.copy.id == machine.id }.max { ($0.copy.updatedAt ?? .distantPast) < ($1.copy.updatedAt ?? .distantPast) }
            guard let newest, let updatedAt = newest.copy.updatedAt, updatedAt > known else { continue }
            targets.append((index, machine.id, newest.host, updatedAt))
        }
        guard !targets.isEmpty else { return machines }
        let fetched = await withTaskGroup(of: (Int, Date, Machine?).self) { group in
            for target in targets {
                group.addTask {
                    let copy = await savedCopy(of: target.id, from: target.host, fetch: fetch)
                    return (target.index, target.updatedAt, copy)
                }
            }
            var out: [(Int, Date, Machine)] = []
            for await (index, updatedAt, copy) in group {
                if let copy { out.append((index, updatedAt, copy)) }
            }
            return out
        }
        var filled = machines
        for (index, updatedAt, copy) in fetched {
            filled[index].usage = copy.usage
            filled[index].tag = copy.tag
            filled[index].version = copy.version
            // The other machine's clock can be ahead.
            filled[index].updatedAt = min(updatedAt, Date())
            filled[index].removedAt = nil
            filled[index].state = .offline
        }
        return filled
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
