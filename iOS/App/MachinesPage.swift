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
                if signIns.main != nil, container.mainLimits.isAnswering != true {
                    container.mainLimits.clearUnreachableCache()
                    _ = await container.mainLimits.latestLimits(forced: false)
                }
                if link.state == .unreachable {
                    link.clearThrottle()
                    await link.refresh(forced: false)
                }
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
        .background { Theme.appBackground }
    }

    private var machines: some View {
        Form {
            update
            if container.offersMainMachine {
                Section { MainMachinePicker() } footer: { MainMachineNote() }
            }
            Section {
                Group {
                    MachineRowLayout(symbol: "iphone", name: String(localized: "This iPhone"), detail: detail, phase: nil) { EmptyView() }
                    ForEach(sharing.machines) { machine in
                        MachineRow(
                            machine: machine,
                            sharing: sharing,
                            updates: updates,
                            isMain: machine.host != nil && machine.host == signIns.main?.host,
                            canChooseMain: container.offersMainMachine && machine.version != nil && machine.host != nil,
                            onToggleMain: { toggleMain(for: machine) },
                            onAddAntigravity: machine.state == .ready && machine.version != nil && signIns.isOn
                                ? machine.host.map { host in { popover.beginAntigravitySignIn(on: .remote(host: host, name: machine.name)) } }
                                : nil,
                            showStats: showStats
                        )
                    }
                }
                .listRowInsets(EdgeInsets())
            } header: {
                Text("Your Devices")
            } footer: {
                Text("Syncs your accounts, sign-ins, and stats across your machines and iPhone over Tailscale. Limits still work when your computers are off.")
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
        .scrollContentBackground(.hidden)
        .background { Theme.appBackground }
        .contentMargins(.top, 8, for: .scrollContent)
    }

    private func toggleMain(for machine: Machine) {
        guard let host = machine.host else { return }
        let target: MainMachine? = host == signIns.main?.host ? nil : MainMachine(host: host, name: machine.name, os: machine.os)
        Task {
            guard await signIns.choose(target) else { return }
            await container.refreshNow()
        }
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
