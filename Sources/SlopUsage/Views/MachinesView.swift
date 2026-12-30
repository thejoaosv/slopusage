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
                if container.offersMainMachine { mainMachine }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your Devices")
                        .font(.panel(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                    VStack(spacing: 0) {
                        thisMac
                        ForEach(sharing.machines) { machine in
                            MachineRow(
                                machine: machine,
                                sharing: sharing,
                                updates: updates,
                                isMain: machine.host != nil && machine.host == container.signIns.main?.host,
                                canChooseMain: container.offersMainMachine && machine.version != nil && machine.host != nil,
                                antigravityCount: machine.host.map { container.antigravityAccountCount(on: $0) } ?? 0,
                                onToggleMain: { toggleMain(for: machine) },
                                onAddAntigravity: machine.state == .ready && machine.version != nil && container.signIns.isOn
                                    ? machine.host.map { host in { popover.beginAntigravitySignIn(on: .remote(host: host, name: machine.name)) } }
                                    : nil,
                                showStats: showStats
                            )
                        }
                        ForEach(sharing.phones) { PhoneRow(phone: $0) }
                        AddPhoneRow(signIns: container.signIns)
                    }
                    .cardSurface()
                    if sharing.isEnabled { setupNote }
                }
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
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Main Machine")
                        .lineLimit(1)
                    mainStatusLabel
                }
                .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                if container.signIns.isChoosingMain { MotionAwareProgressView(controlSize: .small) }
                MainMachinePicker()
                    .labelsHidden()
                    .frame(maxWidth: 160, alignment: .trailing)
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

    @ViewBuilder
    private var mainStatusLabel: some View {
        if let main = container.signIns.main {
            let isOffline = main.host != container.signIns.own && container.mainLimits.isAnswering == false
            HStack(spacing: 4) {
                Circle()
                    .fill(isOffline ? Theme.notice : Theme.positive)
                    .frame(width: 6, height: 6)
                Text(isOffline ? "Offline" : "Active")
                    .font(.panel(size: 11, weight: .medium))
                    .foregroundStyle(isOffline ? Theme.notice : Theme.positive)
            }
        }
    }

    private var thisMac: some View {
        let isMain = container.signIns.main != nil && container.signIns.main?.host == container.signIns.own
        let agyCount = container.antigravityAccountCount(on: nil)
        let detail = agyCount > 0
            ? "SlopUsage \(AppInfo.version) · " + String(localized: "\(agyCount) Antigravity")
            : "SlopUsage \(AppInfo.version)"
        return MachineRowLayout(
            symbol: "laptopcomputer",
            name: String(localized: "This Mac"),
            badge: isMain ? String(localized: "Main") : nil,
            detail: detail,
            phase: updates.thisMacPhase
        ) {
            Menu {
                Button("Show Stats") { showStats(.thisMac) }
                if container.offersMainMachine, let own = container.signIns.own {
                    Divider()
                    if isMain {
                        Button("Stop Being Main Machine") { chooseMain(nil) }
                            .disabled(container.signIns.isChoosingMain)
                    } else {
                        Button("Set as Main Machine") {
                            let name = own.split(separator: ".").first.map(String.init) ?? own
                            chooseMain(MainMachine(host: own, name: name, os: "macOS"))
                        }
                        .disabled(container.signIns.isChoosingMain)
                    }
                }
                Divider()
                Button("Add Antigravity Sign-In…") {
                    popover.beginAntigravitySignIn(on: .thisMac)
                }
            } label: { MachineMenuLabel() }
                .machineMenu(for: String(localized: "This Mac"))
        }
    }

    private func toggleMain(for machine: Machine) {
        guard let host = machine.host else { return }
        if host == container.signIns.main?.host {
            chooseMain(nil)
        } else {
            chooseMain(MainMachine(host: host, name: machine.name, os: machine.os))
        }
    }

    private func chooseMain(_ target: MainMachine?) {
        Task {
            guard await container.signIns.choose(target) else { return }
            await container.refreshNow()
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
