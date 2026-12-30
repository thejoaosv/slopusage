import SwiftUI

/// Says which machines have an update, and updates them all.
struct MachineUpdateCard: View {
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

struct MachineRow: View {
    let machine: Machine
    let sharing: MachineSharing
    let updates: MachineUpdates
    var isMain = false
    var canChooseMain = false
    var antigravityCount = 0
    var onToggleMain: (() -> Void)? = nil
    var onAddAntigravity: (() -> Void)? = nil
    let showStats: (StatsScope) -> Void
    @State private var hasCopied = false

    var body: some View {
        MachineRowLayout(
            symbol: machine.symbol,
            name: machine.name,
            badge: isMain ? String(localized: "Main") : nil,
            detail: detail,
            phase: phase
        ) {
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
    private var hasMenu: Bool {
        machine.usage != nil || machine.installCommand != nil || (canChooseMain && onToggleMain != nil) || onAddAntigravity != nil
    }

    private var detail: String {
        var parts = [machine.stateLabel]
        if [.ready, .counting, .incompatible].contains(machine.state) {
            parts.append(machine.version ?? String(localized: "0.11 or older"))
        }
        if antigravityCount > 0 {
            parts.append(String(localized: "^[\(antigravityCount) Antigravity](inflect: true)"))
        }
        if isLeftOut { parts.append(String(localized: "Not in Stats")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var menuItems: some View {
        if canChooseMain, let onToggleMain {
            Button(isMain ? "Stop Being Main Machine" : "Set as Main Machine") { onToggleMain() }
        }
        if let onAddAntigravity {
            Button("Add Antigravity Sign-In…") { onAddAntigravity() }
        }
        if (canChooseMain && onToggleMain != nil) || onAddAntigravity != nil, machine.usage != nil {
            Divider()
        }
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

struct MachineRowLayout<Controls: View>: View {
    let symbol: String
    let name: String
    var badge: String? = nil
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
                HStack(spacing: 6) {
                    Text(verbatim: name)
                        .lineLimit(1)
                    if let badge {
                        Text(verbatim: badge)
                            .font(.panel(size: 10, weight: .semibold))
                            .foregroundStyle(.tint)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.tint.opacity(0.14), in: Capsule())
                    }
                }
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
        .padding(.horizontal, PanelMetrics.margin)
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

struct MachineMenuLabel: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.panel(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: PanelMetrics.scaled(20), height: PanelMetrics.scaled(20))
            .contentShape(Rectangle())
    }
}

extension View {
    func machineMenu(for name: String) -> some View {
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Options for \(name)")
    }
}
