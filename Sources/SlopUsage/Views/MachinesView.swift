import SwiftUI

/// The Machines screen: the user's computers, what each one runs, and one button that updates them all.
struct MachinesView: View {
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover

    private var sharing: MachineSharing { container.stats.sharing }
    private var updates: MachineUpdates { container.machineUpdates }

    var body: some View {
        PopoverScrollView {
            VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
                #if os(macOS)
                JoinRequestsCard(signIns: container.signIns)
                #endif
                MachineUpdateCard(updates: updates)
                #if os(macOS)
                VStack(alignment: .leading, spacing: 6) {
                    combineToggle
                        .cardSurface()
                    note("Adds up usage from all your computers in Stats, over Tailscale. Only totals are shared, never chats or project names.")
                }
                SignInSharingCard(signIns: container.signIns, sharing: sharing, isDisabled: updates.isRunning)
                #else
                PhoneLinkCard(signIns: container.signIns)
                #endif
                VStack(alignment: .leading, spacing: 6) {
                    VStack(spacing: 0) {
                        #if os(macOS)
                        thisMac
                        #endif
                        ForEach(sharing.machines) { MachineRow(machine: $0, sharing: sharing, updates: updates, showStats: showStats) }
                    }
                    .cardSurface()
                    if sharing.isEnabled { setupNote }
                }
            }
            .animation(Motion.spring, value: sharing.machines.map(\.id))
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

    #if os(macOS)
    private var combineToggle: some View {
        Toggle(isOn: Binding(get: { sharing.isEnabled }, set: { isOn in
            // Without it no other device reaches this Mac.
            if !isOn { container.signIns.turnOff() }
            sharing.setEnabled(isOn)
        })) {
            Text("Combine Stats")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .disabled(updates.isRunning)
        .padding(.horizontal, 12)
        .padding(.vertical, PanelMetrics.controlRowPadding)
    }

    private var thisMac: some View {
        MachineRowLayout(symbol: "laptopcomputer", name: String(localized: "This Mac"), detail: "SlopUsage \(AppInfo.version)", phase: updates.thisMacPhase) {
            Menu {
                Button("Show Stats") { showStats(.thisMac) }
            } label: { MachineMenuLabel() }
                .machineMenu(for: String(localized: "This Mac"))
        }
    }
    #endif

    @ViewBuilder
    private var setupNote: some View {
        if !sharing.isConnected {
            #if os(macOS)
            SettingsNote(String(localized: "Tailscale isn’t connected on this Mac. Install it from tailscale.com and sign in."))
                .padding(.horizontal, 12)
            #endif
        } else if sharing.machines.contains(where: { $0.state == .notSetUp }) {
            note("To set up a machine, copy its command and run it there once. On a Mac, turn on Combine Stats in SlopUsage.")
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

/// Says which machines have an update, and updates them all.
private struct MachineUpdateCard: View {
    let updates: MachineUpdates

    var body: some View {
        if updates.isUpdating {
            let waitsForOthers = updates.isRunning && updates.includesThisMac
            DashboardBannerCard(
                symbol: "arrow.down.circle",
                title: Text("Updating SlopUsage…"),
                message: waitsForOthers
                    ? Text("SlopUsage restarts on this Mac when the others are done.")
                    : updates.isRunning ? Text("This can take a few minutes.") : Text("SlopUsage restarts on this Mac in a moment."),
                action: EmptyView()
            )
        } else if !names.isEmpty {
            DashboardBannerCard(
                symbol: "arrow.down.circle",
                title: Text("Update Available"),
                message: Text("A new version of SlopUsage is ready for \(names.formatted(.list(type: .and)))."),
                action: Button(names.count > 1 ? "Update All" : "Update") { Task { await updates.updateAll() } }
            )
        }
    }

    private var names: [String] {
        (updates.isThisMacOutdated ? [String(localized: "this Mac")] : []) + updates.outdated.map(\.name)
    }
}

private struct MachineRow: View {
    let machine: Machine
    let sharing: MachineSharing
    let updates: MachineUpdates
    let showStats: (StatsScope) -> Void
    @State private var hasCopied = false

    var body: some View {
        MachineRowLayout(symbol: machine.symbol, name: machine.name, detail: detail, phase: phase) {
            if updates.isOutdated(machine) {
                Button("Update") { Task { await updates.update(machine) } }
                    .disabled(updates.isRunning)
                    .accessibilityLabel("Update \(machine.name)")
            } else if [.notSetUp, .incompatible].contains(machine.state), let command = machine.installCommand {
                Button(hasCopied ? "Copied" : "Copy Command") {
                    Clipboard.copy(command)
                    hasCopied = true
                }
                .accessibilityLabel("Copy the Command for \(machine.name)")
            }
            if hasMenu {
                Menu { menuItems } label: { MachineMenuLabel() }
                    .machineMenu(for: machine.name)
            }
        }
    }

    /// A failure stops mattering once the machine is up to date or off.
    private var phase: MachineUpdates.Phase? {
        let phase = updates.phases[machine.id]
        return phase == .updating || updates.isOutdated(machine) ? phase : nil
    }

    private var isLeftOut: Bool { sharing.leftOut.contains(machine.id) }

    /// A Mac that isn't set up has nothing to do from here.
    private var hasMenu: Bool { machine.usage != nil || machine.installCommand != nil }

    private var detail: String {
        var parts = [machine.stateLabel]
        if [.ready, .counting, .incompatible].contains(machine.state) {
            parts.append(machine.version ?? String(localized: "0.11 or older"))
        }
        if isLeftOut { parts.append(String(localized: "Not in Stats")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var menuItems: some View {
        if machine.usage != nil {
            if !isLeftOut { Button("Show Stats") { showStats(.machine(machine.id)) } }
            Button(isLeftOut ? "Include in Stats" : "Leave Out of Stats") { sharing.setLeftOut(!isLeftOut, machine) }
        }
        if let install = machine.installCommand, let uninstall = machine.uninstallCommand {
            Divider()
            Button("Copy Setup Command") { Clipboard.copy(install) }
            if machine.state != .notSetUp { Button("Copy Uninstall Command") { Clipboard.copy(uninstall) } }
        }
        if machine.state == .offline, machine.usage != nil {
            Divider()
            Button("Remove", role: .destructive) { sharing.remove(machine) }
        }
    }
}

private struct MachineRowLayout<Controls: View>: View {
    let symbol: String
    let name: String
    let detail: String
    let phase: MachineUpdates.Phase?
    @ViewBuilder var controls: Controls

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.panel(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: PanelMetrics.scaled(20))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                    .lineLimit(1)
                status
                    .font(.panel(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if phase == .updating {
                MotionAwareProgressView(controlSize: .small)
            } else {
                controls
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, PanelMetrics.controlRowPadding)
    }

    @ViewBuilder
    private var status: some View {
        switch phase {
        case .updating: Text("Updating SlopUsage…").foregroundStyle(.secondary)
        case .failed(let message): Text(verbatim: message).foregroundStyle(Theme.notice)
        case nil: Text(verbatim: detail).foregroundStyle(.secondary)
        }
    }
}

private struct MachineMenuLabel: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.panel(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: PanelMetrics.scaled(20), height: PanelMetrics.scaled(20))
            .contentShape(Rectangle())
    }
}

private extension View {
    func machineMenu(for name: String) -> some View {
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Options for \(name)")
    }
}
