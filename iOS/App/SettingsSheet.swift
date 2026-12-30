import SwiftUI

/// Settings, with Accounts and Machines on top as on the Mac. Where it is comes from `PopoverState`, so a
/// button anywhere can open one of its pages.
struct SettingsSheet: View {
    private enum Page: Hashable {
        case accounts, account(String), hub(UUID), machines, display, alerts
    }

    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DashboardTab.defaultKey) private var defaultTab = DashboardTab.priority

    var body: some View {
        NavigationStack(path: Binding(get: { path }, set: open)) {
            list
                .navigationTitle("Settings")
                .toolbar { done }
                .navigationDestination(for: Page.self) { page in
                    destination(page)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { done }
                }
        }
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done", systemImage: "checkmark") { dismiss() }
        }
    }

    private var list: some View {
        @Bindable var hideFromScreenShare = container.hideFromScreenShare
        let machines = container.stats.sharing.isEnabled ? container.stats.sharing.machines.count.formatted() : String(localized: "Off")
        return Form {
            Section {
                NavigationLink(value: Page.accounts) {
                    LabeledContent { Text(container.layout.registry.providers.count, format: .number) } label: { Label("Accounts", systemImage: "person.crop.circle") }
                }
                NavigationLink(value: Page.machines) {
                    LabeledContent { Text(verbatim: machines) } label: { Label("Machines", systemImage: "desktopcomputer") }
                }
            }
            Section {
                NavigationLink(value: Page.display) { Label(SettingsPage.display.title, systemImage: SettingsPage.display.symbol) }
                NavigationLink(value: Page.alerts) { Label(SettingsPage.alerts.title, systemImage: SettingsPage.alerts.symbol) }
            }
            Section {
                SettingsPicker("Default Tab", selection: $defaultTab, options: DashboardTab.allCases.map { ($0, $0.label) })
                Toggle(isOn: $hideFromScreenShare.isEnabled) {
                    SettingsRowTitle("Privacy Mode", info: "Hide account names while the screen is recorded or shared")
                }
            }
            Section {
                LabeledContent("Version", value: AppInfo.version)
                Link("SlopUsage on GitHub", destination: URL(string: "https://github.com/thejoaosv/slopusage")!)
            }
        }
        // The icons stay quiet, as in the Mac's list.
        .foregroundStyle(.primary, .secondary)
    }

    @ViewBuilder
    private func destination(_ page: Page) -> some View {
        switch page {
        case .accounts:
            ReorderPage { lift, frames in
                VStack(alignment: .leading, spacing: 10) {
                    if container.layout.orderedProviders().contains(where: \.isFromMac) {
                        Text("To keep an account’s limits current while your Mac is off, open it and sign in on this iPhone.")
                            .font(.panel(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                    }
                    AccountListView(reorderLift: lift, frameStore: frames)
                }
            }
                .navigationTitle("Accounts")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add New Account", systemImage: "plus") { popover.isAddingAccount = true }
                    }
                }
                .task { await container.hubs.syncDue(maxAge: 60) }
        case .account(let id):
            ReorderPage { AccountDetailView(providerID: id, reorderLift: $0, frameStore: $1) }
                // The Mac's account goes once the iPhone signs in to it itself.
                .onChange(of: container.layout.provider(id: id) == nil) { _, isGone in
                    if isGone { popover.customizeProviderID = nil }
                }
                .toolbar {
                    if let provider = container.layout.provider(id: id) {
                        ToolbarItem(placement: .principal) {
                            AccountTitle(provider: provider)
                                .font(.headline)
                                .lineLimit(1)
                                // Its name comes from the Mac.
                                .allowsHitTesting(!provider.isFromMac)
                        }
                    }
                }
        case .hub(let id):
            ReorderPage { _, _ in HubDetailView(hubID: id) }
                .navigationTitle(container.accounts.hubs.first { $0.id == id }?.host ?? "")
        case .machines:
            MachinesView()
                .background(Theme.panelBody)
                .navigationTitle("Machines")
        case .display:
            Form { DisplaySettings() }
                .navigationTitle(SettingsPage.display.title)
        case .alerts:
            Form {
                AlertSettings(notifications: .shared) {
                    Link("Notifications are off for SlopUsage. Open Settings to turn them on.", destination: URL(string: UIApplication.openNotificationSettingsURLString)!)
                }
            }
            .navigationTitle(SettingsPage.alerts.title)
        }
    }

    private var path: [Page] {
        switch popover.screen {
        case .dashboard, .settings: []
        case .accounts:
            [.accounts] + (popover.customizeHubID.map { [.hub($0)] } ?? []) + (popover.customizeProviderID.map { [.account($0)] } ?? [])
        case .machines: [.machines]
        case .settingsPage: [popover.settingsPage == .alerts ? .alerts : .display]
        }
    }

    private func open(_ path: [Page]) {
        // The sheet reads its path once more as it closes.
        guard popover.screen != .dashboard else { return }
        switch path.first {
        case nil: popover.screen = .settings
        case .machines: popover.screen = .machines
        case .display, .alerts:
            popover.settingsPage = path.first == .alerts ? .alerts : .display
            popover.screen = .settingsPage
        case .accounts, .account, .hub:
            popover.screen = .accounts
            popover.customizeHubID = path.lazy.compactMap { if case .hub(let id) = $0 { id } else { nil } }.first
            popover.customizeProviderID = path.lazy.compactMap { if case .account(let id) = $0 { id } else { nil } }.first
        }
    }
}

/// A page of cards whose rows can be dragged into another order.
private struct ReorderPage<Content: View>: View {
    @ViewBuilder let content: (Binding<ReorderLift?>, ReorderFrameStore) -> Content
    @State private var lift: ReorderLift?
    @State private var frameStore = ReorderFrameStore()

    var body: some View {
        PopoverScrollView {
            content($lift, frameStore)
                .padding(.horizontal, PanelMetrics.margin)
                .padding(.vertical, PanelMetrics.margin)
                .frame(maxWidth: .infinity)
        }
        .onPreferenceChange(ReorderFramePreferenceKey.self) { frameStore.frames = $0 }
        .reorderSpace($lift)
        .background(Theme.panelBody)
    }
}
