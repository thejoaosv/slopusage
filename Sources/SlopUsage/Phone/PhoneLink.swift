import Foundation
import Observation

/// An iPhone's link to one of the user's computers, over Tailscale. It names the others, and a Mac also gives
/// the limits of its accounts. What it last said is kept, so the app opens with it.
// shortcut: limits come from one Mac, let the link hold several when someone keeps different accounts on two.
@MainActor
@Observable
final class PhoneLink {
    enum State: String, Sendable {
        case idle
        case connected
        /// It answers, but it is no Mac or doesn't share its limits. Its usage still counts in Stats.
        case withoutLimits
        case unreachable
        /// It is signed in to Tailscale as someone else.
        case refused
        /// One of the two needs an update.
        case incompatible
    }

    static let hostKey = "phoneLinkHost"
    static let fetchedKey = "phoneLinkFetchedAt"
    static let duplicatesKey = "phoneLinkDuplicates"

    private(set) var host: String?
    private(set) var state = State.idle
    private(set) var limits: SharedLimits?
    private(set) var fetchedAt: Date?
    /// The Mac's accounts this iPhone signs in to itself, which show once, as the iPhone's own.
    private(set) var duplicates: Set<String>
    /// Called when the host, the accounts or their readings change.
    @ObservationIgnored var didChange: () -> Void = {}

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let fetch: MachineDirectory.Fetch
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let now: () -> Date
    /// What the Mac's code let this iPhone share sign-ins with, until it is used.
    @ObservationIgnored private var code: String?
    @ObservationIgnored private var running: (task: Task<Void, Never>, isForced: Bool)?
    @ObservationIgnored private var askedAt = Date.distantPast
    @ObservationIgnored private var forcedAt = Date.distantPast

