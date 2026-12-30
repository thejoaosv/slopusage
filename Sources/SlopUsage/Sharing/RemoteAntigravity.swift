#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Observation

/// A remote Antigravity account hosted on one or more of the user's machines (main machine and/or fallback
/// machines). Kept on disk so the card and its last saved numbers remain visible when every host is off.
struct RemoteAntigravityRecord: Codable, Equatable, Sendable, Identifiable {
    struct Source: Codable, Equatable, Sendable {
        let host: String
        var machineName: String
        var remoteAccountID: String
        var snapshot: ProviderSnapshot?
        var problem: String?
        var seenAt: Date
    }

    /// Stable card ID across failover: deterministic from `identity` when available.
    let id: String
    let identity: String?
    var label: String
    var sources: [Source]
    var lastSnapshot: ProviderSnapshot?
    var lastProblem: String?

    var machineNames: [String] {
        var seen = Set<String>()
        return sources.compactMap { source in
            seen.insert(source.host).inserted ? source.machineName : nil
        }
    }

    var provider: Provider {
        Provider(
            id: id, kind: .antigravity, accountLabel: label,
            remoteMachineNames: machineNames.isEmpty ? [String(localized: "another machine")] : machineNames
        )
    }

    static func cardID(identity: String?, host: String, remoteID: String) -> String {
        if let identity, !identity.isEmpty {
            return "antigravity@r-\(identity)"
        }
        let scoped = SHA256.hash(data: Data("\(host.lowercased())|\(remoteID)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        return "antigravity@h-\(scoped.prefix(16))"
    }
}

/// Discovers and serves Antigravity readings from the main machine first, falling back to other signed-in
/// machines, and finally to the last saved numbers when none can be reached.
@MainActor
@Observable
final class RemoteAntigravity {
    private(set) var records: [RemoteAntigravityRecord] = []
    @ObservationIgnored var didChange: () -> Void = {}
    /// Called with `(host, remoteAccountID)` pairs that were deleted remotely so linked caches can drop them.
    @ObservationIgnored var onRemoved: ([(host: String, remoteAccountID: String)]) -> Void = { _ in }

    @ObservationIgnored private let signIns: SignInSharing
    @ObservationIgnored private let mainLimits: MainLimits
    @ObservationIgnored private let peerMachines: () -> [(host: String, name: String)]
    @ObservationIgnored private let trustedRemoteHost: () -> (host: String, name: String)?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let fetch: MachineDirectory.Fetch
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private var peerCache: [String: (limits: SharedLimits, at: Date)] = [:]
    @ObservationIgnored private var peerInFlight: [String: (task: Task<PhoneLink.Answer, Never>, isForced: Bool, targetItem: String?)] = [:]
    @ObservationIgnored private var removedAt: [String: Date] = [:]
    @ObservationIgnored private var discoveredAt = Date.distantPast

    init(
        signIns: SignInSharing,
        mainLimits: MainLimits,
        peerMachines: @escaping () -> [(host: String, name: String)],
        trustedRemoteHost: @escaping () -> (host: String, name: String)? = { nil },
        fileURL: URL = StatsStoragePaths.remoteAntigravityURL(),
        fetch: @escaping MachineDirectory.Fetch = MachineDirectory.download,
        now: @escaping () -> Date = Date.init,
        pollInterval: Duration = .seconds(1.5)
    ) {
        self.signIns = signIns
        self.mainLimits = mainLimits
        self.peerMachines = peerMachines
        self.trustedRemoteHost = trustedRemoteHost
        self.fileURL = fileURL
        self.fetch = fetch
        self.now = now
        self.pollInterval = pollInterval
        records = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([RemoteAntigravityRecord].self, from: $0) } ?? []
    }

    /// The machine to use when adding Antigravity remotely: requires sign-in sharing to be active, and picks
    /// only the explicitly chosen main machine or (on iOS) the explicitly linked Mac — never an arbitrary peer.
    var preferredRemoteHost: (host: String, name: String)? {
        guard signIns.isOn else { return nil }
        if let main = signIns.main, main.host != signIns.own {
            return (main.host, main.name)
        }
        if let trusted = trustedRemoteHost(), trusted.host != signIns.own {
            return trusted
        }
        return nil
    }

    func record(id: String) -> RemoteAntigravityRecord? {
        records.first { $0.id == id }
    }

    func record(matchingIdentity identity: String) -> RemoteAntigravityRecord? {
        records.first { $0.identity == identity }
    }

    /// The machine to sign in again on for a remote Antigravity record: main machine if it hosts it, else first source.
    func primarySource(for id: String) -> RemoteAntigravityRecord.Source? {
        guard let record = record(id: id) else { return nil }
        if let mainHost = signIns.main?.host, let match = record.sources.first(where: { $0.host == mainHost }) {
            return match
        }
        return record.sources.first
    }

    /// Runtimes for remote Antigravity accounts not already signed in locally on this device.
    func runtimes(excludingLocal accounts: [Account], reusing existing: [any ProviderRuntime]) -> [RemoteAntigravityRuntime] {
        guard signIns.isOn else { return [] }
        let localIdentities = Set(accounts.compactMap { account -> String? in
            guard account.kind == .antigravity, let profile = account.antigravityProfile else { return nil }
            return SharedAccount.identity(of: .antigravity(profile), kind: .antigravity, organization: nil)
        })
        let known = Dictionary(existing.compactMap { $0 as? RemoteAntigravityRuntime }.map { ($0.record.id, $0) }, uniquingKeysWith: { first, _ in first })
        return records.filter { record in
            guard let identity = record.identity else { return true }
            return !localIdentities.contains(identity)
        }.map { record in
            if let runtime = known[record.id], runtime.owner === self {
                runtime.record = record
                return runtime
            }
            return RemoteAntigravityRuntime(record: record, owner: self)
        }
    }

    /// Ingests Antigravity accounts from any machine's `SharedLimits` response without making extra requests.
    /// `startedAt` is when the fetch began, so in-flight responses started before a deletion never resurrect it.
    func ingest(_ limits: SharedLimits, from host: String, name: String, startedAt: Date? = nil, notify: Bool = true) {
        guard signIns.isOn, host != signIns.own else { return }
        let fetchTime = startedAt ?? now()
        let antigravityAccounts = limits.accounts.elements.filter { shared in
            guard shared.kind == .antigravity else { return false }
            let key = removalKey(host: host, remoteAccountID: shared.id)
            if let deletedAt = removedAt[key], fetchTime <= deletedAt { return false }
            return true
        }
        let before = records
        let seenAt = now()
        var presentIDs = Set<String>()

        for shared in antigravityAccounts {
            let recordID = RemoteAntigravityRecord.cardID(identity: shared.identity, host: host, remoteID: shared.id)
            presentIDs.insert(recordID)
            var snapshot = shared.snapshot
            if var snap = snapshot {
                snap.providerID = recordID
                snap.refreshedAt = min(snap.refreshedAt, seenAt)
                snapshot = snap
            }
            let source = RemoteAntigravityRecord.Source(
                host: host, machineName: name, remoteAccountID: shared.id,
                snapshot: snapshot, problem: shared.problem, seenAt: seenAt
            )
            if let index = records.firstIndex(where: { $0.id == recordID }) {
                if let srcIndex = records[index].sources.firstIndex(where: { $0.host == host }) {
                    records[index].sources[srcIndex] = source
                } else {
                    records[index].sources.append(source)
                }
                if host == signIns.main?.host || records[index].label == ProviderKind.antigravity.displayName {
                    records[index].label = shared.label
                }
                updateBestReading(at: index, preferredHost: signIns.main?.host)
            } else {
                var created = RemoteAntigravityRecord(
                    id: recordID, identity: shared.identity, label: shared.label,
                    sources: [source], lastSnapshot: snapshot, lastProblem: shared.problem
                )
                if let snap = snapshot { created.lastSnapshot = snap }
                records.append(created)
            }
        }

        // Remove this host from any record it no longer reports (e.g. account was removed on that machine).
        for index in records.indices.reversed() {
            guard !presentIDs.contains(records[index].id) else { continue }
            records[index].sources.removeAll { $0.host == host }
            if records[index].sources.isEmpty {
                records.remove(at: index)
            } else {
                updateBestReading(at: index, preferredHost: signIns.main?.host)
            }
        }

        if records != before {
            persist()
            if notify { didChange() }
        }
    }

    /// Removes `host` from all records when it authoritatively answers HTTP 501 (no accounts/limits to share).
    func pruneHost(_ host: String) {
        let before = records
        for index in records.indices.reversed() {
            records[index].sources.removeAll { $0.host == host }
            if records[index].sources.isEmpty {
                records.remove(at: index)
            } else {
                updateBestReading(at: index, preferredHost: signIns.main?.host)
            }
        }
        peerCache[host] = nil
        if records != before {
            persist()
            didChange()
        }
    }

    /// Discovers Antigravity accounts on the main machine and other reachable machines.
    func discover(forced: Bool = false) async {
        guard signIns.isOn else { return }
        if !forced, now().timeIntervalSince(discoveredAt) < 30 { return }
        let startedAt = now()
        discoveredAt = startedAt

        if let main = signIns.main, main.host != signIns.own {
            if let limits = await mainLimits.latestLimits(forced: forced) {
                ingest(limits, from: main.host, name: main.name, startedAt: startedAt)
            }
        }
        let peers = peerMachines().filter { $0.host != signIns.own && $0.host != signIns.main?.host }
        guard !peers.isEmpty else { return }
        let answers = await withTaskGroup(of: (host: String, name: String, answer: PhoneLink.Answer).self) { group in
            for peer in peers {
                group.addTask { [fetch] in
                    let answer = await PhoneLink.follow(peer.host, refreshing: false, timeout: 4, fetch: fetch)
                    return (peer.host, peer.name, answer)
                }
            }
            var found: [(host: String, name: String, answer: PhoneLink.Answer)] = []
            for await item in group { found.append(item) }
            return found
        }
        let at = now()
        for item in answers {
            if item.answer.state == .withoutLimits {
                pruneHost(item.host)
            } else if let limits = item.answer.limits {
                peerCache[item.host] = (limits, at)
                ingest(limits, from: item.host, name: item.name, startedAt: startedAt)
            }
        }
    }

    /// Step 3 fallback for a local Antigravity account when both the main machine and this Mac's local `agy` fail.
    func fallbackReading(for account: Account, forced: Bool) async -> ProviderSnapshot? {
        guard signIns.isOn, account.kind == .antigravity, let profile = account.antigravityProfile,
              let identity = SharedAccount.identity(of: .antigravity(profile), kind: .antigravity, organization: nil)
        else { return nil }
        let candidates = fallbackPeers(forIdentity: identity)
        guard let shared = await bestPeerReading(
            matching: { _, shared in shared.kind == .antigravity && shared.identity == identity },
            hosts: candidates, forced: forced
        ), shared.problem == nil, var snapshot = shared.snapshot else { return nil }
        snapshot.providerID = account.cardID
        snapshot.antigravityProfileID = profile.id
        snapshot.refreshedAt = min(snapshot.refreshedAt, now())
        return snapshot
    }

    /// Refreshes a remote Antigravity record in the exact fallback order:
    /// 1. Main machine -> 3. Another signed-in machine -> 4. Last saved numbers.
    func refresh(recordID: String, forced: Bool) async -> Result<ProviderSnapshot, RefreshFailure> {
        guard let record = record(id: recordID) else {
            return .failure(RefreshFailure("This Antigravity account is no longer available.", kind: .refused))
        }
        func matches(_ shared: SharedAccount, on host: String) -> Bool {
            guard shared.kind == .antigravity else { return false }
            if let identity = record.identity {
                return shared.identity == identity
            }
            // No-email record: only match a no-email account on the exact same host and remote account ID.
            guard shared.identity == nil else { return false }
            return record.sources.contains { $0.host == host && $0.remoteAccountID == shared.id }
        }

        // 1. Main machine first. If main reports a problem, keep it only as a fallback in case no healthy peer answers.
        var degradedMain: SharedAccount?
        if let main = signIns.main, main.host != signIns.own {
            let startedAt = now()
            if let limits = await mainLimits.latestLimits(forced: forced) {
                ingest(limits, from: main.host, name: main.name, startedAt: startedAt)
                if let shared = limits.accounts.elements.first(where: { matches($0, on: main.host) }),
                   var snapshot = shared.snapshot, now().timeIntervalSince(snapshot.refreshedAt) < MainLimits.freshFor {
                    if shared.problem == nil {
                        snapshot.providerID = recordID
                        snapshot.refreshedAt = min(snapshot.refreshedAt, now())
                        return .success(snapshot)
                    }
                    degradedMain = shared
                }
            }
        }

        // 3. Another signed-in machine.
        let peers = fallbackPeers(forRecord: record)
        if let shared = await bestPeerReading(matching: { matches($1, on: $0) }, hosts: peers, forced: forced),
           var snapshot = shared.snapshot {
            if shared.problem == nil || degradedMain == nil {
                snapshot.providerID = recordID
                snapshot.refreshedAt = min(snapshot.refreshedAt, now())
                snapshot.notice = shared.problem ?? snapshot.notice
                rememberShown(snapshot, problem: shared.problem, for: recordID)
                return .success(snapshot)
            }
        }

        if let degradedMain, var snapshot = degradedMain.snapshot {
            snapshot.providerID = recordID
            snapshot.refreshedAt = min(snapshot.refreshedAt, now())
            snapshot.notice = degradedMain.problem ?? snapshot.notice
            rememberShown(snapshot, problem: degradedMain.problem, for: recordID)
            return .success(snapshot)
        }

        // 4. Last saved numbers (or the host's last reported problem).
        let current = self.record(id: recordID) ?? record
        if var snapshot = current.lastSnapshot {
            snapshot.providerID = recordID
            snapshot.notice = current.lastProblem ?? snapshot.notice
            return .success(snapshot)
        }
        if let problem = current.lastProblem {
            return .failure(RefreshFailure(message: problem, kind: .refused, logMessage: "the signed-in machine reports a problem"))
        }
        return .failure(RefreshFailure("No machine signed in to this Antigravity account is reachable.", kind: .unreachable))
    }

    /// Removes a remote Antigravity account from every machine that hosts it. Returns the names of any machines
    /// that could not be reached or refused deletion (keeping those sources until removal succeeds).
    @discardableResult
    func remove(recordID: String) async -> [String] {
        guard let index = records.firstIndex(where: { $0.id == recordID }) else { return [] }
        let sources = records[index].sources
        var failed: [RemoteAntigravityRecord.Source] = []
        var succeeded: [(host: String, remoteAccountID: String)] = []
        for source in sources {
            let removed = await RemoteAntigravityLogin.remove(accountID: source.remoteAccountID, on: source.host, fetch: fetch)
            if removed {
                let at = now()
                removedAt[removalKey(host: source.host, remoteAccountID: source.remoteAccountID)] = at
                peerCache[source.host] = nil
                mainLimits.invalidateCache(for: source.host)
                succeeded.append((source.host, source.remoteAccountID))
            } else {
                failed.append(source)
            }
        }
        if !succeeded.isEmpty { onRemoved(succeeded) }
        if let currentIndex = records.firstIndex(where: { $0.id == recordID }) {
            if failed.isEmpty {
                records.remove(at: currentIndex)
            } else {
                records[currentIndex].sources = failed
                updateBestReading(at: currentIndex, preferredHost: signIns.main?.host)
            }
            persist()
            didChange()
        }
        return failed.map(\.machineName)
    }

    /// Removes an Antigravity sign-in from a single remote host source while leaving other hosts intact.
    @discardableResult
    func removeSource(host: String, remoteAccountID: String, recordID: String) async -> Bool {
        let removed = await RemoteAntigravityLogin.remove(accountID: remoteAccountID, on: host, fetch: fetch)
        guard removed else { return false }
        let at = now()
        removedAt[removalKey(host: host, remoteAccountID: remoteAccountID)] = at
        peerCache[host] = nil
        mainLimits.invalidateCache(for: host)
        onRemoved([(host, remoteAccountID)])
        if let index = records.firstIndex(where: { $0.id == recordID }) {
            records[index].sources.removeAll { $0.host == host && $0.remoteAccountID == remoteAccountID }
            if records[index].sources.isEmpty {
                records.remove(at: index)
            } else {
                updateBestReading(at: index, preferredHost: signIns.main?.host)
            }
            persist()
            didChange()
        }
        return true
    }

    private func removalKey(host: String, remoteAccountID: String) -> String {
        "\(host.lowercased())|\(remoteAccountID)"
    }

    /// Clears cached remote accounts when sharing is turned off.
    func clear() {
        guard !records.isEmpty else { return }
        records = []
        peerCache = [:]
        persist()
        didChange()
    }

    private struct PeerTarget {
        let host: String
        let name: String
        /// Known remote card ID on this peer, so forced refresh targets only that account instead of refreshing all.
        let remoteAccountID: String?
    }

    private func fallbackPeers(forRecord record: RemoteAntigravityRecord) -> [PeerTarget] {
        let excluded = Set([signIns.own, signIns.main?.host].compactMap { $0 })
        var ordered: [PeerTarget] = []
        var seen = excluded
        for source in record.sources where seen.insert(source.host).inserted {
            ordered.append(PeerTarget(host: source.host, name: source.machineName, remoteAccountID: source.remoteAccountID))
        }
        if record.identity != nil {
            for peer in peerMachines() where seen.insert(peer.host).inserted {
                ordered.append(PeerTarget(host: peer.host, name: peer.name, remoteAccountID: nil))
            }
        }
        return ordered
    }

    private func fallbackPeers(forIdentity identity: String) -> [PeerTarget] {
        let excluded = Set([signIns.own, signIns.main?.host].compactMap { $0 })
        var ordered: [PeerTarget] = []
        var seen = excluded
        if let record = records.first(where: { $0.identity == identity }) {
            for source in record.sources where seen.insert(source.host).inserted {
                ordered.append(PeerTarget(host: source.host, name: source.machineName, remoteAccountID: source.remoteAccountID))
            }
        }
        for peer in peerMachines() where seen.insert(peer.host).inserted {
            ordered.append(PeerTarget(host: peer.host, name: peer.name, remoteAccountID: nil))
        }
        return ordered
    }

    private func bestPeerReading(
        matching: (String, SharedAccount) -> Bool,
        hosts: [PeerTarget],
        forced: Bool
    ) async -> SharedAccount? {
        var bestHealthy: SharedAccount?
        var bestDegraded: SharedAccount?
        for peer in hosts {
            // Only send a targeted local-only POST refresh when we know this peer hosts the account; never amplify full refreshes.
            let shouldRefresh = forced && peer.remoteAccountID != nil
            let startedAt = now()
            let answer = await fetchPeer(peer, forced: shouldRefresh)
            if answer.state == .withoutLimits {
                pruneHost(peer.host)
                continue
            }
            if let limits = answer.limits { ingest(limits, from: peer.host, name: peer.name, startedAt: startedAt) }
            guard let shared = answer.limits?.accounts.elements.first(where: { matching(peer.host, $0) }),
                  let snapshot = shared.snapshot,
                  now().timeIntervalSince(snapshot.refreshedAt) < MainLimits.freshFor else { continue }
            if shared.problem == nil {
                if let current = bestHealthy?.snapshot, current.refreshedAt >= snapshot.refreshedAt { continue }
                bestHealthy = shared
            } else {
                if let current = bestDegraded?.snapshot, current.refreshedAt >= snapshot.refreshedAt { continue }
                bestDegraded = shared
            }
        }
        return bestHealthy ?? bestDegraded
    }

    private func fetchPeer(_ peer: PeerTarget, forced: Bool) async -> PhoneLink.Answer {
        if let running = peerInFlight[peer.host] {
            let answer = await running.task.value
            if !forced || (running.isForced && running.targetItem == peer.remoteAccountID) { return answer }
        }
        if !forced, let cached = peerCache[peer.host], now().timeIntervalSince(cached.at) < 10 {
            return (.connected, cached.limits)
        }
        let body: Data? = forced ? peer.remoteAccountID.flatMap {
            try? JSONEncoder().encode(LimitsRefreshRequest(item: $0, afterReset: false, localOnly: true))
        } : nil
        let task = Task<PhoneLink.Answer, Never> { [fetch, pollInterval] in
            await PhoneLink.follow(peer.host, refreshing: forced, body: body, pollInterval: pollInterval, timeout: 4, fetch: fetch)
        }
        peerInFlight[peer.host] = (task, forced, peer.remoteAccountID)
        let answer = await task.value
        if peerInFlight[peer.host]?.task == task { peerInFlight[peer.host] = nil }
        if let limits = answer.limits {
            peerCache[peer.host] = (limits, now())
        }
        return answer
    }

    private func rememberShown(_ snapshot: ProviderSnapshot, problem: String?, for recordID: String) {
        guard let index = records.firstIndex(where: { $0.id == recordID }),
              records[index].lastSnapshot != snapshot || records[index].lastProblem != problem else { return }
        records[index].lastSnapshot = snapshot
        records[index].lastProblem = problem
        persist()
    }

    private func updateBestReading(at index: Int, preferredHost: String?) {
        let sources = records[index].sources
        let snapshots = sources.compactMap { source -> (host: String, snapshot: ProviderSnapshot, problem: String?)? in
            source.snapshot.map { (source.host, $0, source.problem) }
        }
        let healthy = snapshots.filter { $0.problem == nil }
        let pool = healthy.isEmpty ? snapshots : healthy
        if let freshest = pool.max(by: { lhs, rhs in
            if lhs.snapshot.refreshedAt != rhs.snapshot.refreshedAt {
                return lhs.snapshot.refreshedAt < rhs.snapshot.refreshedAt
            }
            return rhs.host == preferredHost && lhs.host != preferredHost
        }) {
            records[index].lastSnapshot = freshest.snapshot
            records[index].lastProblem = freshest.problem
        } else {
            records[index].lastProblem = sources.compactMap(\.problem).first
        }
    }

    private func persist() {
        do {
            if records.isEmpty {
                if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
                return
            }
            try StatsStoragePaths.ensureParentDirectory(for: fileURL)
            try JSONEncoder().encode(records).write(to: fileURL, options: .atomic)
        } catch {
            AppLog.warn(.cache, "saving remote Antigravity accounts failed: \(error.logDescription)")
        }
    }
}

/// Runtime for a remote Antigravity account hosted on the main machine and/or another signed-in machine.
@MainActor
final class RemoteAntigravityRuntime: ProviderRuntime {
    var record: RemoteAntigravityRecord
    unowned let owner: RemoteAntigravity
    private var isForced = false

    init(record: RemoteAntigravityRecord, owner: RemoteAntigravity) {
        self.record = record
        self.owner = owner
    }

    var provider: Provider { record.provider }

    func forgetHourlyReads() { isForced = true }

    func refresh() async -> Result<ProviderSnapshot, RefreshFailure> {
        let forced = isForced
        isForced = false
        return await owner.refresh(recordID: record.id, forced: forced)
    }
}
