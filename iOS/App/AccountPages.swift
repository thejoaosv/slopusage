import SwiftUI

/// The iPhone's accounts, and the hubs they come from. A long press picks an account up to move it.
struct AccountListPage: View {
    @Environment(AppContainer.self) private var container
    @Environment(LayoutStore.self) private var layout
    @Environment(PopoverState.self) private var popover

    var body: some View {
        let providers = layout.orderedProviders().filter { $0.hubHost == nil }
        let hubs = container.accounts.hubs
        List {
            Section {
                ForEach(providers) { provider in
                    NavigationLink(value: SettingsSheet.Page.account(provider.id)) { AccountRow(provider: provider) }
                }
                .onMove { move(providers, from: $0, to: $1) }
            }
            if !hubs.isEmpty {
                Section("CLIProxyAPI") {
                    ForEach(hubs) { hub in
                        NavigationLink(value: SettingsSheet.Page.hub(hub.id)) { hubRow(hub) }
                    }
                }
            }
        }
        .overlay {
            if providers.isEmpty, hubs.isEmpty {
                ContentUnavailableView {
                    Label("No Accounts", systemImage: "person.crop.circle")
                } actions: {
                    Button("Add Account") { popover.isAddingAccount = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .contentMargins(.top, 8, for: .scrollContent)
        .navigationTitle("Accounts")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add New Account", systemImage: "plus") { popover.isAddingAccount = true }
            }
        }
        .task { await container.hubs.syncDue(maxAge: 60) }
    }

    private func hubRow(_ hub: CLIProxyHub) -> some View {
        HStack(spacing: 12) {
            ProviderIcon(id: CLIProxyHub.markID, side: 18, inset: 0.04)
            Text(hub.host)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if case .failed(let message) = container.hubs.status(of: hub.id) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.notice)
                    .accessibilityLabel(message)
            }
            Text(container.accounts.accounts(onHub: hub.id).count, format: .number)
                .foregroundStyle(.secondary)
        }
    }

    /// Accounts of one provider stay together, so one dragged among another's takes its siblings along.
    private func move(_ providers: [Provider], from: IndexSet, to: Int) {
        guard let from = from.first else { return }
        let target = to > from ? to - 1 : to
        guard target != from, providers.indices.contains(target) else { return }
        let (dragged, over) = (providers[from], providers[target])
        if dragged.kind == over.kind {
            layout.reorderProvider(dragged: dragged.id, target: over.id)
        } else {
            layout.reorderFamily(dragged: dragged.kind.rawValue, target: over.kind.rawValue)
        }
    }
}

private struct AccountRow: View {
    let provider: Provider
    @Environment(WidgetDataStore.self) private var dataStore

    var body: some View {
        HStack(spacing: 12) {
            ProviderIcon(id: provider.icon, side: 18, inset: 0.04)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(provider.displayName)
                if let label = provider.labelBesideName {
                    Text(label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accountNameStyle(of: provider)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if !provider.isEnabled {
                Text("Disabled").foregroundStyle(.secondary)
            } else if let problem = dataStore.problem(for: provider.id) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.notice)
                    .accessibilityLabel(problem)
            }
        }
    }
}

/// One account: its name, the limits it shows and their order, and its sign-in.
struct AccountPage: View {
    let providerID: String
    @Environment(AppContainer.self) private var container
    @Environment(LayoutStore.self) private var layout
    @Environment(PopoverState.self) private var popover
    @Environment(WidgetDataStore.self) private var dataStore
    @State private var name = ""
    @State private var usesKey: Bool?
    @State private var removalError: String?

