import SwiftUI

/// Settings: the user's accounts and machines, then a page for each kind of setting.
struct SettingsList: View {
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover

    var body: some View {
        PopoverScrollView {
            VStack(spacing: PanelMetrics.sectionSpacing) {
                card {
                    let accounts = container.layout.registry.providers.count
                    row(String(localized: "Accounts"), symbol: "person.crop.circle", value: accounts.formatted()) { popover.toggle(.accounts) }
                    row(String(localized: "Machines"), symbol: "desktopcomputer", value: machines) { popover.toggle(.machines) }
                }
                card { pages([.general, .display, .menuBar, .alerts]) }
                card { pages([.privacy, .advanced]) }
            }
            .padding(.horizontal, PanelMetrics.margin)
            .padding(.top, DashboardContentView.barGap)
            .padding(.bottom, PanelMetrics.margin)
        }
    }

    /// How many devices share, this Mac included.
    private var machines: String {
        let sharing = container.stats.sharing
        return sharing.isEnabled ? (container.stats.otherMachines.count + sharing.phones.count + 1).formatted() : String(localized: "Off")
    }

    private func card(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 0, content: rows)
            .cardSurface()
    }

    private func pages(_ pages: [SettingsPage]) -> some View {
        ForEach(pages, id: \.self) { page in
            row(page.title, symbol: page.symbol) { popover.openSettings(page) }
        }
    }

    private func row(_ title: String, symbol: String, value: String = "", open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                Spacer(minLength: 8)
                Text(verbatim: value)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 22)
            .padding(.horizontal, 12)
            .padding(.vertical, PanelMetrics.controlRowPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
