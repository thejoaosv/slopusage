import SwiftUI

/// One limit as a widget shows it.
struct WidgetLimit: Identifiable {
    let id: String
    let provider: Provider
    let data: WidgetData
    let severity: WidgetData.MeterSeverity
}

/// Every account's limits, read the way the app does and with its settings, but without signing in anywhere.
@MainActor
struct WidgetLimits {
    let layout: LayoutStore
    let dataStore: WidgetDataStore
    /// Whether the Mac didn't answer, so its accounts show what it said last.
    let isMacAway: Bool

    /// Asks the Mac first, so a widget is current without the app. The iPhone's own accounts come from their
    /// last reading: only the app renews their sign-ins.
    static func load(asksMac: Bool) async -> WidgetLimits {
        let defaults = PhoneStorage.defaults
        let link = PhoneLink(defaults: defaults)
        #if !SLOPUSAGE_DEVELOPMENT
        if asksMac { await link.refresh() }
        #endif
        let own = AccountStore(defaults: defaults).accounts.map { account in
            SharedAccount(id: account.cardID, kind: account.kind, label: account.label, organization: account.organization, domain: account.domain)
        }
        let runtimes = (own + link.accounts).map { RemoteAccountRuntime(account: $0, link: link) }
        let registry = WidgetRegistry.from(runtimes)
        let layout = LayoutStore(registry: registry, defaults: defaults)
        let dataStore = WidgetDataStore(registry: registry, providers: runtimes, defaults: defaults)
        for account in link.accounts { dataStore.snapshots[account.id] = account.snapshot }
        return WidgetLimits(layout: layout, dataStore: dataStore, isMacAway: link.host != nil && link.state == .unreachable)
    }

    /// The limits in one account or in all: first what needs attention, as on Priority, then the user's order.
    func limits(of accountID: String?, at date: Date) -> [WidgetLimit] {
        let groups = layout.displayGroups
        let board = dataStore.priorityBoard(in: groups, now: date)
        let urgent = board.attention + board.useItOrLoseIt
        var rows = urgent.map { WidgetLimit(id: $0.id, provider: $0.provider, data: $0.data, severity: $0.reason.severity) }
        let listed = Set(rows.map(\.id))
        var spent: [WidgetLimit] = []
        for account in dataStore.accounts(in: groups) {
            for line in account.lines where line.data.hasData && line.data.isBounded && !listed.contains(line.id) {
                let row = WidgetLimit(id: line.id, provider: account.provider, data: line.data, severity: line.data.severity)
                if line.data.isSpent { spent.append(row) } else { rows.append(row) }
            }
        }
        rows += spent
        guard let accountID else { return rows }
        return rows.filter { $0.provider.id == accountID }
    }
}
