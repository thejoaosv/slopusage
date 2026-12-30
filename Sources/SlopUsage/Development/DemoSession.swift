#if SLOPUSAGE_DEVELOPMENT
import Foundation
import Observation

/// One run of the isolated demo app: its seed and the sample readings its accounts show.
@MainActor
@Observable
final class DemoSession {
    /// Pins the seed from the launch arguments, as in `-DemoSeed 4242`.
    static let seedKey = "DemoSeed"
    static let seeds = 1...999_999

    private(set) var seed = 0
    @ObservationIgnored private let accounts: AccountStore
    @ObservationIgnored private var snapshots: [UUID: ProviderSnapshot] = [:]
    @ObservationIgnored private var random = DemoRandom(seed: 0)

    private init(accounts: AccountStore) {
        self.accounts = accounts
    }

    /// Clears only the demo app's own defaults domain, so it can never reset a normal app's accounts or settings.
    static func makeContainer(defaults: UserDefaults, seed: Int? = nil, now: Date = Date()) -> AppContainer {
        defaults.removePersistentDomain(forName: DevelopmentDataMode.demoBundleID)
        let pinned = defaults.object(forKey: seedKey) == nil ? nil : defaults.integer(forKey: seedKey)
        let store = AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault())
        let session = DemoSession(accounts: store)
        let container = AppContainer(
            accounts: store, defaults: defaults, http: DemoHTTPClient(),
            signIns: SignInSharing(
                accounts: store, shelf: SignInShelf(fileURL: .temporaryDirectory.appending(path: "demo-shelf.json")), defaults: defaults,
                keys: .memory(), network: { SignInSharing.Network(own: "macbook-pro.demo.ts.net") }, fetch: { _ in nil }
            ),
            runtimeFactory: { DemoProviderRuntime.make(accounts: $0, existing: $1, read: session.snapshot(for:)) }
        )
        container.demo = session
        session.shuffle(seed: seed ?? pinned ?? .random(in: seeds), now: now)
        session.populateStats(into: container.stats, now: now)
        AppLog.info(.lifecycle, "demo seed \(session.seed)")
        return container
    }

    func populateStats(into stats: StatsStore, now: Date) {
        let records = usage(now: now)
        let sources = [StatsProvider.claude, .codex, .opencode, .antigravity, .copilot].map { provider in
            StatsSourceReport(provider: provider, origin: .localLogs, scannedFiles: 12, records: records.count { $0.provider == provider })
        }
        stats.loadSynthetic(records: records, sources: sources)
    }

    func usage(now: Date) -> [StatsRecord] {
        var r = DemoRandom(seed: seed ^ 0x51A75)
        let calendar = Calendar.current
        var records: [StatsRecord] = []
        let models: [(StatsProvider, String)] = [
            (.claude, "claude-opus-4-6"),
            (.claude, "claude-sonnet-4-6"),
            (.codex, "gpt-5.3-codex"),
            (.opencode, "kimi-k2.5"),
            (.antigravity, "gemini-3.1-pro"),
            (.copilot, "claude-sonnet-4.5")
        ]
        for offset in 0..<112 {
            // Keep an active 12-day current streak and a longer historical streak.
            if offset >= 12, offset < 16 { continue }
            if offset > 45, Int.random(in: 0..<5, using: &r) == 0 { continue }
            guard let date = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            let ts = Int64((date.timeIntervalSince1970 * 1000.0).rounded())
            let turns = Int.random(in: 2...6, using: &r)
            for turn in 0..<turns {
                let pick = models[Int.random(in: 0..<models.count, using: &r)]
                let boost = offset == 5 ? 4 : 1
                let uncached = Int.random(in: 20_000...140_000, using: &r) * boost
                let cached = Int.random(in: 200_000...1_200_000, using: &r) * boost
                let write = Int.random(in: 15_000...90_000, using: &r) * boost
                let output = Int.random(in: 4_000...32_000, using: &r) * boost
                records.append(StatsRecord(
                    provider: pick.0,
                    timestampMs: ts,
                    model: pick.1,
                    sessionId: "demo-\(offset)-\(turn / 2)",
                    tokens: TokenCounts(
                        uncachedInput: uncached,
                        cachedInput: cached,
                        cacheCreation: write,
                        output: output,
                        reasoning: output / 3
                    )
                ))
            }
        }
        return records
    }

    func reshuffle() {
        shuffle(seed: .random(in: Self.seeds), now: Date())
        AppLog.info(.lifecycle, "demo seed \(seed)")
    }

    func snapshot(for account: Account) -> ProviderSnapshot {
        if let snapshot = snapshots[account.id] { return snapshot }
        let added = DemoFactory.snapshots(for: [account], now: Date(), using: &random)[account.id]!
        snapshots[account.id] = added
        return added
    }

    /// Replaces every account in place, so the dashboard swaps runtimes as it does for any account change.
    private func shuffle(seed: Int, now: Date) {
        self.seed = seed
        random = DemoRandom(seed: seed)
        for account in accounts.accounts { try? accounts.remove(account.id) }
        for entry in DemoFactory.accounts(using: &random) {
            _ = try? accounts.add(kind: entry.kind, label: entry.label, organization: entry.organization, credential: .apiKey("sample"))
        }
        snapshots = DemoFactory.snapshots(for: accounts.accounts, now: now, using: &random)
    }
}
#endif
