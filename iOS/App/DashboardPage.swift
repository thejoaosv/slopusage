import SwiftUI

/// One tab: its cards under a large title, with what the Mac keeps in its footer in the bar.
struct DashboardPage: View {
    let tab: DashboardTab
    @Environment(AppContainer.self) private var container
    @Environment(LayoutStore.self) private var layout
    @Environment(WidgetDataStore.self) private var dataStore
    @Environment(PopoverState.self) private var popover
    @Environment(PhoneLink.self) private var link
    @Environment(\.colorScheme) private var colorScheme
    @State private var reorderLift: ReorderLift?

    /// Wide enough for the rows, and no wider on an iPad.
    private static let maxWidth: CGFloat = 640

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if !isCustomizing { WrappedBanner() }
                    content
                }
                .padding(.horizontal, PanelMetrics.margin)
                .padding(.vertical, 12)
                .frame(maxWidth: Self.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .background { Theme.appBackground }
            .refreshable { await container.refreshNow() }
            .navigationTitle(tab.label)
            .navigationSubtitle(subtitle)
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar { toolbar }
        }
        .overlay(alignment: .topLeading) {
            if let reorderLift { ReorderLiftPreview(lift: reorderLift) }
        }
        .coordinateSpace(name: ReorderSpace.name)
        .onChange(of: isCustomizing) { reorderLift = nil }
    }

    private var isCustomizing: Bool { tab == .allUsage && popover.isCustomizing }

    @ViewBuilder
    private var content: some View {
        if tab == .stats {
            StatsDashboardView()
        } else if layout.registry.providers.isEmpty {
            EmptyDashboardView(defaults: PhoneStorage.defaults, addAccount: { popover.isAddingAccount = true }, connect: { popover.isConnecting = true })
                .containerRelativeFrame(.vertical, alignment: .center) { height, _ in height * 0.8 }
        } else if !layout.registry.providers.contains(where: \.isEnabled) {
            DashboardMessage(text: "All accounts are disabled. Turn one back on in Accounts.")
        } else if layout.displayGroups.isEmpty, !isCustomizing {
            DashboardMessage.everythingHidden
        } else if tab == .priority {
            PriorityDashboardView()
        } else {
            WidgetGroupedListView(reorderLift: $reorderLift, customizing: isCustomizing)
        }
    }

    /// A problem with the link comes before when the numbers are from.
    private var subtitle: Text {
        if tab == .stats, !container.stats.otherMachines.isEmpty { return Text(verbatim: machinePicker.name) }
        if let problem = link.problem { return Text(verbatim: problem) }
        if container.isRefreshingNow || !dataStore.refreshingProviderIDs.isEmpty { return Text("Updating…") }
        guard !layout.displayGroups.isEmpty, let date = dataStore.lastRefreshAt else { return Text(verbatim: "") }
        return Text("Updated at \(TimeFormatSetting.current.shortTime(date))")
    }

    // MARK: Bar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if isCustomizing {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark") { withAnimation(Motion.modeSwitch) { popover.isCustomizing = false } }
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if container.machineUpdates.hasUpdates || container.machineUpdates.isUpdating {
                    Button("Update All Machines", systemImage: "arrow.down.circle") { container.updateAllMachines() }
                }
                switch tab {
                case .allUsage:
                    if !layout.customizableGroups.isEmpty {
                        Button("Customize", systemImage: "slider.horizontal.3") { withAnimation(Motion.modeSwitch) { popover.isCustomizing = true } }
                    }
                case .priority:
                    if board.hasRows { Button("Share Screenshot", systemImage: Clipboard.pictureSymbol, action: share) }
                case .stats:
                    if !container.stats.otherMachines.isEmpty { machinePicker }
                    if !container.stats.snapshot.isEmpty { Button("Share Screenshot", systemImage: Clipboard.pictureSymbol, action: share) }
                }
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { popover.screen = .settings }
            }
        }
    }

    private var machinePicker: StatsMachinePicker {
        StatsMachinePicker(machines: container.stats.otherMachines, scope: Bindable(container.stats).scope)
    }

    private var board: PriorityBoard {
        dataStore.priorityBoard(in: layout.displayGroups, now: Date(), hidingEmails: !container.hideFromScreenShare.isEnabled)
    }

    private func share() {
        if tab == .stats {
            ShareCardRenderer.copy(StatsShareCard(
                snapshot: container.stats.snapshot, focus: container.stats.metricFocus, appearance: colorScheme
            ), named: "stats")
        } else {
            ShareCardRenderer.copy(PriorityShareCard(
                board: board, now: Date(), appearance: colorScheme, blursAccountNames: container.hideFromScreenShare.isEnabled
            ), named: "priority")
        }
    }
}
