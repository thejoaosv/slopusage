import Foundation
import Observation

@MainActor
@Observable
final class AppContainer {
    typealias RuntimeFactory = @MainActor ([Account], [ProviderRuntime]) -> [ProviderRuntime]

    let accounts: AccountStore
    let layout: LayoutStore
    let dataStore: WidgetDataStore
    let stats: StatsStore
    let machineUpdates: MachineUpdates
    let renaming: AccountRenameStore
    let popover = PopoverState()
    let hideFromScreenShare: HideFromScreenShareSetting
    let hubs: CLIProxyHubSync
    let signIns: SignInSharing
    private(set) var isRefreshingNow = false
    @ObservationIgnored private(set) var isReadingAccounts = false
    @ObservationIgnored private let makeRuntimes: RuntimeFactory
    @ObservationIgnored let identities = AccountIdentities()
    /// Runs as the accounts are read, with whether the user asked. An iPhone asks its Mac here.
    @ObservationIgnored var willRefresh: (_ forced: Bool) async -> Void = { _ in }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let claudeSessions: ClaudeSessions
    @ObservationIgnored private let quotaNotifications: QuotaNotificationEvaluator
    #if SLOPUSAGE_DEVELOPMENT
    @ObservationIgnored var demo: DemoSession?
    #endif

    init(
        accounts: AccountStore = AccountStore(),
        defaults: UserDefaults = .standard,
        http: any HTTPClient = URLSessionHTTPClient(),
        sharing: MachineSharing? = nil,
        signIns: SignInSharing? = nil,
        runtimeFactory: RuntimeFactory? = nil,
        moreRuntimes: @escaping @MainActor ([any ProviderRuntime]) -> [any ProviderRuntime] = { _ in [] }
    ) {
        self.accounts = accounts
        self.defaults = defaults
        #if os(macOS)
        self.quotaNotifications = QuotaNotificationEvaluator()
        #else
        self.quotaNotifications = QuotaNotificationEvaluator(saved: defaults)
        #endif
        self.hideFromScreenShare = HideFromScreenShareSetting(defaults: defaults)
        let claudeSessions = ClaudeSessions(defaults: defaults)
        self.claudeSessions = claudeSessions
        let hubGate = CLIProxyHubGate()
        let hubs = CLIProxyHubSync(accounts: accounts, client: CLIProxyHubClient(http: http, gate: hubGate))
        self.hubs = hubs
        let stats = StatsStore(defaults: defaults, http: http, sharing: sharing)
        self.stats = stats
        self.machineUpdates = MachineUpdates(sharing: stats.sharing) {
            guard let response = try? await http.get(ReleaseVersion.latestURL), response.isSuccess else { return nil }
            return ReleaseVersion.parse(response.body)
        }
        let signIns = signIns ?? SignInSharing(accounts: accounts, shelf: stats.sharing.shelf, defaults: defaults, network: {
            let status = await Task.detached { Tailscale.status() }.value
            let others = status?.peers.filter(\.isOnline) ?? []
            return SignInSharing.Network(own: status?.own?.host, others: others.map(\.host), trusted: others.filter { $0.isTagged != true }.map(\.host))
        })
        self.signIns = signIns
        let ownRuntimes: RuntimeFactory = runtimeFactory ?? { currentAccounts, existing in
            ProviderCatalog.make(
                accounts: currentAccounts, vault: accounts.credentialVault, hubKeys: accounts.hubKeys, http: http, hubGate: hubGate,
                hubLoginMissing: { await hubs.relist($0) },
                claudeSessions: claudeSessions,
                signIns: signIns,
                onHistoryRead: { [weak stats] kind, accountID, history in
                    stats?.recordProviderHistory(providerKind: kind, accountID: accountID, history: history)
                },
                reusing: existing.compactMap { $0 as? AccountProviderRuntime }
            )
        }
        let makeRuntimes: RuntimeFactory = { ownRuntimes($0, $1) + moreRuntimes($1) }
        self.makeRuntimes = makeRuntimes
        let providers = makeRuntimes(accounts.accounts, [])
        let registry = WidgetRegistry.from(providers)
        let layout = LayoutStore(registry: registry, defaults: defaults)
        let dataStore = WidgetDataStore(registry: registry, providers: providers, defaults: defaults)
        self.layout = layout
        self.dataStore = dataStore
        self.renaming = AccountRenameStore(accounts: accounts)
        accounts.didChange = { [weak self] in self?.syncAccounts() }
        stats.sharing.limits = { [weak self] in self?.sharedLimits(refreshing: $0) }
        stats.sharing.join = { [weak signIns] in signIns?.answerJoin($0, from: $1) }
        signIns.didAdopt = { [weak dataStore] id in
            guard let dataStore, dataStore.problem(for: id) != nil else { return }
            Task { await dataStore.refresh(providerID: id, force: true) }
        }
        signIns.didAsk = { request in
            Task {
                _ = await AppNotifications.shared.post(
                    idPrefix: "join", title: String(localized: "Share your sign-ins with \(request.machine)?"), subtitle: "",
                    body: String(localized: "Open Settings → Machines in SlopUsage to approve it.")
                )
            }
        }
    }

