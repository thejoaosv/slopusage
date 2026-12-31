#if canImport(AppKit)
import AppKit
#endif
import SwiftUI

struct WidgetGroupedListView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LayoutStore.self) private var layout
    @Environment(WidgetDataStore.self) private var dataStore
    @Environment(AccountRenameStore.self) private var renaming
    @Environment(PopoverState.self) private var popover
    @Environment(\.colorScheme) private var colorScheme
    @Binding var reorderLift: ReorderLift?
    var customizing = false
    /// Where Share Screenshot puts the card.
    var sharePasteboard: NSPasteboard = .general

    @State private var frameStore = ReorderFrameStore()

    var body: some View {
        let families = liveFamilies()
        VStack(alignment: .leading, spacing: DashboardGrid.sectionSpacing) {
            #if os(iOS)
            if !customizing, showsMeterStylePicker(in: families) {
                Picker("Show Usage As", selection: Binding(
                    get: { dataStore.meterStyle },
                    set: { mode in withAnimation(Motion.spring) { dataStore.meterStyle = mode } }
                )) {
                    Text(WidgetDisplayMode.remaining.label).tag(WidgetDisplayMode.remaining)
                    Text(WidgetDisplayMode.used.label).tag(WidgetDisplayMode.used)
                }
                .pickerStyle(.segmented)
                .controlSize(.large)
            }
            #endif
            if families.isEmpty { DashboardMessage.everythingHidden }
            ForEach(families) { family in
                section(family, families: families)
                    .contextMenu {
                        if !customizing { DashboardMenu(sections: DashboardMenus.provider(family), perform: perform) }
                    }
                    .opacity(reorderLift?.id == Self.familyFrameID(family.id) ? 0 : 1)
                    .reorderFrame(id: Self.familyFrameID(family.id))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onPreferenceChange(ReorderFramePreferenceKey.self) { frameStore.frames = $0 }
        .animation(Motion.spring, value: families.map(\.id))
    }

    #if os(macOS)
    private var reorders: GestureMask { .all }
    #else
    /// A finger's drag scrolls, except in Customize, where rows have a grip.
    private var reorders: GestureMask { customizing ? .all : .subviews }
    #endif

    #if os(iOS)
    private func showsMeterStylePicker(in families: [DashboardFamily]) -> Bool {
        families.contains { family in
            family.accounts.contains { account in
                account.lines.contains { $0.data.hasMeterStyleToggle }
            }
        }
    }
    #endif

    private func liveFamilies() -> [DashboardFamily] {
        if customizing { return dataStore.families(in: layout.customizableGroups) }
        // Unchecking all of an account's rows takes its card away too, unless it needs the user.
        return dataStore.families(in: layout.displayGroups).compactMap { family in
            var family = family
            family.accounts.removeAll { $0.lines.isEmpty && $0.waitingMetricIDs.isEmpty && !status(for: $0).isShowing }
            return family.accounts.isEmpty ? nil : family
        }
    }

    private func plans(for family: DashboardFamily) -> [String: String] {
        Dictionary(uniqueKeysWithValues: family.accounts.compactMap { account in
            dataStore.plan(of: account).map { (account.id, $0) }
        })
    }

    /// A unified account shows the first of its accounts that needs the user, and Fix opens that one.
    private func status(for account: DashboardAccount) -> AccountStatus {
        let ids = account.accountIDs
        func first(_ read: (String) -> String?) -> (id: String, text: String)? {
            for id in ids {
                if let text = read(id) { return (id, text) }
            }
            return nil
        }
        let notice = first(dataStore.notice(for:))
        let staleness = first(dataStore.stalenessHint(for:))
        return AccountStatus(
            refreshing: ids.contains(where: dataStore.refreshingProviderIDs.contains),
            notice: notice?.text,
            staleness: staleness?.text,
            onFix: { popover.openAccounts(notice?.id ?? staleness?.id ?? ids[0]) }
        )
    }

    private func section(_ family: DashboardFamily, families: [DashboardFamily]) -> some View {
        DashboardProviderSection(family: family) { isHovered in
            header(of: family, isHovered: isHovered, showsGrip: customizing && families.count > 1)
            .highPriorityGesture(familyDragGesture(for: family), including: reorders)
            .reorderActions(family.id, among: customizing ? families.map(\.id) : []) { layout.reorderFamily(dragged: family.id, target: $0) }
        } account: { account in
            accountSection(account, in: family)
        }
        .animation(Motion.modeSwitch, value: customizing)
    }

    private func header(of family: DashboardFamily, isHovered: Bool, showsGrip: Bool) -> DashboardProviderHeader {
        #if os(macOS)
        DashboardProviderHeader(
            provider: family.provider, isRevealed: isHovered, showsGrip: showsGrip,
            onCopyScreenshot: customizing ? nil : { shareScreenshot(family.accounts.map(\.id)) }
        )
        #else
        DashboardProviderHeader(
            provider: family.provider, showsGrip: showsGrip,
            menu: customizing ? nil : DashboardMenu(sections: DashboardMenus.provider(family), perform: perform)
        )
        #endif
    }

    private func accountSection(_ account: DashboardAccount, in family: DashboardFamily) -> some View {
        let accountStatus = status(for: account)
        return VStack(alignment: .leading, spacing: 0) {
            DashboardAccountCaption(
                account: account, plan: dataStore.plan(of: account), status: accountStatus,
                hasSiblingAccounts: family.accounts.count > 1, customizing: customizing
            )
            .highPriorityGesture(accountDragGesture(for: account, in: family), including: account.members.isEmpty ? reorders : .subviews)
            .reorderActions(account.id, among: customizing ? family.accounts.map(\.id) : []) { layout.reorderProvider(dragged: account.id, target: $0) }

            if customizing, account.lines.isEmpty, account.waitingMetricIDs.isEmpty {
                Text("No readings yet.").foregroundStyle(.secondary)
            }
            DashboardLineStack(account: account) { line in
                if customizing {
                    editableRow(line, in: account)
                        .transition(.offset(x: -20).combined(with: .opacity))
                } else {
                    liveRow(line, in: account, family: family, status: accountStatus)
                        .transition(.offset(x: 20).combined(with: .opacity))
                }
            }
        }
        .contextMenu {
            if !customizing, account.members.isEmpty {
                DashboardMenu(
                    sections: DashboardMenus.account(account, status: accountStatus.notice ?? accountStatus.staleness),
                    perform: perform
                )
            }
        }
        .opacity(reorderLift?.id == account.id ? 0 : 1)
        .reorderFrame(id: account.id)
    }

    private func editableRow(_ line: DashboardLine, in account: DashboardAccount) -> some View {
        CustomizeRow(line: line, isShown: Binding(
            get: { line.isShown(hiding: layout.state.hiddenMetricIDs) },
            set: { layout.setMetrics(line.metricIDs, shown: $0) }
        )) {
            if account.lines.count > 1 { ReorderGrip() }
        }
        .reorderActions(line.id, among: account.lines.map(\.id)) { layout.reorderMetric(dragged: line.id, target: $0, in: account) }
        .opacity(reorderLift?.id == line.id ? 0 : 1)
        .highPriorityGesture(metricDragGesture(for: line, in: account), including: reorders)
        .reorderFrame(id: line.id)
    }

    @ViewBuilder
    private func liveRow(_ line: DashboardLine, in account: DashboardAccount, family: DashboardFamily, status: AccountStatus) -> some View {
        if account.members.isEmpty {
            DashboardLiveRow(
                line: line,
                resetClaim: { container.resetClaim(for: account.id) },
                breakdown: dataStore.usageBreakdown(for: line.descriptor),
                accountStatus: status,
                snapshotDate: dataStore.snapshots[account.id]?.refreshedAt,
                onToggleMeterStyle: { withAnimation(Motion.spring) { dataStore.meterStyle.toggle() } },
                onToggleResetDisplay: { dataStore.resetDisplayMode.toggle() }
            )
            .opacity(reorderLift?.id == line.id ? 0 : 1)
            .highPriorityGesture(metricDragGesture(for: line, in: account), including: reorders)
            .contentShape(Rectangle())
            .contextMenu {
                DashboardMenu(
                    sections: [metricMenu(line, in: account)]
                        + DashboardMenus.account(account, status: status.notice ?? status.staleness),
                    perform: perform
                )
            }
            .reorderFrame(id: line.id)
        } else {
            DashboardUnifiedRow(
                line: line,
                resetClaim: container.resetClaim(for:),
                onToggleMeterStyle: { withAnimation(Motion.spring) { dataStore.meterStyle.toggle() } },
                onToggleResetDisplay: { dataStore.resetDisplayMode.toggle() }
            )
            .contextMenu {
                DashboardMenu(sections: [metricMenu(line, in: account)] + DashboardMenus.provider(family), perform: perform)
            }
        }
    }

    private func metricMenu(_ line: DashboardLine, in account: DashboardAccount) -> [DashboardMenuItem] {
        DashboardMenus.metric(line.metricIDs, inMenuBar: line.isSelected(in: layout.menuBarIDs(for: account)))
    }

    private func perform(_ command: DashboardCommand) {
        switch command {
        case .refresh(let accountIDs):
            Task { await dataStore.refresh(providerIDs: accountIDs, force: true) }
        case .manageAccounts:
            popover.openAccounts(nil)
        case .open(let url):
            NSWorkspace.shared.open(url)
        case .rename(let accountID):
            renaming.begin(accountID)
        case .editAccount(let accountID):
            popover.openAccounts(accountID)
        case .shareScreenshot(let accountIDs):
            shareScreenshot(accountIDs)
        case .showInMenuBar(let ids, let shown):
            layout.setMenuBar(ids, shown: shown, in: liveFamilies().flatMap(\.accounts))
        case .hide(let metricIDs):
            layout.setMetrics(metricIDs, shown: false)
        case .unifyAccounts(let kind, let unifies):
            withAnimation(Motion.spring) { _ = layout.setUnifiesAccounts(unifies, of: kind) }
        }
    }

    @discardableResult
    private func shareScreenshot(_ accountIDs: [String]) -> Bool {
        guard let live = liveFamilies().first(where: { $0.accounts.contains { accountIDs.contains($0.id) } }) else { return false }
        let accounts = live.accounts.filter { accountIDs.contains($0.id) }
        let family = DashboardFamily(id: live.id, provider: accounts[0].provider, accounts: accounts)
        let card = ShareCardView(
            family: family, plans: plans(for: family), appearance: colorScheme, blursAccountNames: container.hideFromScreenShare.isEnabled
        )
        guard ShareCardRenderer.copy(card, named: family.id, to: sharePasteboard) else { return false }
        popover.shareNotice.present()
        return true
    }

    private func visibleLineIDs(for accountID: String) -> [String] {
        liveFamilies().flatMap(\.accounts).first { $0.id == accountID }?.lines.map(\.id) ?? []
    }

    private func metricDragGesture(for line: DashboardLine, in account: DashboardAccount) -> some Gesture {
        reorderDragGesture(
            id: line.id,
            frameStore: frameStore,
            lift: $reorderLift,
            preview: {
                Group {
                    if customizing {
                        CustomizeRow(line: line, isShown: .constant(line.isShown(hiding: layout.state.hiddenMetricIDs))) {
                            ReorderGrip()
                        }
                    } else {
                        DashboardMetricRow(model: line.data.dashboardRow())
                    }
                }
                .padding(.horizontal, DashboardGrid.cardPadding)
                .liftedRowSurface()
            },
            orderedIDs: { visibleLineIDs(for: account.id) },
            reorder: { layout.reorderMetric(dragged: line.id, target: $0, in: account) }
        )
    }

    private static func familyFrameID(_ familyID: String) -> String { "family:\(familyID)" }

    private func accountDragGesture(for account: DashboardAccount, in family: DashboardFamily) -> some Gesture {
        reorderDragGesture(
            id: account.id,
            frameStore: frameStore,
            lift: $reorderLift,
            preview: {
                accountPreview(account, in: family, plan: dataStore.plan(of: account))
                    .padding(DashboardGrid.cardPadding)
                    .liftedRowSurface()
            },
            orderedIDs: { liveFamilies().first { $0.id == family.id }?.accounts.map(\.id) ?? [] },
            reorder: { layout.reorderProvider(dragged: account.id, target: $0) }
        )
    }

    private func accountPreview(_ account: DashboardAccount, in family: DashboardFamily, plan: String?) -> some View {
        DashboardAccountRows(
            account: account, plan: plan, hasSiblingAccounts: family.accounts.count > 1,
            hiddenIDs: customizing ? layout.state.hiddenMetricIDs : nil
        )
    }

    private func familyDragGesture(for family: DashboardFamily) -> some Gesture {
        reorderDragGesture(
            id: Self.familyFrameID(family.id),
            frameStore: frameStore,
            lift: $reorderLift,
            preview: {
                let plans = plans(for: family)
                return DashboardProviderSection(family: family) { _ in
                    DashboardProviderHeader(provider: family.provider, showsGrip: customizing)
                } account: { account in
                    accountPreview(account, in: family, plan: plans[account.id])
                }
            },
            orderedIDs: { liveFamilies().map { Self.familyFrameID($0.id) } },
            reorder: { target in
                layout.reorderFamily(dragged: family.id, target: String(target.dropFirst("family:".count)))
            }
        )
    }
}
