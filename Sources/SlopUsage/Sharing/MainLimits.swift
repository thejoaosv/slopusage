import Foundation
import Observation

/// What the main machine last read of the accounts this device has too. Its answer stands in for a read of
/// this device's own; without a fresh one the device reads the account itself.
@MainActor
@Observable
final class MainLimits {
    /// The main machine reads every four or five minutes. An older reading means it couldn't, or that it slept.
    static let freshFor: TimeInterval = 7 * 60

    /// Whether the main machine answered the last time. Nil before the first time.
    private(set) var isAnswering: Bool?
    /// Called with every new answer (and when that fetch started, so callers can reject stale pre-removal answers).
    @ObservationIgnored var didRead: (SharedLimits, Date) -> Void = { _, _ in }
    /// Called when a host authoritatively reports HTTP 501 (no limits/accounts to share).
    @ObservationIgnored var didReportWithoutLimits: (String) -> Void = { _ in }

    @ObservationIgnored private let signIns: SignInSharing
    @ObservationIgnored private let fetch: MachineDirectory.Fetch
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private var running: (task: Task<SharedLimits?, Never>, isForced: Bool)?
    @ObservationIgnored private var last: (host: String, limits: SharedLimits?, at: Date, isForced: Bool)?
    @ObservationIgnored private var handedOverAt = Date.distantPast
    /// For older 0.15.0 servers without `supportsResetSync`, keeps a claimed account checking locally for an hour.
    @ObservationIgnored private var legacyResetHoldUntil: [String: Date] = [:]
    /// Per-host invalidation timestamp so cached or in-flight responses started before a deletion aren't reused.
    @ObservationIgnored private var invalidatedAt: [String: Date] = [:]

    init(
        signIns: SignInSharing,
        fetch: @escaping MachineDirectory.Fetch = MachineDirectory.download,
        now: @escaping () -> Date = Date.init,
        pollInterval: Duration = .seconds(1.5)
    ) {
        self.signIns = signIns
        self.fetch = fetch
        self.now = now
        self.pollInterval = pollInterval
    }

    /// Drops any cached answer for `host` and prevents earlier in-flight fetches from repopulating it.
    func invalidateCache(for host: String) {
        let key = host.lowercased()
        invalidatedAt[key] = now()
        if last?.host.lowercased() == key { last = nil }
        PhoneLink.invalidateLimitsETag(for: host)
    }

    /// Cancels any active main-machine fetch cleanly (e.g. when iOS moves to the background) without
    /// marking the main machine as unreachable.
    func cancelInFlight() {
        running?.task.cancel()
        running = nil
    }

    /// Clears a cached failed (`nil`) response so foreground resume or Machines immediately rechecks.
    func clearUnreachableCache() {
        if last?.limits == nil { last = nil }
    }

    /// Ensures we know whether this device is the main machine without blocking known non-main devices
    /// behind a full multi-peer `signIns.sync()` on launch.
    private func ensureKnownRole(for main: MainMachine) async {
        guard !signIns.hasLooked else { return }
        #if os(iOS)
        // An iPhone is never the main machine: kick off shelf sync in the background and read limits immediately.
        Task { await signIns.sync() }
        #else
        if let knownOwn = signIns.knownOwnHost, knownOwn != main.host {
            Task { await signIns.sync() }
        } else {
            await signIns.sync()
        }
        #endif
    }

    /// The main machine's reading of the account. Nil when this device has to read it itself.
    /// When `afterReset` is true, asks the main machine to recheck this account right away (including its resets).
    func reading(of account: Account, forced: Bool, afterReset: Bool = false) async -> ProviderSnapshot? {
        guard signIns.isOn, let initialMain = signIns.main, account.canShareSignIn || account.kind == .antigravity else { return nil }
        await ensureKnownRole(for: initialMain)
        guard let main = signIns.main, main.host != signIns.own else { return nil }

        let limits: SharedLimits?
        let shared: SharedAccount?
        if account.kind == .antigravity {
            guard let profile = account.antigravityProfile,
                  let identity = SharedAccount.identity(of: .antigravity(profile), kind: .antigravity, organization: nil)
            else { return nil }
            limits = await latest(from: main, forced: forced)
            let candidate = limits?.accounts.elements.first { $0.kind == .antigravity && $0.identity == identity }
            // Antigravity sign-ins are independent per machine: if main reports a problem, fall back to local/peers.
            shared = candidate?.problem == nil ? candidate : nil
        } else {
            guard let item = signIns.item(of: account.id) else { return nil }
            if afterReset {
                guard let confirmed = await refreshAfterReset(item: item, kind: account.kind, on: main) else { return nil }
                limits = confirmed.limits
                shared = confirmed.account
            } else {
                limits = await latest(from: main, forced: forced)
                if limits?.supportsResetSync == true {
                    legacyResetHoldUntil[item] = nil
                } else if let until = legacyResetHoldUntil[item], now() < until {
                    return nil
                }
                // 0.15.0 servers don't carry claimable Z.ai reset records; keep checking Z.ai locally until upgraded.
                if account.kind == .zai, limits?.supportsResetSync != true { return nil }
                shared = limits?.accounts.elements.first { $0.item == item }
            }
        }

        guard let shared, var snapshot = shared.snapshot,
              now().timeIntervalSince(snapshot.refreshedAt) < Self.freshFor else { return nil }
        snapshot.providerID = account.cardID
        if account.kind == .antigravity { snapshot.antigravityProfileID = account.antigravityProfile?.id }
        // Its clock can be ahead.
        snapshot.refreshedAt = min(snapshot.refreshedAt, now())
        return snapshot
    }