    deinit {
        refreshTask?.cancel()
    }

    func resetClaim(for providerID: String) -> ResetClaimService? {
        guard let runtime = dataStore.providersByID[providerID] else { return nil }
        var expiries: [Date] = []
        if case .values(_, _, let dates)? = dataStore.snapshots[providerID]?.line(label: MetricLine.resetsLabel) {
            expiries = dates
        }
        let rereadsResets = runtime.provider.kind == .zai
        return runtime.resetClaimService(expiries: expiries) { [dataStore] in
            await dataStore.refresh(providerID: providerID, force: true, rereadHourly: rereadsResets)
        }
    }

    /// OpenCode and Vercel support both sign-in methods. Only a saved API key can be replaced in place.
    func signsInWithKey(_ providerID: String) async -> Bool {
        guard let runtime = dataStore.providersByID[providerID] as? AccountProviderRuntime,
              [.opencodeGo, .vercel].contains(runtime.account.kind), runtime.account.hub == nil,
              case .apiKey? = try? await runtime.loadCredential() else { return false }
        return true
    }

    /// Saves a pasted key only once the account's usage read accepts it and the account is still added,
    /// so a refused key never replaces one that works and a removed account's key never comes back.
    func replaceKey(_ key: String, for providerID: String) async throws {
        try await replaceCredential(.apiKey(key.trimmed), for: providerID)
    }

    /// Keeps the account, its name and its place: only the sign-in changes, once its usage read works.
    func replaceCredential(_ credential: AccountCredential, for providerID: String) async throws {
        guard let runtime = dataStore.providersByID[providerID] as? AccountProviderRuntime else { return }
        let account = runtime.account
        if account.kind == .vercel, case .oauth = credential {
            let saved = try VercelLogin.savedTeam(in: accounts.credential(for: account.id))
            guard try VercelLogin.savedTeam(in: credential) == saved else {
                throw ProviderError.unavailable("That's a different account. Sign in to this one, or use Add New Account.")
            }
        }
        if let signedIn = credential.signInIdentity,
           let savedIdentity = try? accounts.credential(for: account.id)?.signInIdentity, savedIdentity != signedIn {
            throw ProviderError.unavailable("That's a different account. Sign in to this one, or use Add New Account.")
        }
        try accounts.checkForDuplicate(credential, kind: account.kind, organization: account.organization, excluding: account.id)
        // The new sign-in reads into its own runtime and vault: the previous sign-in's history and plan
        // can't be reused, and a refused token can't fall back on the stored one.
        let provisional = InMemoryCredentialVault()
        try provisional.save(credential, for: account.id)
        let replacement = AccountProviderRuntime(account: account, vault: provisional, http: runtime.http, claudeSessions: claudeSessions)
        replacement.antigravityUsage = runtime.antigravityUsage
        replacement.isCheckingNewSignIn = true
        let snapshot: ProviderSnapshot
        do {
            snapshot = try await replacement.readSnapshot(using: credential)
        } catch ProviderError.keyRejected(let message) {
            throw ProviderError.unavailable(message)
        }
        try Task.checkCancellation()
        await runtime.stopRenewals()
        do {
            try Task.checkCancellation()
            guard let current = dataStore.providersByID[providerID] else { return }
            guard current === runtime else {
                throw ProviderError.unavailable("This account’s sign-in changed while SlopUsage was checking it. Try again.")
            }
            // A read can renew the sign-in, so what's saved is what the read ended on.
            try accounts.replaceCredential(provisional.load(account.id) ?? credential, for: account.id)
            identities.forget(account.id)
            replacement.adopt(accounts.credentialVault)
            replacement.account = runtime.account // The account may have been renamed during the read.
            replacement.onHistoryRead = { [weak stats] kind, accountID, history in
                stats?.recordProviderHistory(providerKind: kind, accountID: accountID, history: history)
            }
            replacement.signIns = signIns
            dataStore.replaceProvider(replacement, snapshot: snapshot)
            Task { await signIns.sync() }
        } catch {
            runtime.resumeRenewals()
            throw error
        }
    }

