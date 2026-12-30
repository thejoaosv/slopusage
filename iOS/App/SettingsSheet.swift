import SwiftUI

/// Settings, with Accounts and Machines on top as on the Mac. Where it is comes from `PopoverState`, so a
/// button anywhere can open one of its pages.
struct SettingsSheet: View {
    enum Page: Hashable {
        case accounts, account(String), hub(UUID), machines, display, alerts
    }

    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DashboardTab.defaultKey) private var defaultTab = DashboardTab.priority

    var body: some View {
        // Passing `open` itself crashes the Swift compiler in Xcode 26.
        NavigationStack(path: Binding(get: { path }, set: { open($0) })) {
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
        let sharing = container.stats.sharing
        let machines = sharing.isEnabled ? (sharing.machines.count + 1).formatted() : String(localized: "Off")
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
                Link("Report an Issue…", destination: URL(string: "https://github.com/zulelabs/slopusage/issues/new/choose")!)
                Link("SlopUsage on GitHub", destination: URL(string: "https://github.com/zulelabs/slopusage")!)
            } footer: {
                Text("SlopUsage \(AppInfo.version)")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
        }
        .scrollContentBackground(.hidden)
        .background { Theme.appBackground }
    }

    @ViewBuilder
    private func destination(_ page: Page) -> some View {
        switch page {
        case .accounts:
            AccountListPage()
        case .account(let id):
            AccountPage(providerID: id)
                // The Mac's account goes once the iPhone signs in to it itself.
                .onChange(of: container.layout.provider(id: id) == nil) { _, isGone in
                    if isGone { popover.customizeProviderID = nil }
                }
        case .hub(let id):
            HubPage(hubID: id)
        case .machines:
            MachinesPage()
        case .display:
            Form { DisplaySettings() }
                .scrollContentBackground(.hidden)
                .background { Theme.appBackground }
                .navigationTitle(SettingsPage.display.title)
        case .alerts:
            Form {
                AlertSettings(notifications: .shared) {
                    Link("Notifications are off for SlopUsage. Open Settings to turn them on.", destination: URL(string: UIApplication.openNotificationSettingsURLString)!)
                }
            }
            .scrollContentBackground(.hidden)
            .background { Theme.appBackground }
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
