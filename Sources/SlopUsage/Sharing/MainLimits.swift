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
    /// Called with every new answer.
    @ObservationIgnored var didRead: (SharedLimits) -> Void = { _ in }

    @ObservationIgnored private let signIns: SignInSharing
    @ObservationIgnored private let fetch: MachineDirectory.Fetch
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var running: (task: Task<SharedLimits?, Never>, isForced: Bool)?
    @ObservationIgnored private var last: (host: String, limits: SharedLimits?, at: Date, isForced: Bool)?
    @ObservationIgnored private var handedOverAt = Date.distantPast

    init(signIns: SignInSharing, fetch: @escaping MachineDirectory.Fetch = MachineDirectory.download, now: @escaping () -> Date = Date.init) {
        self.signIns = signIns
        self.fetch = fetch
        self.now = now
    }

    /// The main machine's reading of the account. Nil when this device has to read it itself.
    func reading(of account: Account, forced: Bool) async -> ProviderSnapshot? {
        // Z.ai's resets can only be used with what this device read of them.
        guard signIns.isOn, signIns.main != nil, account.canShareSignIn, account.kind != .zai else { return nil }
        if !signIns.hasLooked { await signIns.sync() }
        guard let main = signIns.main, main.host != signIns.own, let item = signIns.item(of: account.id),
              let shared = await latest(from: main, forced: forced)?.accounts.elements.first(where: { $0.item == item }),
              var snapshot = shared.snapshot, now().timeIntervalSince(snapshot.refreshedAt) < Self.freshFor else { return nil }
        snapshot.providerID = account.cardID
        // Its clock can be ahead.
        snapshot.refreshedAt = min(snapshot.refreshedAt, now())
        return snapshot
    }

    /// Every account asks at once, so they share one answer.
    private func latest(from main: MainMachine, forced: Bool) async -> SharedLimits? {
        if let running {
            let limits = await running.task.value
            if !forced || running.isForced { return limits }
        }
        if let last, last.host == main.host, now().timeIntervalSince(last.at) < 10, !forced || last.isForced { return last.limits }
        let task = Task { await ask(main, forced: forced) }
        running = (task, forced)
        let limits = await task.value
        if running?.task == task { running = nil }
        return limits
    }

    private func ask(_ main: MainMachine, forced: Bool) async -> SharedLimits? {
        let answer = await PhoneLink.follow(main.host, refreshing: forced, timeout: 4, fetch: fetch)
        last = (main.host, answer.limits, now(), forced)
        if isAnswering != (answer.limits != nil) { isAnswering = answer.limits != nil }
        if let limits = answer.limits { didRead(limits) }
        // It lost the key, as when SlopUsage was installed there again. It is still the user's choice.
        if answer.state == .withoutLimits, main.needsKey, now().timeIntervalSince(handedOverAt) > 10 * 60 {
            handedOverAt = now()
            Task { _ = await signIns.handOver(to: main) }
        }
        return answer.limits
    }
}
