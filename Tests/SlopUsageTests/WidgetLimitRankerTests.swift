import XCTest
@testable import SlopUsage

@MainActor
final class WidgetLimitRankerTests: XCTestCase {
    private func makeStore(providers: [Provider], snapshots: [String: ProviderSnapshot]) -> (LayoutStore, WidgetDataStore) {
        let suite = "WidgetLimitRankerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }

        let runtimes: [any ProviderRuntime] = providers.map { provider in
            StubProviderRuntime(provider: provider, snapshot: snapshots[provider.id])
        }
        let registry = WidgetRegistry.from(runtimes)
        let layout = LayoutStore(registry: registry, defaults: defaults)
        let store = WidgetDataStore(registry: registry, providers: runtimes, defaults: defaults)
        for (id, snapshot) in snapshots {
            store.snapshots[id] = snapshot
        }
        return (layout, store)
    }

    func testSpentWeeklySurfacesFirstAndSuppressesBlockedSession() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let claude = Provider(id: "claude@1", kind: .claude, accountLabel: "user@example.com")
        let codex = Provider(id: "codex@1", kind: .codex, accountLabel: "user@example.com")
        let agy = Provider(id: "antigravity@r-1", kind: .antigravity, accountLabel: "user@example.com", remoteMachineNames: ["joao-server"])

        let snapshots: [String: ProviderSnapshot] = [
            claude.id: ProviderSnapshot(
                providerID: claude.id,
                displayName: "Claude",
                lines: [
                    .percent("Session", 0, periodMs: MetricPeriod.sessionMs),
                    .percent("Weekly", 100, resetsAt: now.addingTimeInterval(2 * 86_400), periodMs: MetricPeriod.weekMs),
                    .percent("Sonnet", 0, resetsAt: now.addingTimeInterval(2 * 86_400), periodMs: MetricPeriod.weekMs),
                ],
                refreshedAt: now
            ),
            codex.id: ProviderSnapshot(
                providerID: codex.id,
                displayName: "ChatGPT",
                lines: [
                    .percent("Session", 0, resetsAt: now.addingTimeInterval(5 * 3_600), periodMs: MetricPeriod.sessionMs),
                    .percent("Weekly", 13, resetsAt: now.addingTimeInterval(6 * 86_400), periodMs: MetricPeriod.weekMs),
                ],
                refreshedAt: now
            ),
            agy.id: ProviderSnapshot(
                providerID: agy.id,
                displayName: "Antigravity",
                lines: [
                    .percent("Session", 0, resetsAt: now.addingTimeInterval(4 * 3_600), periodMs: MetricPeriod.sessionMs),
                    .percent("Claude", 55, resetsAt: now.addingTimeInterval(3 * 3_600), periodMs: MetricPeriod.sessionMs),
                ],
                refreshedAt: now
            ),
        ]

        let (layout, store) = makeStore(providers: [codex, claude, agy], snapshots: snapshots)

        // All-accounts widget: Claude Weekly 0% leads, then Antigravity Claude 45% left, then ChatGPT Weekly 87% left.
        // Blocked Claude Session & Sonnet (100% left while Weekly is 0% left) must NOT appear at all.
        let allRows = WidgetLimitRanker.rows(in: layout.displayGroups, dataStore: store, accountID: nil, at: now)
        XCTAssertEqual(allRows.prefix(3).map(\.id), [
            "claude@1.weekly",
            "antigravity@r-1.claude",
            "codex@1.weekly",
        ])
        XCTAssertEqual(allRows.first?.severity, .critical)
        XCTAssertFalse(allRows.contains { $0.id == "claude@1.session" })
        XCTAssertFalse(allRows.contains { $0.id == "claude@1.sonnet" })

        // Single-account Claude widget only shows the blocking Weekly 0% limit.
        let claudeRows = WidgetLimitRanker.rows(in: layout.displayGroups, dataStore: store, accountID: claude.id, at: now)
        XCTAssertEqual(claudeRows.map(\.id), ["claude@1.weekly"])

        // Single-account Antigravity widget works and puts tightest limit first.
        let agyRows = WidgetLimitRanker.rows(in: layout.displayGroups, dataStore: store, accountID: agy.id, at: now)
        XCTAssertEqual(agyRows.map(\.id), ["antigravity@r-1.claude", "antigravity@r-1.geminiPro"])
    }

    func testAntigravityBlockingIsScopedPerModelFamily() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let agy = Provider(id: "antigravity@r-2", kind: .antigravity, accountLabel: "user@example.com", remoteMachineNames: ["joao-server"])
        let snapshot = ProviderSnapshot(
            providerID: agy.id,
            displayName: "Antigravity",
            lines: [
                .percent("Session", 20, resetsAt: now.addingTimeInterval(2 * 3_600), periodMs: MetricPeriod.sessionMs),
                .percent("Weekly", 30, resetsAt: now.addingTimeInterval(3 * 86_400), periodMs: MetricPeriod.weekMs),
                .percent("Claude", 0, resetsAt: now.addingTimeInterval(4 * 3_600), periodMs: MetricPeriod.sessionMs),
                .percent("Claude Weekly", 100, resetsAt: now.addingTimeInterval(3 * 86_400), periodMs: MetricPeriod.weekMs),
            ],
            refreshedAt: now
        )

        let (layout, store) = makeStore(providers: [agy], snapshots: [agy.id: snapshot])
        let rows = WidgetLimitRanker.rows(in: layout.displayGroups, dataStore: store, accountID: agy.id, at: now)

        // Claude Weekly (0% left) leads and blocks Claude Session (100% left),
        // while Gemini Weekly (70% left) and Gemini Session (80% left) remain visible.
        XCTAssertEqual(rows.map(\.id), [
            "antigravity@r-2.claudeWeekly",
            "antigravity@r-2.geminiWeekly",
            "antigravity@r-2.geminiPro",
        ])
    }
}

@MainActor
private final class StubProviderRuntime: ProviderRuntime {
    let provider: Provider
    let snapshot: ProviderSnapshot?

    init(provider: Provider, snapshot: ProviderSnapshot?) {
        self.provider = provider
        self.snapshot = snapshot
    }

    func refresh() async -> Result<ProviderSnapshot, RefreshFailure> {
        if let snapshot { return .success(snapshot) }
        return .failure(RefreshFailure("none", kind: .refused))
    }
}
