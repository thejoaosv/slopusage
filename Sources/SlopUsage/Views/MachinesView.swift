import SwiftUI

/// The Machines screen on a Mac: one switch that shares everything, the user's machines and iPhones, and one
/// button that updates them all. An iPhone has `MachinesPage`.
struct MachinesView: View {
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover

    private var sharing: MachineSharing { container.stats.sharing }
    private var updates: MachineUpdates { container.machineUpdates }

    var body: some View {
        PopoverScrollView {
            VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
                JoinRequestsCard(signIns: container.signIns)
                MachineUpdateCard(updates: updates)
                SharingCard(isDisabled: updates.isRunning)
                VStack(alignment: .leading, spacing: 6) {
                    VStack(spacing: 0) {
                        thisMac
                        ForEach(sharing.machines) { MachineRow(machine: $0, sharing: sharing, updates: updates, showStats: showStats) }
                        ForEach(sharing.phones) { PhoneRow(phone: $0) }
                        AddPhoneRow(signIns: container.signIns)
                    }
                    .cardSurface()
                    if sharing.isEnabled { setupNote }
                }
                if container.offersMainMachine { mainMachine }
            }
            .animation(Motion.spring, value: sharing.machines.map(\.id) + sharing.phones.map(\.id))
            .padding(.horizontal, PanelMetrics.margin)
            .padding(.top, DashboardContentView.barGap)
            .padding(.bottom, PanelMetrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Also runs again when sharing is turned on here.
        .task(id: sharing.isEnabled) {
            while !Task.isCancelled {
                sharing.refresh()
                await updates.check()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private var mainMachine: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Main Machine")
                Spacer()
                if container.signIns.isChoosingMain { MotionAwareProgressView(controlSize: .small) }
                MainMachinePicker()
                    .labelsHidden()
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, PanelMetrics.controlRowPadding)
            .cardSurface()
            MainMachineNote()
                .font(.panel(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }
    }

    private var thisMac: some View {
        MachineRowLayout(symbol: "laptopcomputer", name: String(localized: "This Mac"), detail: "SlopUsage \(AppInfo.version)", phase: updates.thisMacPhase) {
            Menu {
                Button("Show Stats") { showStats(.thisMac) }
            } label: { MachineMenuLabel() }
                .machineMenu(for: String(localized: "This Mac"))
        }
    }

    @ViewBuilder
    private var setupNote: some View {
        if !sharing.isConnected {
            SettingsNote(String(localized: "Tailscale isn’t connected on this Mac. Install it from tailscale.com and sign in."))
                .padding(.horizontal, 12)
        } else if sharing.machines.contains(where: { $0.state == .notSetUp }) {
            note("To set up a machine, copy its command and run it there once. On a Mac, turn on Share Between Machines in SlopUsage.")
        } else {
            note("To add a machine, sign in to Tailscale on it.")
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.panel(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
    }

    private func showStats(_ scope: StatsScope) {
        container.stats.scope = scope
        popover.showDashboard(on: .stats)
    }
}

/// An iPhone that asked this Mac for something lately.
private struct PhoneRow: View {
    let phone: ConnectedPhone

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            MachineRowLayout(symbol: "iphone", name: phone.name, detail: detail(now: context.date), phase: nil) { EmptyView() }
        }
    }

    private func detail(now: Date) -> String {
        let connected = String(localized: "Connected")
        guard now.timeIntervalSince(phone.seenAt) > 10 * 60 else { return connected }
        return connected + " · " + String(localized: "Last seen \(phone.seenAt.formatted(.relative(presentation: .named)))")
    }
}
