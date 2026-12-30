import SwiftUI

/// The iPhone's Machines: itself, the user's computers, and how it is connected to them.
struct MachinesPage: View {
    @Environment(AppContainer.self) private var container
    @Environment(PopoverState.self) private var popover
    @Environment(PhoneLink.self) private var link
    @State private var isConfirming = false

    private var sharing: MachineSharing { container.stats.sharing }
    private var updates: MachineUpdates { container.machineUpdates }
    private var signIns: SignInSharing { container.signIns }

    var body: some View {
        Group {
            if link.host == nil { unlinked } else { machines }
        }
        .navigationTitle("Machines")
        .task(id: sharing.isEnabled) {
            while !Task.isCancelled {
                sharing.refresh()
                await updates.check()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private var unlinked: some View {
        ContentUnavailableView {
            Label("Connect Your Mac", systemImage: "laptopcomputer.and.iphone")
        } description: {
            Text("Share your accounts and the stats of all your computers with this iPhone, over Tailscale.")
        } actions: {
            Button("Connect") { popover.isConnecting = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .frame(maxHeight: .infinity)
        .background(Theme.panelBody)
    }

    private var machines: some View {
        Form {
            update
            Section {
                Group {
                    MachineRowLayout(symbol: "iphone", name: String(localized: "This iPhone"), detail: detail, phase: nil) { EmptyView() }
                    ForEach(sharing.machines) { MachineRow(machine: $0, sharing: sharing, updates: updates, showStats: showStats) }
                }
                .listRowInsets(EdgeInsets())
            } footer: {
                Text("Your accounts, sign-ins and stats are shared between these, encrypted over Tailscale. Limits work with your computers off.")
            }
            if container.offersMainMachine {
                Section { MainMachinePicker() } footer: { MainMachineNote() }
            }
            Section {
                Button("Disconnect…", role: .destructive) { isConfirming = true }
                    .confirmationDialog("Disconnect This iPhone?", isPresented: $isConfirming, titleVisibility: .visible) {
                        Button("Disconnect", role: .destructive) { link.disconnect(from: sharing.machines.compactMap(\.host)) }
                    } message: {
                        Text("Accounts you signed in to on another device will be removed from this iPhone.")
                    }
            }
        }
        .contentMargins(.top, 8, for: .scrollContent)
    }

    @ViewBuilder
    private var update: some View {
        if updates.isUpdating {
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Updating SlopUsage…")
                }
            }
        } else if !updates.outdated.isEmpty {
            Section {
                Button(updates.outdated.count > 1 ? "Update All" : "Update") { Task { await updates.updateAll() } }
            } footer: {
                Text("A new version of SlopUsage is ready for \(updates.outdated.map(\.name).formatted(.list(type: .and))).")
            }
        }
    }

    private var detail: String {
        if signIns.state == .waiting { return String(localized: "Approve this iPhone in Settings → Machines on \(link.name)") }
        if let problem = link.problem ?? signIns.problem { return problem }
        guard let fetchedAt = link.fetchedAt else { return String(localized: "Connected") }
        return String(localized: "Connected") + " · " + String(localized: "Updated \(fetchedAt.formatted(.relative(presentation: .named)))")
    }

    private func showStats(_ scope: StatsScope) {
        container.stats.scope = scope
        popover.showDashboard(on: .stats)
    }
}