    init(
        defaults: UserDefaults,
        fileURL: URL = StatsStoragePaths.limitsURL(),
        pollInterval: Duration = .seconds(1.5),
        now: @escaping () -> Date = Date.init,
        fetch: @escaping MachineDirectory.Fetch = MachineDirectory.download
    ) {
        self.defaults = defaults
        self.fileURL = fileURL
        self.pollInterval = pollInterval
        self.now = now
        self.fetch = fetch
        host = defaults.string(forKey: Self.hostKey).flatMap(Self.host(in:))
        fetchedAt = defaults.object(forKey: Self.fetchedKey) as? Date
        duplicates = Set(defaults.stringArray(forKey: Self.duplicatesKey) ?? [])
        if host != nil {
            limits = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(SharedLimits.self, from: $0) }
        }
    }

    /// The Mac's accounts to list.
    var accounts: [SharedAccount] { limits?.accounts.elements.filter { !duplicates.contains($0.id) } ?? [] }

    func account(_ id: String) -> SharedAccount? { limits?.accounts.elements.first { $0.id == id } }

    /// The machine a user typed, or the one in a link a Mac shows as a QR code. Only names inside a Tailscale
    /// network count, so a link can't send the iPhone anywhere else.
    static func host(in text: String) -> String? {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let link = URLComponents(string: name), link.scheme == "slopusage" {
            guard link.host == "connect", let host = link.queryItems?.first(where: { $0.name == "host" })?.value else { return nil }
            name = host
        }
        if name.hasSuffix(".") { name.removeLast() }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 4, name.hasSuffix(".ts.net"), name.count <= 253,
              labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } })
        else { return nil }
        return name
    }

    /// The one-time code in a link a Mac shows.
    static func code(in text: String) -> String? {
        guard host(in: text) != nil else { return nil }
        let code = URLComponents(string: text)?.queryItems?.first { $0.name == "code" }?.value
        return code.flatMap { $0.count == 64 && $0.allSatisfy(\.isHexDigit) ? $0 : nil }
    }

    static func link(to host: String, code: String) -> URL { URL(string: "slopusage://connect?host=\(host)&code=\(code)")! }

    func takeCode() -> String? {
        defer { code = nil }
        return code
    }

    /// Links to `host` once it answers. A machine that can't be used changes nothing.
    func connect(to host: String, code: String? = nil) async -> State {
        let answer = await Self.read(host, refreshing: false, fetch: fetch)
        guard [.connected, .withoutLimits].contains(answer.state) else { return answer.state }
        running?.task.cancel()
        running = nil
        self.host = host
        self.code = code
        defaults.set(host, forKey: Self.hostKey)
        apply(answer)
        if answer.limits == nil { keep(nil) }
        didChange()
        return answer.state
    }

    func disconnect(from others: [String] = []) {
        let asked = Set(others + (host.map { [$0] } ?? []))
        Task { [fetch] in
            for host in asked {
                guard let request = MachineDirectory.request(host: host, path: MachineServer.leavePath, posts: true) else { continue }
                Task { _ = await fetch(request) }
            }
        }
        running?.task.cancel()
        running = nil
        code = nil
        host = nil
        state = .idle
        setDuplicates([])
        for key in [Self.hostKey, Self.fetchedKey] { defaults.removeObject(forKey: key) }
        fetchedAt = nil
        keep(nil)
        didChange()
    }

    func setDuplicates(_ ids: Set<String>) {
        guard ids != duplicates else { return }
        duplicates = ids
        defaults.set(ids.sorted(), forKey: Self.duplicatesKey)
    }

    /// Removes accounts that were just deleted remotely on the linked Mac so cached limits don't resurrect them.
    func dropAccounts(ids: Set<String>) {
        guard var current = limits, !ids.isEmpty else { return }
        let before = current.accounts.elements.count
        current.accounts.elements.removeAll { ids.contains($0.id) }
        guard current.accounts.elements.count != before else { return }
        keep(current)
    }

    /// Asks for the limits, and with `forced` has the Mac read them again first. Every account's refresh calls
    /// this, so calls at the same time share one answer.
    func refresh(forced: Bool = false) async {
        guard host != nil else { return }
        if let running {
            await running.task.value
            if !forced || running.isForced { return }
        }
        guard now().timeIntervalSince(forced ? forcedAt : askedAt) > 10 else { return }
        let task = Task { await ask(refreshing: forced) }
        running = (task, forced)
        await task.value
        if running?.task == task { running = nil }
    }

    /// Cancels any active linked-Mac fetch cleanly (e.g. when iOS moves to the background).
    func cancelInFlight() {
        running?.task.cancel()
        running = nil
    }

    /// Allows an immediate retry after returning to foreground or opening Machines when previously unreachable.
    func clearThrottle() {
        if state == .unreachable { askedAt = .distantPast }
    }

    private func ask(refreshing: Bool) async {
        guard let host else { return }
        var answer = await Self.follow(host, refreshing: refreshing, pollInterval: pollInterval, fetch: fetch)
        #if os(iOS)
        if answer.state == .unreachable, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled, self.host == host else { return }
            answer = await Self.follow(host, refreshing: refreshing, pollInterval: pollInterval, fetch: fetch)
        }
        #endif
        guard !Task.isCancelled, self.host == host else { return }
        askedAt = now()
        if refreshing { forcedAt = askedAt }
        let before = limits
        apply(answer)
        if limits != before { didChange() }
    }

    private func apply(_ answer: Answer) {
        state = answer.state
        guard let limits = answer.limits else {
            // It stopped sharing, so what it shared goes. A machine that is off keeps its last readings.
            if answer.state == .withoutLimits, self.limits != nil { keep(nil) }
            return
        }
        fetchedAt = now()
        defaults.set(fetchedAt, forKey: Self.fetchedKey)
        keep(limits)
    }

    private func keep(_ limits: SharedLimits?) {
        self.limits = limits
        do {
            guard let limits else {
                if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
                return
            }
            try StatsStoragePaths.ensureParentDirectory(for: fileURL)
            try JSONEncoder().encode(limits).write(to: fileURL, options: .atomic)
        } catch {
            AppLog.warn(.cache, "saving the Mac's limits failed: \(error.logDescription)")
        }
    }

    typealias Answer = (state: State, limits: SharedLimits?)

    private final class LimitsETagCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (tag: String, limits: SharedLimits)] = [:]

        func entry(for host: String) -> (tag: String, limits: SharedLimits)? {
            lock.lock()
            let hit = entries[host.lowercased()]
            lock.unlock()
            return hit
        }

        func store(host: String, tag: String, limits: SharedLimits) {
            lock.lock()
            entries[host.lowercased()] = (tag, limits)
            lock.unlock()
        }

        func invalidate(host: String) {
            lock.lock()
            entries.removeValue(forKey: host.lowercased())
            lock.unlock()
        }
    }

    private nonisolated static let limitsETagCache = LimitsETagCache()
    private nonisolated static let limitsDecoder = JSONDecoder()

    nonisolated static func invalidateLimitsETag(for host: String) {
        limitsETagCache.invalidate(host: host)
    }

    /// A computer's limits. Told to read its accounts again, it answers at once and reads them after, so this
    /// follows it until they are in.
    nonisolated static func follow(
        _ host: String, refreshing: Bool, body: Data? = nil, pollInterval: Duration = .seconds(1.5), timeout: TimeInterval = 10, fetch: MachineDirectory.Fetch
    ) async -> Answer {
        await followDetailed(host, refreshing: refreshing, body: body, pollInterval: pollInterval, timeout: timeout, fetch: fetch).final
    }

    /// Like `follow`, but also returns the initial response and whether polling ended cleanly with `isRefreshing == false`.
    nonisolated static func followDetailed(
        _ host: String, refreshing: Bool, body: Data? = nil, pollInterval: Duration = .seconds(1.5), timeout: TimeInterval = 10, fetch: MachineDirectory.Fetch
    ) async -> (initial: SharedLimits?, final: Answer, completed: Bool) {
        var answer = await read(host, refreshing: refreshing, body: body, timeout: timeout, fetch: fetch)
        let initial = answer.limits
        let deadline = ContinuousClock.now + .seconds(30)
        // Progressive fast polling: catches quick main-machine refreshes (~150-400ms) right away instead of
        // waiting a full 1.5s per poll, while preserving tight test intervals via `min(step, pollInterval)`.
        let fastSteps: [Duration] = [.milliseconds(100), .milliseconds(150), .milliseconds(250), .milliseconds(400), .milliseconds(600), .seconds(1)]
        var attempt = 0
        var pollFailed = false
        while refreshing, answer.limits?.isRefreshing == true, ContinuousClock.now < deadline {
            let delay = attempt < fastSteps.count ? min(fastSteps[attempt], pollInterval) : pollInterval
            attempt += 1
            guard (try? await Task.sleep(for: delay)) != nil else {
                pollFailed = true
                break
            }
            let next = await read(host, refreshing: false, timeout: timeout, fetch: fetch)
            guard next.limits != nil else {
                pollFailed = true
                break
            }
            answer = next
        }
        let completed = !pollFailed && answer.state == .connected && answer.limits?.isRefreshing == false
        return (initial, answer, completed)
    }

    private nonisolated static func read(_ host: String, refreshing: Bool, body: Data? = nil, timeout: TimeInterval = 10, fetch: MachineDirectory.Fetch) async -> Answer {
        guard var request = MachineDirectory.request(host: host, path: MachineServer.limitsPath, posts: refreshing, body: refreshing ? body : nil, timeout: timeout) else {
            return (.unreachable, nil)
        }
        let cached = refreshing ? nil : limitsETagCache.entry(for: host)
        if let cached {
            request.setValue(cached.tag, forHTTPHeaderField: "If-None-Match")
        }
        guard let answer = await fetch(request) else { return (.unreachable, nil) }
        switch answer.status {
        case 304:
            if let cached { return (.connected, cached.limits) }
            return (.unreachable, nil)
        case 200:
            guard let limits = try? limitsDecoder.decode(SharedLimits.self, from: answer.body),
                  limits.version == SharedLimits.currentVersion else { return (.incompatible, nil) }
            if let tag = answer.tag, !tag.isEmpty {
                limitsETagCache.store(host: host, tag: tag, limits: limits)
            }
            return (.connected, limits)
        case 501:
            limitsETagCache.invalidate(host: host)
            return (.withoutLimits, nil)
        // A version from before iPhones could ask.
        case 400, 404: return (.incompatible, nil)
        case 403: return (.refused, nil)
        default: return (.unreachable, nil)
        }
    }

    /// The user's computers, for `MachineDirectory`: from the linked one, or from any other when it is off.
    static func network(hosts: [String], known: [Machine], fetch: @escaping MachineDirectory.Fetch) async -> Tailscale.Status? {
        guard !hosts.isEmpty else { return nil }
        // All at once: one that is off takes ten seconds to give up on.
        let peers: [Tailscale.Peer]? = await withTaskGroup(of: [Tailscale.Peer]?.self) { group in
            for host in hosts {
                group.addTask {
                    guard let request = MachineDirectory.request(host: host, path: MachineServer.machinesPath), let answer = await fetch(request),
                          answer.status == 200 else { return nil }
                    return try? JSONDecoder().decode([Tailscale.Peer].self, from: answer.body)
                }
            }
            for await case let peers? in group {
                group.cancelAll()
                return peers
            }
            return nil
        }
        if let peers { return status(peers.filter { host(in: $0.host) != nil }) }
        // Nobody can say who is on, so ask each one that was there before.
        return status(known.compactMap { machine in
            machine.host.map { Tailscale.Peer(id: machine.id, name: machine.name, host: $0, os: machine.os, isOnline: true) }
        })
    }

    private static func status(_ peers: [Tailscale.Peer]) -> Tailscale.Status {
        Tailscale.Status(address: "", userID: 0, isTagged: false, peers: peers)
    }
}
