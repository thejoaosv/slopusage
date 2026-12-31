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
    let mainLimits: MainLimits
    let remoteAntigravity: RemoteAntigravity
    private(set) var isRefreshingNow = false
    @ObservationIgnored private(set) var isReadingAccounts = false
    @ObservationIgnored private var pendingLimitsRefreshes = 0
    @ObservationIgnored private let makeRuntimes: RuntimeFactory
    @ObservationIgnored let identities = AccountIdentities()
    /// Additional peer machines (such as an iPhone's linked Mac) for remote Antigravity discovery and fallback.
    @ObservationIgnored var extraPeerMachines: () -> [(host: String, name: String)] = { [] }
    /// Explicitly trusted remote target (e.g. an iPhone's linked Mac) allowed for remote Antigravity sign-in when no main machine is chosen.
    @ObservationIgnored var trustedRemoteHost: () -> (host: String, name: String)? = { nil }
    #if os(macOS)
    @ObservationIgnored private var antigravityServer: AntigravitySignInServer?
    #endif
    /// Runs as the accounts are read, with whether the user asked. An iPhone asks its Mac here.
    @ObservationIgnored var willRefresh: (_ forced: Bool) async -> Void = { _ in }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var cachedEncodedLimits: (limits: SharedLimits, data: Data)?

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
        now: @escaping () -> Date = Date.init,
        mainPollInterval: Duration = .seconds(1.5),
        remoteAntigravityURL: URL = StatsStoragePaths.remoteAntigravityURL(),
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
        let signIns = signIns ?? SignInSharing(accounts: accounts, shelf: stats.sharing.shelf, defaults: defaults, network: SignInSharing.Network.tailscale)
        self.signIns = signIns
        let mainLimits = MainLimits(signIns: signIns, fetch: signIns.fetch, now: now, pollInterval: mainPollInterval)
        self.mainLimits = mainLimits
        var extraPeers: () -> [(host: String, name: String)] = { [] }
        var trustedHost: () -> (host: String, name: String)? = { nil }
        let remoteAntigravity = RemoteAntigravity(
            signIns: signIns, mainLimits: mainLimits,
            peerMachines: { [weak stats] in
                let discovered = (stats?.sharing.machines ?? []).compactMap { machine -> (String, String)? in
                    guard machine.version != nil, let host = machine.host else { return nil }
                    return (host, machine.name)
                }
                return discovered + extraPeers()
            },
            trustedRemoteHost: { trustedHost() },
            fileURL: remoteAntigravityURL,
            fetch: signIns.fetch,
            now: now,
            pollInterval: mainPollInterval
        )
        self.remoteAntigravity = remoteAntigravity
        mainLimits.didRead = { [weak stats, weak signIns, weak remoteAntigravity] limits, startedAt in
            guard let stats, let signIns else { return }
            if let main = signIns.main {
                remoteAntigravity?.ingest(limits, from: main.host, name: main.name, startedAt: startedAt)
            }
            // Kept here too, so Stats has it with the main machine off.
            let own = Dictionary(limits.accounts.elements.compactMap { shared in
                shared.item.flatMap(signIns.account(of:)).flatMap { id in accounts.accounts.first { $0.id == id } }.map { (shared.id, $0.cardID) }
            }, uniquingKeysWith: { first, _ in first })
            stats.recordProviderHistory(limits.apiHistory.elements.compactMap { day in own[day.accountID].map(day.with(accountID:)) })
        }
        mainLimits.didReportWithoutLimits = { [weak remoteAntigravity] host in
            remoteAntigravity?.pruneHost(host)
        }
        let ownRuntimes: RuntimeFactory = runtimeFactory ?? { [weak mainLimits, weak remoteAntigravity, weak stats] currentAccounts, existing in
            ProviderCatalog.make(
                accounts: currentAccounts, vault: accounts.credentialVault, hubKeys: accounts.hubKeys, http: http, hubGate: hubGate,
                hubLoginMissing: { await hubs.relist($0) },
                claudeSessions: claudeSessions,
                signIns: signIns,
                mainReading: { [weak mainLimits] in await mainLimits?.reading(of: $0, forced: $1, afterReset: $2) },
                fallbackReading: { [weak remoteAntigravity] in await remoteAntigravity?.fallbackReading(for: $0, forced: $1) },
                onHistoryRead: { [weak stats] kind, accountID, history in
                    stats?.recordProviderHistory(providerKind: kind, accountID: accountID, history: history)
                },
                reusing: existing.compactMap { $0 as? AccountProviderRuntime }
            )
        }
        let makeRuntimes: RuntimeFactory = { currentAccounts, existing in
            ownRuntimes(currentAccounts, existing)
                + remoteAntigravity.runtimes(excludingLocal: currentAccounts, reusing: existing)
                + moreRuntimes(existing)
        }
        self.makeRuntimes = makeRuntimes
        let providers = makeRuntimes(accounts.accounts, [])
        let registry = WidgetRegistry.from(providers)
        let layout = LayoutStore(registry: registry, defaults: defaults)
        let dataStore = WidgetDataStore(registry: registry, providers: providers, defaults: defaults, now: now)
        self.layout = layout
        self.dataStore = dataStore
        self.renaming = AccountRenameStore(accounts: accounts)
        extraPeers = { [weak self] in self?.extraPeerMachines() ?? [] }
        trustedHost = { [weak self] in self?.trustedRemoteHost() }
        accounts.didChange = { [weak self] in self?.syncAccounts() }
        remoteAntigravity.didChange = { [weak self] in self?.syncAccounts() }
        stats.sharing.limits = { [weak self] in self?.sharedLimits(refreshing: $0, body: $1) }
        stats.sharing.mainHost = { [weak signIns] in signIns?.main?.host }
        stats.sharing.join = { [weak signIns] in signIns?.answerJoin($0, from: $1) }
        #if os(macOS)
        let antigravityServer = AntigravitySignInServer(
            saveAccount: { [weak self] label, credential, replaceCardID in
                guard let self else { throw ProviderError.unavailable("SlopUsage isn’t ready.") }
                if let replaceCardID {
                    guard let existing = self.accounts.account(cardID: replaceCardID), existing.kind == .antigravity else {
                        throw ProviderError.unavailable("That Antigravity account is no longer on this machine.")
                    }
                    try await self.replaceCredential(credential, for: existing.cardID)
                    return self.accounts.account(cardID: existing.cardID) ?? existing
                }
                try self.accounts.checkForDuplicate(credential, kind: .antigravity, organization: nil)
                return try self.accounts.add(kind: .antigravity, label: label, credential: credential)
            },
            removeAccount: { [weak self] cardID in
                guard let self, let account = self.accounts.account(cardID: cardID), account.kind == .antigravity else { return false }
                try self.accounts.remove(account.id)
                return true
            },
            finishSignIn: { [weak accounts] credential, cli in
                accounts?.finishSignIn(credential, cli: cli)
            }
        )
        self.antigravityServer = antigravityServer
        stats.sharing.antigravity = { [weak self, weak antigravityServer] body in
            guard self?.signIns.isOn == true, let antigravityServer else { return nil }
            return antigravityServer.handle(body)
        }
        #endif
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
            (dataStore.providersByID[providerID] as? AccountProviderRuntime)?.markResetClaimed()
            return await dataStore.refresh(providerID: providerID, force: true, rereadHourly: rereadsResets)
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
        if account.kind == .antigravity,
           let savedIdentity = account.antigravityProfile.map(AccountCredential.antigravity)?.signInIdentity,
           credential.signInIdentity != savedIdentity {
            throw ProviderError.unavailable("That's a different account. Sign in to this one, or use Add New Account.")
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
            replacement.mainReading = runtime.mainReading
            replacement.fallbackReading = runtime.fallbackReading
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

    /// The Refresh button: runs limits refresh and local stats scan concurrently so ⌘R finishes faster.
    func refreshNow() async {
        guard !isRefreshingNow else { return }
        isRefreshingNow = true
        defer { isRefreshingNow = false }
        async let limits: Void = refreshLimits()
        async let statsScan: Void = stats.refresh(force: true)
        _ = await (limits, statsScan)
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

    /// The limits for the user's other devices, or nil while they aren't shared with them.
    func sharedLimits(refreshing: Bool, body: Data = Data()) -> Data? {
        guard signIns.isOn else { return nil }
        if refreshing {
            let request = body.isEmpty ? nil : try? JSONDecoder().decode(LimitsRefreshRequest.self, from: body)
            if let item = request?.item {
                if let target = targetedCardID(for: item) {
                    let afterReset = request?.afterReset == true
                    let localOnly = request?.localOnly == true
                    pendingLimitsRefreshes += 1
                    Task {
                        defer { self.pendingLimitsRefreshes -= 1 }
                        await self.dataStore.refresh(
                            providerID: target, force: true, rereadHourly: true, rereadResets: afterReset, localOnly: localOnly
                        )
                    }
                }
            } else {
                pendingLimitsRefreshes += 1
                Task {
                    defer { self.pendingLimitsRefreshes -= 1 }
                    await self.refreshLimits()
                }
            }
        }
        Task { await identities.update(for: accounts.accounts, vault: accounts.credentialVault) }
        let payload = SharedLimits(
            of: accounts.accounts, in: dataStore, signIns: signIns, identities: identities,
            isRefreshing: refreshing || pendingLimitsRefreshes > 0 || isReadingAccounts,
            apiHistory: stats.apiHistory, layout: layout.state, hasMainKey: signIns.isOn
        )
        if let cached = cachedEncodedLimits, cached.limits == payload {
            return cached.data
        }
        guard let encoded = payload.encoded() else { return nil }
        cachedEncodedLimits = (payload, encoded)
        return encoded
    }

    private func targetedCardID(for identifier: String) -> String? {
        if let id = signIns.account(of: identifier), let account = accounts.accounts.first(where: { $0.id == id }) {
            return account.cardID
        }
        return accounts.account(cardID: identifier)?.cardID
    }

    /// Gets what the user's other devices know, and tells them what this one does.
    func askOthers(forced: Bool) async {
        signIns.resume()
        async let sharing: Void = signIns.sync()
        async let antigravity: Void = remoteAntigravity.discover(forced: forced)
        // Recheck the main machine if it was previously unreachable, even when account snapshots are still fresh.
        let needsMainProbe = signIns.isOn && signIns.main != nil && (forced || mainLimits.isAnswering == false)
        if needsMainProbe { mainLimits.clearUnreachableCache() }
        async let mainProbe: SharedLimits? = needsMainProbe ? mainLimits.latestLimits(forced: false) : nil
        await willRefresh(forced)
        await sharing
        await antigravity
        _ = await mainProbe
    }

    /// Shares everything between the user's devices, or stops. They reach this Mac through `MachineSharing`.
    func setSharing(_ isOn: Bool) {
        if isOn {
            stats.sharing.setEnabled(true)
            signIns.turnOn()
        } else {
            signIns.releaseMain()
            signIns.turnOff()
            remoteAntigravity.clear()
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
                // The main machine's readings had some age already, so by now it has newer ones.
                if self?.signIns.main != nil { await dataStore.refresh(providerIDs: Array(dataStore.providersByID.keys), force: false) }
                try? await Task.sleep(until: next, clock: .continuous)
            }
        }
    }

    /// Stops the foreground refresh loop and cancels any in-flight provider reads cleanly (used on iOS
    /// when moving to the background so frozen sockets never turn into stale timeout banners on resume).
    func stopRefreshing() {
        refreshTask?.cancel()
        refreshTask = nil
        mainLimits.cancelInFlight()
        dataStore.cancelInFlight()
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
