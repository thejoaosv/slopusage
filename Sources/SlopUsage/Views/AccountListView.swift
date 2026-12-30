import SwiftUI

struct AccountListView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LayoutStore.self) private var layout
    @Environment(PopoverState.self) private var popover
    @Binding var reorderLift: ReorderLift?
    let frameStore: ReorderFrameStore

    var body: some View {
        let providers = directProviders
        let hubs = container.accounts.hubs
        VStack(spacing: PanelMetrics.sectionSpacing) {
            if providers.isEmpty, hubs.isEmpty {
                ContentUnavailableView { Label("No Accounts", systemImage: "person.crop.circle") }
            } else if !providers.isEmpty {
                VStack(spacing: 0) {
                    ForEach(providers) { provider in
                        accountRow(provider)
                    }
                }
                .cardSurface()
            }
            if !hubs.isEmpty {
                VStack(spacing: 0) {
                    ForEach(hubs) { hub in
                        CLIProxyHubRow(hub: hub) { popover.customizeHubID = hub.id }
                    }
                }
                .cardSurface()
            }
        }
        .animation(Motion.spring, value: providers.map(\.id))
        .animation(Motion.spring, value: hubs.map(\.id))
    }

    /// A hub's accounts are listed on its page, not here.
    private var directProviders: [Provider] {
        layout.orderedProviders().filter { $0.hubHost == nil }
    }

    private func accountRow(_ provider: Provider) -> some View {
        let summary = container.accountSyncSummary(for: provider)
        let hasProblem = provider.isEnabled && container.dataStore.problem(for: provider.id) != nil
        return AccountListRow(
            provider: provider,
            subtitle: summary.listSubtitle,
            hasProblem: hasProblem,
            grip: { ReorderGrip().highPriorityGesture(accountDragGesture(for: provider)) },
            onOpen: { popover.customizeProviderID = provider.id }
        )
        .opacity(reorderLift?.id == provider.id ? 0 : 1)
        .reorderFrame(id: provider.id)
    }

    private func accountDragGesture(for provider: Provider) -> some Gesture {
        let summary = container.accountSyncSummary(for: provider)
        return reorderDragGesture(
            id: provider.id,
            frameStore: frameStore,
            lift: $reorderLift,
            preview: { AccountListRow(provider: provider, subtitle: summary.listSubtitle, grip: { ReorderGrip() }).liftedRowSurface() },
            orderedIDs: { directProviders.map(\.id) },
            reorder: { layout.reorderProvider(dragged: provider.id, target: $0) }
        )
    }
}
