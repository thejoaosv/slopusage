import SwiftUI

struct AccountDetailView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LayoutStore.self) private var layout
    @Environment(PopoverState.self) private var popover
    @Environment(WidgetDataStore.self) private var dataStore
    let providerID: String
    @Binding var reorderLift: ReorderLift?
    let frameStore: ReorderFrameStore

    @State private var removalError: String?
    @State private var keyAccountID: String?
    @State private var checkedAccountID: String?
    @State private var removingMachine: AntigravityMachineEntry?

    var body: some View {
        if let provider = layout.provider(id: providerID) {
            let account = container.accounts.account(cardID: providerID)
            VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
                if provider.kind == .antigravity {
                    antigravityDetail(provider: provider, localAccount: account)
                } else if provider.isFromMac {
                    if let problem = dataStore.problem(for: providerID) { ProblemCard(message: problem) }
                    metricsCard
                    syncCard(for: provider)
                } else if let host = provider.hubHost {
                    metricsCard
                    enabledRow
                    infoRow(icon: CLIProxyHub.markID, String(localized: "Managed by \(host)"))
                } else {
                    let problem = dataStore.problem(for: providerID)
                    if provider.isEnabled, let problem {
                        ProblemCard(message: problem)
                    }
                    if provider.isEnabled, account?.authMethod == .oauth,
                       account?.kind != .vercel || (checkedAccountID == providerID && keyAccountID != providerID),
                       problem != nil || keyAccountID == providerID {
                        signInRow("Sign In Again…")
                    }
                    metricsCard
                    enabledRow
                    syncCard(for: provider)
                    if let domain = provider.domain {
                        infoRow(icon: provider.icon, String(localized: "Signed in at \(domain)"))
                    }
                    VStack(spacing: 0) {
                        if let account, let field = replacedField(account) {
                            ReplaceValueRow(field: field) { try await container.replaceKey($0, for: providerID) }
                        }
                        RemovalRow(
                            title: "Remove Account…",
                            question: String(localized: "Remove \(provider.fullName)?"),
                            confirmation: "Remove Account",
                            message: (account?.canShareSignIn ?? true) && container.signIns.isOn
                                ? "Its sign-in is deleted from all your devices that share sign-ins. You can add the account again at any time."
                                : "Its sign-in is deleted from this device. You can add the account again at any time.",
                            remove: removeAccount
                        )
                    }
                    .cardSurface()
                    if let removalError {
                        ErrorText(removalError)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: providerID) {
                let usesKey = await container.signsInWithKey(providerID)
                guard !Task.isCancelled else { return }
                keyAccountID = usesKey ? providerID : nil
                checkedAccountID = providerID
            }
            .confirmationDialog(
                removingMachine.map { String(localized: "Remove from \($0.name)?") } ?? "",
                isPresented: Binding(get: { removingMachine != nil }, set: { if !$0 { removingMachine = nil } }),
                titleVisibility: .visible
            ) {
                if let entry = removingMachine {
                    Button("Remove", role: .destructive) {
                        removingMachine = nil
                        Task {
                            let error = await container.removeAntigravity(from: entry, providerID: providerID)
                            removalError = error
                            if error == nil, layout.provider(id: providerID) == nil {
                                popover.customizeProviderID = nil
                            }
                        }
                    }
                }
            } message: {
                if let entry = removingMachine {
                    Text("Its Antigravity sign-in is deleted from \(entry.name). Other machines stay signed in.")
                }
            }
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private func antigravityDetail(provider: Provider, localAccount: Account?) -> some View {
        let hosts = container.antigravityHostEntries(for: providerID)
        let availableTargets = container.antigravityAvailableTargets(excluding: providerID)
        let expectedEmail = container.antigravityExpectedEmail(for: providerID)
        let problem = provider.isEnabled ? dataStore.problem(for: providerID) : nil

        if let problem { ProblemCard(message: problem) }
        if provider.isEnabled, problem != nil {
            if let failing = hosts.first(where: { $0.problem != nil }) ?? hosts.first {
                Button {
                    reauthAntigravity(on: failing, expectedEmail: expectedEmail)
                } label: {
                    Text("Sign In Again on \(failing.name)…")
                        .foregroundStyle(.tint)
                        .actionRowLabel()
                }
                .buttonStyle(.plain)
                .cardSurface()
            } else if localAccount != nil {
                signInRow("Sign In Again…")
            }
        }
        metricsCard
        if localAccount != nil { enabledRow }

        // Signed In On section: shows every machine holding a sign-in, priority roles, and 1-click fallback addition.
        VStack(alignment: .leading, spacing: 6) {
            Text("Signed In On")
                .font(.panel(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
            VStack(spacing: 0) {
                ForEach(hosts) { entry in
                    antigravityHostRow(entry, totalHosts: hosts.count, expectedEmail: expectedEmail)
                }
                if !availableTargets.isEmpty {
                    if !hosts.isEmpty { Divider().padding(.leading, 12) }
                    addAntigravityHostRow(targets: availableTargets, hasMainHost: hosts.contains { $0.role == .main }, expectedEmail: expectedEmail)
                }
            }
            .cardSurface()
            Text(antigravityPriorityNote(hosts: hosts))
                .font(.panel(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }

        let hostNames = hosts.map(\.name)
        VStack(spacing: 0) {
            RemovalRow(
                title: hostNames.count > 1 ? "Remove from All Machines…" : "Remove Account…",
                question: String(localized: "Remove \(provider.fullName)?"),
                confirmation: hostNames.count > 1 ? "Remove from All" : "Remove Account",
                message: hostNames.isEmpty
                    ? "Its sign-in is deleted from this Mac. You can add the account again at any time."
                    : "Its Antigravity sign-in is deleted from \(hostNames.formatted(.list(type: .and))). You can add the account again at any time."
            ) {
                Task {
                    let error = await container.removeAntigravityEverywhere(providerID: providerID)
                    if let error {
                        removalError = error
                    } else {
                        popover.customizeProviderID = nil
                    }
                }
            }
        }
        .cardSurface()
        if let removalError {
            ErrorText(removalError)
        }
    }

    private func antigravityHostRow(_ entry: AntigravityMachineEntry, totalHosts: Int, expectedEmail: String?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.symbol)
                .font(.panel(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: PanelMetrics.scaled(20))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: entry.name)
                        .lineLimit(1)
                    if totalHosts > 1 || entry.role == .main {
                        Text(verbatim: entry.role.badge)
                            .font(.panel(size: 10, weight: .semibold))
                            .foregroundStyle(entry.role == .main ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                entry.role == .main ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(Theme.controlFill),
                                in: Capsule()
                            )
                    }
                }
                Text(verbatim: antigravityHostSubtitle(entry))
                    .font(.panel(size: 11))
                    .foregroundStyle(entry.problem != nil || !entry.isOnline ? AnyShapeStyle(Theme.notice) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Sign In Again…") { reauthAntigravity(on: entry, expectedEmail: expectedEmail) }
                if totalHosts > 1 {
                    Divider()
                    Button("Remove from \(entry.name)…", role: .destructive) { removingMachine = entry }
                }
            } label: { MachineMenuLabel() }
                .machineMenu(for: entry.name)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, PanelMetrics.controlRowPadding)
    }

    @ViewBuilder
    private func addAntigravityHostRow(targets: [AntigravityTargetOption], hasMainHost: Bool, expectedEmail: String?) -> some View {
        if targets.count == 1, let only = targets.first {
            Button {
                popover.beginAntigravitySignIn(on: only.target, expectedEmail: expectedEmail)
            } label: {
                let label: LocalizedStringKey = only.isMain
                    ? "Sign In on \(only.name) (Main)…"
                    : (hasMainHost ? "Add Fallback on \(only.name)…" : "Sign In on \(only.name)…")
                Text(label)
                    .foregroundStyle(.tint)
                    .actionRowLabel()
            }
            .buttonStyle(.plain)
        } else {
            Menu {
                ForEach(targets) { option in
                    Button {
                        popover.beginAntigravitySignIn(on: option.target, expectedEmail: expectedEmail)
                    } label: {
                        Text(option.isMain ? "\(option.name) (Main)" : option.name)
                    }
                }
            } label: {
                HStack {
                    Text(hasMainHost ? "Add Fallback on Another Machine…" : "Sign In on Another Machine…")
                        .foregroundStyle(.tint)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.panel(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, PanelMetrics.controlRowPadding)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        }
    }

    private func antigravityHostSubtitle(_ entry: AntigravityMachineEntry) -> String {
        if let problem = entry.problem { return problem }
        if !entry.isOnline { return String(localized: "Offline") }
        switch entry.role {
        case .main: return String(localized: "Checks limits first for all devices")
        case .primary: return String(localized: "Checks limits directly")
        case .fallback: return String(localized: "Fallback when primary is offline")
        }
    }

    private func antigravityPriorityNote(hosts: [AntigravityMachineEntry]) -> String {
        let names = hosts.map(\.name)
        switch names.count {
        case 0:
            return String(localized: "Antigravity keeps its sign-in on each machine.")
        case 1:
            return String(localized: "Antigravity keeps its sign-in on each machine. Sign in on another machine to add a fallback when \(names[0]) is offline.")
        default:
            return String(localized: "Antigravity keeps its sign-in on each machine. SlopUsage checks \(names[0]) first, then \(names.dropFirst().formatted(.list(type: .and))) if offline.")
        }
    }

    private func reauthAntigravity(on entry: AntigravityMachineEntry, expectedEmail: String?) {
        switch entry.target {
        case .thisMac:
            popover.signingInAgainProviderID = providerID
            popover.antigravityExpectedEmail = expectedEmail
            popover.isAddingAccount = true
        case .remote(let host, let name):
            guard let remoteID = entry.remoteAccountID else { return }
            popover.beginRemoteAntigravityReauth(host: host, name: name, accountID: remoteID, expectedEmail: expectedEmail)
        }
    }

    private func syncCard(for provider: Provider) -> some View {
        let summary = container.accountSyncSummary(for: provider)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Sign-In")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(verbatim: summary.signInLocation)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, PanelMetrics.controlRowPadding)

            if let checkedBy = summary.checkedBy {
                Divider().padding(.leading, 12)
                HStack(spacing: 8) {
                    Text("Checked By")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(verbatim: checkedBy)
                        .foregroundStyle(summary.isMainOffline ? AnyShapeStyle(Theme.notice) : AnyShapeStyle(.primary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, PanelMetrics.controlRowPadding)
            }
        }
        .cardSurface()
    }

    private var enabledRow: some View {
        HStack(spacing: 10) {
            Text("Enabled")
            Spacer(minLength: 8)
            Toggle("Enabled", isOn: Binding(
                get: { layout.provider(id: providerID)?.isEnabled ?? true },
                set: { enabled in
                    guard let account = container.accounts.account(cardID: providerID) else { return }
                    container.accounts.setEnabled(enabled, for: account.id)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, PanelMetrics.controlRowPadding)
        .cardSurface()
    }

    @ViewBuilder
    private var metricsCard: some View {
        let metrics = layout.orderedSupportedMetrics(for: providerID)
        if !metrics.isEmpty {
            VStack(spacing: 0) {
                ForEach(metrics, id: \.id) { metric in
                    metricRow(metric)
                }
            }
            .cardSurface()
        }
    }

    private func metricRow(_ metric: WidgetDescriptor) -> some View {
        AccountMetricRow(
            title: metric.title,
            isShown: Binding(
                get: { layout.isMetricShown(metric.id) },
                set: { layout.setMetric(metric.id, shown: $0) }
            ),
            grip: { ReorderGrip().highPriorityGesture(metricDragGesture(for: metric)) }
        )
        .opacity(reorderLift?.id == metric.id ? 0 : 1)
        .reorderFrame(id: metric.id)
    }

    private func metricDragGesture(for metric: WidgetDescriptor) -> some Gesture {
        reorderDragGesture(
            id: metric.id,
            frameStore: frameStore,
            lift: $reorderLift,
            preview: {
                AccountMetricRow(
                    title: metric.title,
                    isShown: .constant(layout.isMetricShown(metric.id))
                ) { ReorderGrip() }
                    .liftedRowSurface()
            },
            orderedIDs: { layout.orderedSupportedMetrics(for: providerID).map(\.id) },
            reorder: { layout.reorderMetric(dragged: metric.id, target: $0, in: providerID) }
        )
    }

    private func replacedField(_ account: Account) -> String? {
        switch account.authMethod {
        case .apiKey: String(localized: "API Key")
        case .organizationToken: String(localized: "Token")
        case .oauth where keyAccountID == account.cardID: String(localized: "API Key")
        case .oauth: nil
        }
    }

    /// Where the account lives: a hub's login is added, signed in, and removed on the hub, so its page
    /// offers none of that here, and a Copilot enterprise account names the GHE.com domain it signs in at.
    private func infoRow(icon: String, _ text: String) -> some View {
        HStack(spacing: 8) {
            ProviderIcon(id: icon, side: 16, inset: 0)
            Text(text)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, PanelMetrics.controlRowPadding)
        .cardSurface()
    }

    private func signInRow(_ title: LocalizedStringKey) -> some View {
        Button {
            popover.signingInAgainProviderID = providerID
            popover.isAddingAccount = true
        } label: {
            Text(title)
                .foregroundStyle(.tint)
                .actionRowLabel()
        }
        .buttonStyle(.plain)
        .cardSurface()
    }

    private func removeAccount() {
        guard let account = container.accounts.account(cardID: providerID) else { return }
        do {
            try container.accounts.remove(account.id)
            popover.customizeProviderID = nil
        } catch {
            removalError = error.localizedDescription
        }
    }
}

/// Why an account or a hub needs the user, at the top of its page.
struct ProblemCard: View {
    let message: String

    var body: some View {
        Label {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.notice)
        }
        .font(.panel(size: 13))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .cardSurface()
    }
}

struct AccountMetricRow<Grip: View>: View {
    let title: String
    @Binding var isShown: Bool
    @ViewBuilder var grip: Grip

    var body: some View {
        HStack(spacing: 10) {
            grip
            Text(title)
            Spacer(minLength: 8)
            Toggle(title, isOn: $isShown)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, PanelMetrics.controlRowPadding)
    }
}