    /// Reuses the shared limits answer from the main machine without sending an extra request.
    func latestLimits(forced: Bool) async -> SharedLimits? {
        guard signIns.isOn, let initialMain = signIns.main else { return nil }
        await ensureKnownRole(for: initialMain)
        guard let main = signIns.main, main.host != signIns.own else { return nil }
        return await latest(from: main, forced: forced)
    }

    /// Every account asks at once, so they share one answer.
    private func latest(from main: MainMachine, forced: Bool) async -> SharedLimits? {
        if let running {
            let limits = await running.task.value
            if !forced || running.isForced { return limits }
        }
        if let last, last.host == main.host, now().timeIntervalSince(last.at) < 10, !forced || last.isForced { return last.limits }
        let task = Task { await ask(main, forced: forced, body: nil) }
        running = (task, forced)
        let limits = await task.value
        if running?.task == task { running = nil }
        return limits
    }

    /// Serializes with any active fetch and asks the main machine to recheck `item` immediately after a reset claim.
    /// Returns nil unless the server explicitly supports reset sync, completed the targeted refresh, and returned
    /// a demonstrably newer, healthy snapshot (including a successful reset-list refresh).
    private func refreshAfterReset(
        item: String, kind: ProviderKind, on main: MainMachine
    ) async -> (limits: SharedLimits, account: SharedAccount)? {
        while let active = running {
            _ = await active.task.value
        }
        let previous = last?.host == main.host ? last?.limits?.accounts.elements.first(where: { $0.item == item }) : nil
        var confirmed: (limits: SharedLimits, account: SharedAccount)?
        let task = Task<SharedLimits?, Never> {
            let startedAt = now()
            let body = try? JSONEncoder().encode(LimitsRefreshRequest(item: item, afterReset: true))
            let result = await PhoneLink.followDetailed(
                main.host, refreshing: true, body: body, pollInterval: pollInterval, timeout: 4, fetch: fetch
            )
            guard !Task.isCancelled else { return nil }
            recordStatus(result.final, for: main, forced: true, startedAt: startedAt, cacheCompleted: result.completed)
            guard let limits = result.final.limits, limits.supportsResetSync == true else {
                // Establish the 1-hour hold whenever reset sync isn't positively confirmed (both 0.15.0 and offline);
                // a returning 0.16.0 server clears it immediately upon advertising `supportsResetSync == true`.
                legacyResetHoldUntil[item] = now().addingTimeInterval(RefreshSetting.secondaryReadInterval)
                return nil
            }
            guard result.completed,
                  let shared = limits.accounts.elements.first(where: { $0.item == item }),
                  shared.problem == nil,
                  shared.snapshot != nil else { return nil }
            let baseline = result.initial?.isRefreshing == true
                ? result.initial?.accounts.elements.first(where: { $0.item == item })
                : previous
            guard Self.isNewer(shared, than: baseline, kind: kind) else { return nil }
            legacyResetHoldUntil[item] = nil
            confirmed = (limits, shared)
            return limits
        }
        running = (task, true)
        _ = await task.value
        if running?.task == task { running = nil }
        return confirmed
    }

    private static func isNewer(_ current: SharedAccount, than baseline: SharedAccount?, kind: ProviderKind) -> Bool {
        let resetsRequired = [.claude, .codex, .zai].contains(kind)
        if resetsRequired, let currentResets = current.resetsGeneration {
            let baselineResets = baseline?.resetsGeneration ?? 0
            guard currentResets > baselineResets else { return false }
        }
        guard let baseline else { return true }
        if let currentGen = current.refreshGeneration {
            return currentGen > (baseline.refreshGeneration ?? 0)
        }
        guard let currentAt = current.snapshot?.refreshedAt else { return false }
        guard let baselineAt = baseline.snapshot?.refreshedAt else { return true }
        return currentAt > baselineAt
    }

    private func ask(_ main: MainMachine, forced: Bool, body: Data?) async -> SharedLimits? {
        let startedAt = now()
        var answer = await PhoneLink.follow(main.host, refreshing: forced, body: body, pollInterval: pollInterval, timeout: 4, fetch: fetch)
        #if os(iOS)
        // On iOS, Tailscale's tunnel can take a moment to reconnect right after foregrounding; retry once
        // before marking the main machine as unreachable.
        if answer.state == .unreachable, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled else { return nil }
            answer = await PhoneLink.follow(main.host, refreshing: forced, body: body, pollInterval: pollInterval, timeout: 4, fetch: fetch)
        }
        #endif
        guard !Task.isCancelled else { return nil }
        recordStatus(answer, for: main, forced: forced, startedAt: startedAt, cacheCompleted: true)
        return answer.limits
    }

    private func recordStatus(
        _ answer: PhoneLink.Answer, for main: MainMachine, forced: Bool, startedAt: Date, cacheCompleted: Bool
    ) {
        let isStale = invalidatedAt[main.host.lowercased()].map { startedAt <= $0 } ?? false
        if cacheCompleted, !isStale {
            last = (main.host, answer.limits, now(), forced)
        }
        let answering = answer.limits != nil && answer.limits?.hasMainKey != false
        if isAnswering != answering { isAnswering = answering }
        if answer.state == .withoutLimits {
            didReportWithoutLimits(main.host)
        } else if let limits = answer.limits, cacheCompleted, !isStale {
            didRead(limits, startedAt)
        }
        // It lost the key, as when SlopUsage was installed there again or idle-expired while hosting Antigravity.
        let missingKey = answer.state == .withoutLimits || answer.limits?.hasMainKey == false
        if missingKey, main.needsKey, now().timeIntervalSince(handedOverAt) > 10 * 60 {
            handedOverAt = now()
            Task { _ = await signIns.handOver(to: main) }
        }
    }
}
