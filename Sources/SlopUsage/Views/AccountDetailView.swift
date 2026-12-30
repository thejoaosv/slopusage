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

    var body: some View {
        if let provider = layout.provider(id: providerID) {
            VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
                if provider.isRemoteAntigravity {
                    let problem = dataStore.problem(for: providerID)
                    if let problem { ProblemCard(message: problem) }
                    if problem != nil { signInRow("Sign In Again…") }
                    metricsCard
                    infoRow(
                        icon: provider.icon,
                        String(localized: "Signed in on \(provider.remoteMachineNames.formatted(.list(type: .and)))")
                    )
                    VStack(spacing: 0) {
                        RemovalRow(
                            title: "Remove Account…",
                            question: String(localized: "Remove \(provider.fullName)?"),
                            confirmation: "Remove Account",
                            message: "Its Antigravity sign-in is deleted from \(provider.remoteMachineNames.formatted(.list(type: .and))). You can add the account again at any time."
                        ) {
                            Task {
                                let failed = await container.remoteAntigravity.remove(recordID: providerID)
                                if failed.isEmpty {
                                    popover.customizeProviderID = nil
                                } else {
                                    removalError = String(localized: "Couldn’t remove the sign-in from \(failed.formatted(.list(type: .and))). Try again when it’s online.")
                                }
                            }
                        }
                    }
                    .cardSurface()
                    if let removalError {
                        ErrorText(removalError)
                    }
                } else if provider.isFromMac {
                    if let problem = dataStore.problem(for: providerID) { ProblemCard(message: problem) }
                    metricsCard
                    infoRow(icon: provider.icon, String(localized: "Signed in on your Mac"))
                } else if let host = provider.hubHost {
                    metricsCard
                    enabledRow
                    infoRow(icon: CLIProxyHub.markID, String(localized: "Managed by \(host)"))
                } else {
                    let problem = dataStore.problem(for: providerID)
                    if provider.isEnabled, let problem {
                        ProblemCard(message: problem)
                    }
                    let account = container.accounts.account(cardID: providerID)
                    if provider.isEnabled, account?.authMethod == .oauth,
                       account?.kind != .vercel || (checkedAccountID == providerID && keyAccountID != providerID),
                       problem != nil || keyAccountID == providerID {
                        signInRow("Sign In Again…")
                    }
                    metricsCard
                    enabledRow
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
        } else {
            EmptyView()
        }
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
