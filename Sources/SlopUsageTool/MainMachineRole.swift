import Foundation

/// What this machine does once the user makes it the main one: it keeps their accounts as their other devices
/// do, renews the sign-ins, checks every limit and gathers the usage of the others, so each device asks here.
///
/// The key is in a file only this user can read, and the sign-ins stay sealed on the shelf and in memory.
@MainActor
final class MainMachineRole {
    /// A bit shorter than the devices wait, so what they get is never much older than what they show.
    private static let interval: TimeInterval = 4 * 60
    /// When no device asks for this long, nobody uses it any more. One that does hands over the key again.
    private static let idleLimit: TimeInterval = 7 * 24 * 60 * 60

    private let accounts: AccountStore
    let shelf: SignInShelf
    let signIns: SignInSharing
    private let dataStore: WidgetDataStore
    private let history: PersistedProviderHistoryStore
    private var apiHistory: [PersistedAPIDay] = []
    private let identities = AccountIdentities()
    private let claudeSessions: ClaudeSessions
    private let http: any HTTPClient
    private let gatherUsage: @Sendable () async -> Void
    private let now: () -> Date
    private var askedAt: Date

    init(
        shelf: SignInShelf, defaults: UserDefaults = MainMachineRole.emptyDefaults(), keys: SharingKeyStore = .file(),
        history: PersistedProviderHistoryStore = PersistedProviderHistoryStore(), http: any HTTPClient = URLSessionHTTPClient(),
        network: @escaping @Sendable () async -> SignInSharing.Network = SignInSharing.Network.tailscale,
        fetch: @escaping MachineDirectory.Fetch = MachineDirectory.download,
        gatherUsage: @escaping @Sendable () async -> Void = { _ = await MachineDirectory().refresh() },
        now: @escaping () -> Date = Date.init
    ) {
        defaults.set(true, forKey: SignInSharing.enabledKey)
        self.shelf = shelf
        self.history = history
        self.http = http
        self.gatherUsage = gatherUsage
        self.now = now
        askedAt = now()
        claudeSessions = ClaudeSessions(defaults: defaults)
        accounts = AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault())
        signIns = SignInSharing(accounts: accounts, shelf: shelf, defaults: defaults, keys: keys, network: network, fetch: fetch, now: now)
        dataStore = WidgetDataStore(registry: .from([]), providers: [], defaults: defaults, now: now, freshFor: Self.interval - 30)
        accounts.didChange = { [weak self] in self?.updateRuntimes() }
        Task { apiHistory = await history.allEntries() }
        signIns.didChooseMain = { [weak self] in Task { await self?.giveUpWhenReplaced() } }
        signIns.didAdopt = { [weak dataStore] id in
            guard let dataStore, dataStore.problem(for: id) != nil else { return }
            Task { await dataStore.refresh(providerID: id, force: true) }
        }
    }

    /// Settings that last as long as the program: after a restart, all of it comes from the shelf again.
    static func emptyDefaults() -> UserDefaults {
        let name = "slopusage-main-machine"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// Runs until the program ends.
    func run() async {
        while true {
            await pass()
            try? await Task.sleep(for: .seconds(Self.interval / 2))
            if signIns.isOn { await dataStore.refreshHourlyReads() }
            try? await Task.sleep(for: .seconds(Self.interval / 2))
        }
    }

    func pass() async {
        guard signIns.isOn else { return }
        await signIns.sync()
        await giveUpWhenReplaced()
        guard signIns.isOn else { return }
        async let usage: Void = gatherUsage()
        await dataStore.refreshAll()
        await usage
    }

    /// Without the role, this machine has no business with the key.
    private func giveUpWhenReplaced() async {
        guard signIns.isOn, let own = signIns.own else { return }
        if signIns.main?.host != own || now().timeIntervalSince(askedAt) > Self.idleLimit {
            signIns.turnOff()
            await history.clear()
            apiHistory = []
        }
    }

    /// Takes the role a device gives it.
    func takeOver(_ body: Data) -> Bool {
        guard signIns.takeOver(body) else { return false }
        askedAt = now()
        Task { await pass() }
        return true
    }

    /// The limits for the user's devices, or nil while this isn't their main machine.
    func limits(refreshing: Bool) -> Data? {
        guard signIns.isOn else { return nil }
        askedAt = now()
        if refreshing { Task { await dataStore.refreshAll(force: true) } }
        Task { await identities.update(for: accounts.accounts, vault: accounts.credentialVault) }
        return SharedLimits(
            of: accounts.accounts, in: dataStore, signIns: signIns, identities: identities, isRefreshing: refreshing, apiHistory: apiHistory
        ).encoded()
    }

    private func updateRuntimes() {
        let known = dataStore.providersByID
        var calendar = Calendar.current
        if let zone = signIns.main.flatMap({ TimeZone(identifier: $0.timeZone) }) { calendar.timeZone = zone }
        let runtimes = accounts.accounts.map { account in
            let runtime = known[account.cardID] as? AccountProviderRuntime
                ?? AccountProviderRuntime(account: account, vault: accounts.credentialVault, http: http, now: now, claudeSessions: claudeSessions)
            runtime.account = account
            runtime.calendar = calendar
            runtime.signIns = signIns
            runtime.onHistoryRead = { [weak self] in self?.record($0, $1, $2) }
            return runtime
        }
        dataStore.apply(providers: runtimes, registry: .from(runtimes))
        for id in runtimes.map(\.account.cardID) where known[id] == nil {
            Task { await dataStore.refresh(providerID: id, force: true) }
        }
    }

    private func record(_ kind: ProviderKind, _ accountID: String, _ usage: UsageHistory) {
        Task {
            await history.record(providerKind: kind, accountID: accountID, history: usage)
            apiHistory = await history.allEntries()
        }
    }
}

extension SharingKeyStore {
    /// A file only this user can read, for a machine without a Keychain.
    static func file(_ url: URL = StatsStoragePaths.mainKeyURL()) -> SharingKeyStore {
        SharingKeyStore(load: {
            FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        }, save: { key in
            try StatsStoragePaths.ensureParentDirectory(for: url)
            try? FileManager.default.removeItem(at: url)
            // On Windows the folder itself is the user's own.
            guard FileManager.default.createFile(atPath: url.path, contents: key, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }, delete: {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        })
    }
}