    /// Once the new sign-in reads usage, the sign-in sheet closes and the panel shows the Default Tab.
    func signInAgain(_ credential: AccountCredential, for providerID: String) async throws {
        try await replaceCredential(credential, for: providerID)
        popover.showDashboard(on: .preferred(in: defaults))
    }

    /// Saves a hub's new management key once the hub accepts it, then refreshes the hub's accounts.
    func replaceHubKey(_ key: String, for hubID: UUID) async throws {
        try await hubs.replaceKey(key, for: hubID)
        await dataStore.refresh(providerIDs: accounts.accounts(onHub: hubID).map(\.cardID), force: true)
    }

    /// The Refresh button: every hub's login list is read first, so a login turned off on its hub is gone
    /// before the usage read instead of failing in it. A press while one runs does nothing.
    func refreshNow() async {
        guard !isRefreshingNow else { return }
        isRefreshingNow = true
        defer { isRefreshingNow = false }
        await refreshLimits()
        await stats.refresh(force: true)
    }

    /// The accounts alone, which is what an iPhone asks its Mac for.
    func refreshLimits() async {
        guard !isReadingAccounts else { return }
        isReadingAccounts = true
        defer { isReadingAccounts = false }
        // Beside the accounts, which need no Mac and don't wait for one that is off.
        let asking = Task { await askOthers(forced: true) }
        await hubs.syncDue(maxAge: 0)
        await dataStore.refreshAll(force: true)
        await asking.value
    }

    /// Gets what the user's other devices know, and tells them what this one does.
    func askOthers(forced: Bool) async {
        signIns.resume()
        async let sharing: Void = signIns.sync()
        await willRefresh(forced)
        await sharing
    }

    /// Shares everything between the user's devices, or stops. They reach this Mac through `MachineSharing`.
    func setSharing(_ isOn: Bool) {
        if isOn {
            stats.sharing.setEnabled(true)
            signIns.turnOn()
        } else {
            signIns.turnOff()
            stats.sharing.setEnabled(false)
        }
    }

    /// Opens Machines, which shows how each update goes. While one runs, that is all it does.
    func updateAllMachines() {
        popover.toggle(.machines)
        Task { await machineUpdates.updateAll() }
    }

    func startRefreshing() {
        guard refreshTask == nil else { return }
        // The loop holds what it reads, never the container, so releasing the container ends it.
        refreshTask = Task { [weak self, hubs, dataStore, stats] in
            while !Task.isCancelled {
                Task { await self?.askOthers(forced: false) }
                await hubs.syncDue()
                await dataStore.refreshAll()
                stats.refreshIfNeeded()
                await self?.sendAlerts()
                let next = ContinuousClock.now + .seconds(RefreshSetting.interval)
                try? await Task.sleep(until: next - .seconds(RefreshSetting.interval / 2), clock: .continuous)
                guard !Task.isCancelled else { return }
                await dataStore.refreshHourlyReads()
                try? await Task.sleep(until: next, clock: .continuous)
            }
        }
    }

    func sendAlerts() async {
        await quotaNotifications.evaluate(
            layout.visibleDescriptors,
            data: dataStore.data(for:),
            isOn: { defaults.bool(forKey: $0.settingKey) },
            now: Date(),
            providerName: { id in layout.provider(id: id)?.fullName ?? id }
        )
    }

    func syncAccounts() {
        let previous = dataStore.providersByID
        let wasEnabled = Set(previous.filter(\.value.provider.isEnabled).keys)
        let providers = makeRuntimes(accounts.accounts, Array(previous.values))
        let registry = WidgetRegistry.from(providers)
        layout.apply(registry: registry)
        if let id = popover.customizeProviderID, registry.provider(id: id) == nil {
            popover.customizeProviderID = nil
        }
        dataStore.apply(providers: providers, registry: registry)
        for runtime in providers where previous[runtime.provider.id] !== runtime || !wasEnabled.contains(runtime.provider.id) {
            Task { await dataStore.refresh(providerID: runtime.provider.id, force: true) }
        }
        Task { await signIns.sync() }
    }
}