    var body: some View {
        if let provider = layout.provider(id: providerID) {
            // Nil for an account only the Mac signs in to.
            let account = container.accounts.account(cardID: providerID)
            Form {
                problem(of: provider, account)
                Section {
                    LabeledContent("Name") {
                        if let account {
                            TextField("Name", text: $name)
                                .multilineTextAlignment(.trailing)
                                .submitLabel(.done)
                                .concealingAccountName(of: provider)
                                .onSubmit { rename(account) }
                                .onDisappear { rename(account) }
                        } else {
                            Text(provider.labelBesideName ?? provider.displayName)
                                .accountNameStyle(of: provider)
                        }
                    }
                    if let account {
                        Toggle("Enabled", isOn: Binding(
                            get: { layout.provider(id: providerID)?.isEnabled ?? true },
                            set: { container.accounts.setEnabled($0, for: account.id) }
                        ))
                    }
                } footer: {
                    origin(of: provider)
                }
                limits
                if let account, provider.hubHost == nil {
                    signIn(to: account, provider)
                } else if provider.isRemoteAntigravity {
                    remoteAntigravityRemoval(of: provider)
                }
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle(provider.displayName)
            .task(id: providerID) {
                name = account.map { $0.kind.accountName($0.label) } ?? ""
                usesKey = await container.signsInWithKey(providerID)
            }
        }
    }

    @ViewBuilder
    private func problem(of provider: Provider, _ account: Account?) -> some View {
        let problem = provider.isEnabled ? dataStore.problem(for: providerID) : nil
        // Vercel signs in both ways, so wait until it is known which one this account uses.
        let canSignIn = provider.isEnabled && provider.hubHost == nil && (
            (account?.authMethod == .oauth && (account?.kind != .vercel || usesKey == false) && (problem != nil || usesKey == true))
            || (provider.isRemoteAntigravity && problem != nil)
        )
        if problem != nil || canSignIn {
            Section {
                if let problem {
                    Label { Text(problem) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.notice) }
                }
                if canSignIn {
                    Button("Sign In Again…") {
                        popover.signingInAgainProviderID = providerID
                        popover.isAddingAccount = true
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var limits: some View {
        let metrics = layout.orderedSupportedMetrics(for: providerID)
        if !metrics.isEmpty {
            Section("Show in All Usage") {
                ForEach(metrics, id: \.id) { metric in
                    Toggle(metric.title, isOn: Binding(
                        get: { layout.isMetricShown(metric.id) },
                        set: { layout.setMetric(metric.id, shown: $0) }
                    ))
                }
                .onMove { from, to in
                    guard let from = from.first else { return }
                    let target = to > from ? to - 1 : to
                    guard metrics.indices.contains(target) else { return }
                    layout.reorderMetric(dragged: metrics[from].id, target: metrics[target].id, in: providerID)
                }
            }
        }
    }

    @ViewBuilder
    private func origin(of provider: Provider) -> some View {
        if provider.isRemoteAntigravity {
            Text("Signed in on \(provider.remoteMachineNames.formatted(.list(type: .and)))")
        } else if provider.isFromMac {
            Text("Signed in on your Mac")
        } else if let host = provider.hubHost {
            Text("Managed by \(host)")
        } else if let domain = provider.domain {
            Text("Signed in at \(domain)")
        }
    }

    private func remoteAntigravityRemoval(of provider: Provider) -> some View {
        Section {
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
        } footer: {
            if let removalError { ErrorText(removalError) }
        }
        .listRowInsets(EdgeInsets())
    }

    private func signIn(to account: Account, _ provider: Provider) -> some View {
        Section {
            if let field = replacedField(account) {
                ReplaceValueRow(field: field) { try await container.replaceKey($0, for: providerID) }
            }
            RemovalRow(
                title: "Remove Account…",
                question: String(localized: "Remove \(provider.fullName)?"),
                confirmation: "Remove Account",
                message: account.canShareSignIn && container.signIns.isOn
                    ? "Its sign-in is deleted from all your devices that share sign-ins. You can add the account again at any time."
                    : "Its sign-in is deleted from this device. You can add the account again at any time."
            ) {
                do {
                    try container.accounts.remove(account.id)
                    popover.customizeProviderID = nil
                } catch {
                    removalError = error.localizedDescription
                }
            }
        } footer: {
            if let removalError { ErrorText(removalError) }
        }
        .listRowInsets(EdgeInsets())
    }

    private func replacedField(_ account: Account) -> String? {
        switch account.authMethod {
        case .apiKey: String(localized: "API Key")
        case .organizationToken: String(localized: "Token")
        case .oauth: usesKey == true ? String(localized: "API Key") : nil
        }
    }

    private func rename(_ account: Account) {
        let label = name.trimmed
        guard let current = container.accounts.account(cardID: providerID), !label.isEmpty, current.kind.accountName(current.label) != label else { return }
        container.accounts.rename(account.id, to: label)
    }
}

/// A CLIProxyAPI hub: the accounts it mirrors, and its own address, key and removal.
struct HubPage: View {
    let hubID: UUID
    @Environment(AppContainer.self) private var container
    @Environment(LayoutStore.self) private var layout
    @Environment(PopoverState.self) private var popover
    @State private var removalError: String?

    var body: some View {
        if let hub = container.accounts.hubs.first(where: { $0.id == hubID }) {
            let status = container.hubs.status(of: hubID)
            let unsupported = if case .synced(let unsupported) = status { unsupported } else { 0 }
            let mirrored = Set(container.accounts.accounts(onHub: hubID).map(\.cardID))
            Form {
                if case .failed(let message) = status {
                    Section {
                        Label { Text(message) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.notice) }
                    }
                }
                Section {
                    ForEach(layout.orderedProviders().filter { mirrored.contains($0.id) }) { provider in
                        Button { popover.customizeProviderID = provider.id } label: {
                            AccountRow(provider: provider).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    if unsupported > 0 { Text("^[\(unsupported) login](inflect: true) SlopUsage doesn’t support yet") }
                }
                Section {
                    ReplaceValueRow(field: String(localized: "Address"), current: hub.url.absoluteString) {
                        try await container.hubs.changeAddress(to: $0, for: hubID)
                    }
                    ReplaceValueRow(field: String(localized: "Management Key")) { try await container.replaceHubKey($0, for: hubID) }
                    RemovalRow(
                        title: "Remove Hub…",
                        question: String(localized: "Remove the Hub at \(hub.host)?"),
                        confirmation: "Remove Hub and ^[\(mirrored.count) Account](inflect: true)",
                        message: "Its ^[\(mirrored.count) account](inflect: true) and its management key are deleted from this device. Nothing changes on the hub."
                    ) {
                        do {
                            try container.hubs.remove(hubID)
                            popover.customizeHubID = nil
                        } catch {
                            removalError = error.localizedDescription
                        }
                    }
                } footer: {
                    if let removalError { ErrorText(removalError) }
                }
                .listRowInsets(EdgeInsets())
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle(hub.host)
        }
    }
}
