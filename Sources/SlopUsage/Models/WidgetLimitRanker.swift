import Foundation

/// Ranks limits for compact widget surfaces (Home Screen & Lock Screen):
/// 1. Suppresses shorter/sub-limits that are blocked because a broader window on the same account is already spent (0% left).
/// 2. Surfaces running-out and spent (`0% left`) limits first instead of burying spent limits behind 100%-left rows.
/// 3. Sorts healthy limits by tightest remaining capacity first, round-robining across accounts when showing all accounts.
enum WidgetLimitRanker {
    struct Row: Identifiable {
        let id: String
        let provider: Provider
        let data: WidgetData
        let severity: WidgetData.MeterSeverity
    }

    @MainActor
    static func rows(
        in groups: [ProviderMetrics],
        dataStore: WidgetDataStore,
        accountID: String? = nil,
        at date: Date
    ) -> [Row] {
        let allAccounts = dataStore.accounts(in: groups)
        let accounts = accountID.map { id in allAccounts.filter { $0.provider.id == id } } ?? allAccounts
        guard !accounts.isEmpty else { return [] }

        var blockedLineIDs = Set<String>()
        for account in accounts {
            let spentKeys = Set(
                account.lines
                    .filter { $0.data.hasData && $0.data.isBounded && $0.data.isSpent }
                    .map(\.descriptor.key)
            )
            guard !spentKeys.isEmpty else { continue }
            for line in account.lines where line.data.hasData && line.data.isBounded && !line.data.isSpent {
                let blockers = blockingParentKeys(for: line.descriptor)
                if blockers.contains(where: { spentKeys.contains($0) }) {
                    blockedLineIDs.insert(line.id)
                }
            }
        }

        let filteredGroups = accountID.map { id in groups.filter { $0.provider.id == id } } ?? groups
        let board = dataStore.priorityBoard(in: filteredGroups, now: date)

        var result: [Row] = []
        var listed = Set<String>()
        var urgentProviderIDs = Set<String>()

        func append(_ item: PriorityItem) {
            guard item.data.hasData, item.data.isBounded,
                  !blockedLineIDs.contains(item.id),
                  listed.insert(item.id).inserted else { return }
            result.append(Row(id: item.id, provider: item.provider, data: item.data, severity: item.reason.severity))
            urgentProviderIDs.insert(item.provider.id)
        }

        // Order urgent rows by true severity so exhausted (`0% left`) and critical limits
        // always appear ahead of warning, burning-fast (which may still have plenty left), and use-it-or-lose-it.
        let criticalLow = board.attention.filter { $0.reason.severity == .critical }
        let warningLow = board.attention.filter { $0.reason.severity == .warning }
        let burningFast = board.attention.filter { $0.reason.severity == .normal }

        for item in board.usedUp { append(item) }
        for item in criticalLow { append(item) }
        for item in warningLow { append(item) }
        for item in burningFast { append(item) }
        for item in board.useItOrLoseIt { append(item) }

        // Remaining healthy limits per account, tightest (lowest remaining fraction) first.
        struct AccountPool {
            let providerID: String
            let accountOrder: Int
            let alreadyUrgent: Bool
            var rows: [Row]
        }

        var pools: [AccountPool] = []
        for (accountIndex, account) in accounts.enumerated() {
            let healthy = account.lines.enumerated().compactMap { lineIndex, line -> (Int, Row)? in
                guard line.data.hasData, line.data.isBounded,
                      !blockedLineIDs.contains(line.id),
                      !listed.contains(line.id) else { return nil }
                return (lineIndex, Row(id: line.id, provider: account.provider, data: line.data, severity: line.data.severity))
            }
            .sorted { lhs, rhs in
                let leftRem = lhs.1.data.remainingFraction
                let rightRem = rhs.1.data.remainingFraction
                if leftRem != rightRem { return leftRem < rightRem }
                return lhs.0 < rhs.0
            }
            .map(\.1)

            guard !healthy.isEmpty else { continue }
            pools.append(AccountPool(
                providerID: account.provider.id,
                accountOrder: accountIndex,
                alreadyUrgent: urgentProviderIDs.contains(account.provider.id),
                rows: healthy
            ))
        }

        if accountID != nil {
            for pool in pools {
                result.append(contentsOf: pool.rows)
            }
            return result
        }

        // Multi-account widget: give accounts not yet represented in the urgent tier one slot first,
        // then round-robin remaining limits across all accounts (lowest remaining % first per pass).
        var cursors = Array(repeating: 0, count: pools.count)

        let unrepresented = pools.indices
            .filter { !pools[$0].alreadyUrgent }
            .sorted { lhs, rhs in
                let l = pools[lhs].rows[0].data.remainingFraction
                let r = pools[rhs].rows[0].data.remainingFraction
                if l != r { return l < r }
                return pools[lhs].accountOrder < pools[rhs].accountOrder
            }
        for index in unrepresented {
            result.append(pools[index].rows[0])
            cursors[index] = 1
        }

        while true {
            let candidates = pools.indices
                .filter { cursors[$0] < pools[$0].rows.count }
                .sorted { lhs, rhs in
                    let l = pools[lhs].rows[cursors[lhs]].data.remainingFraction
                    let r = pools[rhs].rows[cursors[rhs]].data.remainingFraction
                    if l != r { return l < r }
                    return pools[lhs].accountOrder < pools[rhs].accountOrder
                }
            guard !candidates.isEmpty else { break }
            for index in candidates {
                result.append(pools[index].rows[cursors[index]])
                cursors[index] += 1
            }
        }

        return result
    }

    /// Metric keys on the same account whose exhaustion (`0% left`) blocks using `descriptor`.
    static func blockingParentKeys(for descriptor: WidgetDescriptor) -> [String] {
        switch (descriptor.providerKind, descriptor.key) {
        case (.claude, "session"), (.claude, "sonnet"), (.claude, "fable"):
            ["weekly"]
        case (.codex, "session"):
            ["weekly"]
        case (.codex, "spark"):
            ["sparkWeekly"]
        case (.antigravity, "geminiPro"):
            ["geminiWeekly"]
        case (.antigravity, "claude"):
            ["claudeWeekly"]
        case (.devin, "daily"):
            ["weekly"]
        case (.muse, "session"):
            ["weekly"]
        case (.ollama, "session"):
            ["weekly", "monthly"]
        case (.ollama, "weekly"):
            ["monthly"]
        case (.opencodeGo, "session"):
            ["weekly", "monthly"]
        case (.opencodeGo, "weekly"):
            ["monthly"]
        case (.vercel, "session"):
            ["monthly"]
        case (.zai, "session"):
            ["weekly"]
        default:
            []
        }
    }
}
