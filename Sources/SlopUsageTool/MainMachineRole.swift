#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import WinSDK
#endif
import Foundation

/// Atomic `0o600` file persistence shared by `MainMachineRole` and the `slopusage antigravity` CLI.
enum AntigravityAccountFile {
    static func load(from url: URL) throws -> [Account] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([Account].self, from: data)
    }

    static func save(_ accounts: [Account], to url: URL) throws {
        if accounts.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        try writePrivateAtomically(try JSONEncoder().encode(accounts), to: url)
    }

    /// Serializes multi-process offline CLI mutations on `url` using an adjacent advisory lock file.
    static func withLock<T>(url: URL, _ body: () throws -> T) throws -> T {
        try StatsStoragePaths.ensureParentDirectory(for: url)
        let lockURL = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).lock")
        #if os(Windows)
        let path = lockURL.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? lockURL.path
        let handle: HANDLE = try path.withCString(encodedAs: UTF16.self) { wide in
            for _ in 0..<100 {
                let h = CreateFileW(wide, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
                if let h, h != INVALID_HANDLE_VALUE { return h }
                Sleep(50)
            }
            throw CocoaError(.fileWriteNoPermission)
        }
        defer { CloseHandle(handle) }
        return try body()
        #else
        if !FileManager.default.fileExists(atPath: lockURL.path) {
            _ = FileManager.default.createFile(atPath: lockURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = FileHandle(forUpdatingAtPath: lockURL.path) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        defer {
            _ = flock(handle.fileDescriptor, LOCK_UN)
            try? handle.close()
        }
        guard flock(handle.fileDescriptor, LOCK_EX) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return try body()
        #endif
    }

    static func writePrivateAtomically(_ data: Data, to url: URL) throws {
        try StatsStoragePaths.ensureParentDirectory(for: url)
        #if os(Windows)
        try data.write(to: url, options: .atomic)
        #else
        let tmp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(Foundation.UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if rename(tmp.path, url.path) != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: tmp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        #endif
    }
}

/// What this machine does once the user makes it the main one: it keeps their accounts as their other devices
/// do, renews the sign-ins, checks every limit and gathers the usage of the others, so each device asks here.
/// It also keeps any Antigravity CLI accounts signed in on this machine on disk, even if it is only a fallback.
///
/// The key is in a file only this user can read, and the sign-ins stay sealed on the shelf and in memory.
@MainActor
final class MainMachineRole {
    /// A bit shorter than the devices wait, so what they get is never much older than what they show.
    private static let interval: TimeInterval = 4 * 60
    /// When no device asks for this long, nobody uses it any more. One that does hands over the key again.
    private static let idleLimit: TimeInterval = 7 * 24 * 60 * 60

    let accounts: AccountStore
    let shelf: SignInShelf
    let signIns: SignInSharing
    let dataStore: WidgetDataStore
    private let history: PersistedProviderHistoryStore
    private var apiHistory: [PersistedAPIDay] = []
    private let identities = AccountIdentities()
    private let claudeSessions: ClaudeSessions
    private let http: any HTTPClient
    private let antigravityURL: URL
    private let antigravityCLI: AntigravityCLI
    private var antigravityServer: AntigravitySignInServer?
    private var lastSavedAntigravity: [Account] = []
    private let gatherUsage: @Sendable () async -> Void
    private let now: () -> Date
    private var askedAt: Date
    private var pendingLimitsRefreshes = 0
    private var cachedEncodedLimits: (limits: SharedLimits, data: Data)?

    init(
        shelf: SignInShelf, defaults: UserDefaults = MainMachineRole.emptyDefaults(), keys: SharingKeyStore = .file(),
        history: PersistedProviderHistoryStore = PersistedProviderHistoryStore(),
        antigravityURL: URL = StatsStoragePaths.antigravityAccountsURL(),
        antigravityCLI: AntigravityCLI = AntigravityCLI(),
        http: any HTTPClient = URLSessionHTTPClient(),
        network: @escaping @Sendable () async -> SignInSharing.Network = SignInSharing.Network.tailscale,
        fetch: @escaping MachineDirectory.Fetch = MachineDirectory.download,
        gatherUsage: @escaping @Sendable () async -> Void = { _ = await MachineDirectory().refresh() },
        now: @escaping () -> Date = Date.init
    ) {
        defaults.set(true, forKey: SignInSharing.enabledKey)
        self.shelf = shelf
        self.history = history
        self.antigravityURL = antigravityURL
        self.antigravityCLI = antigravityCLI
        self.http = http
        self.gatherUsage = gatherUsage
        self.now = now
        askedAt = now()
        claudeSessions = ClaudeSessions(defaults: defaults)
        accounts = AccountStore(
            defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault(),
            removeProfile: { try antigravityCLI.remove(profile: $0) }
        )
        signIns = SignInSharing(accounts: accounts, shelf: shelf, defaults: defaults, keys: keys, network: network, fetch: fetch, now: now)
        dataStore = WidgetDataStore(registry: .from([]), providers: [], defaults: defaults, now: now, freshFor: Self.interval - 30)
        loadAntigravityAccounts()
        antigravityCLI.recoverInterruptedSignIns(keeping: Set(accounts.accounts.compactMap { $0.antigravityProfile?.id }))
        accounts.didChange = { [weak self] in
            self?.saveAntigravityAccountsIfNeeded()
            self?.updateRuntimes()
        }
        Task { apiHistory = await history.allEntries() }
        signIns.didChooseMain = { [weak self] in Task { await self?.giveUpWhenReplaced() } }
        signIns.didAdopt = { [weak dataStore] id in
            guard let dataStore, dataStore.problem(for: id) != nil else { return }
            Task { await dataStore.refresh(providerID: id, force: true) }
        }
        antigravityServer = AntigravitySignInServer(
            makeLogin: { AntigravityLogin(cli: antigravityCLI) },
            saveAccount: { [weak self] label, credential, replaceCardID in
                guard let self else { throw ProviderError.unavailable("SlopUsage isn’t ready.") }
                return try await self.saveRemoteAntigravity(label: label, credential: credential, replaceCardID: replaceCardID)
            },
            removeAccount: { [weak self] cardID in
                guard let self, let account = self.accounts.account(cardID: cardID), account.kind == .antigravity else { return false }
                let previousLocal = self.localAntigravityAccounts
                let remaining = previousLocal.filter { $0.id != account.id }
                // Persist first so a write failure never deletes credentials while leaving the account on disk.
                try AntigravityAccountFile.save(remaining, to: self.antigravityURL)
                self.lastSavedAntigravity = remaining
                do {
                    try self.accounts.remove(account.id)
                } catch {
                    try? AntigravityAccountFile.save(previousLocal, to: self.antigravityURL)
                    self.lastSavedAntigravity = previousLocal
                    throw error
                }
                self.identities.forget(account.id)
                return true
            },
            finishSignIn: { [weak accounts] credential, cli in
                accounts?.finishSignIn(credential, cli: cli)
            },
            now: now
        )
        updateRuntimes()
    }

    private func saveRemoteAntigravity(
        label: String, credential: AccountCredential, replaceCardID: String?
    ) async throws -> Account {
        guard case .antigravity(let newProfile) = credential else { throw ProviderError.invalidResponse }
        if let replaceCardID {
            guard let existing = accounts.account(cardID: replaceCardID), existing.kind == .antigravity else {
                throw ProviderError.unavailable("That Antigravity account is no longer on this machine.")
            }
            // For a known-email account, require the new sign-in to prove the exact same identity before deleting the old profile.
            if let savedIdentity = existing.antigravityProfile.map(AccountCredential.antigravity)?.signInIdentity,
               credential.signInIdentity != savedIdentity {
                throw ProviderError.unavailable("That's a different account. Sign in to this one, or use Add New Account.")
            }
            try accounts.checkForDuplicate(credential, kind: .antigravity, organization: nil, excluding: existing.id)
            // Validate usage before deleting the old profile so a broken sign-in never replaces a working one.
            let usage = try await AntigravityUsageMapper.map(antigravityCLI.usage(profile: newProfile.id))
            // Re-check target existence and duplicates after suspension so concurrent requests can't race.
            guard let current = accounts.account(cardID: replaceCardID), current.kind == .antigravity, current.id == existing.id else {
                throw ProviderError.unavailable("That Antigravity account is no longer on this machine.")
            }
            try accounts.checkForDuplicate(credential, kind: .antigravity, organization: nil, excluding: current.id)
            var updatedAccount = current
            updatedAccount.antigravityProfile = newProfile
            let previousLocal = localAntigravityAccounts
            let nextLocal = previousLocal.map { $0.id == current.id ? updatedAccount : $0 }
            try AntigravityAccountFile.save(nextLocal, to: antigravityURL)
            lastSavedAntigravity = nextLocal
            do {
                try accounts.replaceCredential(credential, for: current.id)
            } catch {
                try? AntigravityAccountFile.save(previousLocal, to: antigravityURL)
                lastSavedAntigravity = previousLocal
                throw error
            }
            identities.forget(current.id)
            let updated = accounts.account(cardID: current.cardID) ?? updatedAccount
            var snapshot = ProviderSnapshot(provider: updated.provider, plan: usage.plan, lines: usage.lines, notice: usage.notice)
            snapshot.antigravityProfileID = newProfile.id
            dataStore.store(snapshot, for: updated.cardID)
            return updated
        }

        try accounts.checkForDuplicate(credential, kind: .antigravity, organization: nil)
        let usage = try await AntigravityUsageMapper.map(antigravityCLI.usage(profile: newProfile.id))
        // Re-check duplicates after suspension so two concurrent logins for the same email cannot both commit.
        try accounts.checkForDuplicate(credential, kind: .antigravity, organization: nil)
        let id = Foundation.UUID()
        var pendingAccount = Account(id: id, kind: .antigravity, label: label)
        pendingAccount.antigravityProfile = newProfile
        let previousLocal = localAntigravityAccounts
        let nextLocal = previousLocal + [pendingAccount]
        try AntigravityAccountFile.save(nextLocal, to: antigravityURL)
        lastSavedAntigravity = nextLocal
        let added: Account
        do {
            added = try accounts.add(kind: .antigravity, label: label, credential: credential, id: id)
        } catch {
            try? AntigravityAccountFile.save(previousLocal, to: antigravityURL)
            lastSavedAntigravity = previousLocal
            throw error
        }
        var snapshot = ProviderSnapshot(provider: added.provider, plan: usage.plan, lines: usage.lines, notice: usage.notice)
        snapshot.antigravityProfileID = newProfile.id
        dataStore.store(snapshot, for: added.cardID)
        return added
    }

    /// Settings that last as long as the program: after a restart, shared accounts come from the shelf again
    /// and local Antigravity accounts come from `antigravityURL`.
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
        if signIns.isOn {
            await signIns.sync()
            await giveUpWhenReplaced()
        }
        guard signIns.isOn || hasAntigravityAccounts else { return }
        if signIns.isOn {
            async let usage: Void = gatherUsage()
            await dataStore.refreshAll()
            await usage
        } else {
            await dataStore.refreshAll()
        }
    }

    /// Without the role, this machine has no business with the key. Local Antigravity profiles stay intact.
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

    /// Handles remote Antigravity CLI sign-in, polling, cancellation, and removal requests.
    func handleAntigravity(_ body: Data) -> (status: String, body: Data)? {
        antigravityServer?.handle(body)
    }

    /// The limits for the user's devices, or nil while this isn't their main machine and has no local Antigravity accounts.
    func limits(refreshing: Bool, body: Data = Data()) -> Data? {
        guard signIns.isOn || hasAntigravityAccounts else { return nil }
        if signIns.isOn { askedAt = now() }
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
                    await self.dataStore.refreshAll(force: true)
                }
            }
        }
        Task { await identities.update(for: accounts.accounts, vault: accounts.credentialVault) }
        let payload = SharedLimits(
            of: accounts.accounts, in: dataStore, signIns: signIns, identities: identities,
            isRefreshing: refreshing || pendingLimitsRefreshes > 0, apiHistory: apiHistory, hasMainKey: signIns.isOn
        )
        if let cached = cachedEncodedLimits, cached.limits == payload {
            return cached.data
        }
        guard let encoded = payload.encoded() else { return nil }
        cachedEncodedLimits = (payload, encoded)
        return encoded
    }

    private var localAntigravityAccounts: [Account] {
        accounts.accounts.filter { $0.kind == .antigravity && $0.antigravityProfile != nil }
    }

    private var hasAntigravityAccounts: Bool {
        !localAntigravityAccounts.isEmpty
    }

    private func targetedCardID(for identifier: String) -> String? {
        if let id = signIns.account(of: identifier), let account = accounts.accounts.first(where: { $0.id == id }) {
            return account.cardID
        }
        return accounts.account(cardID: identifier)?.cardID
    }

    private func updateRuntimes() {
        let known = dataStore.providersByID
        var calendar = Calendar.current
        if let zone = signIns.main.flatMap({ TimeZone(identifier: $0.timeZone) }) { calendar.timeZone = zone }
        let cli = antigravityCLI
        let runtimes = accounts.accounts.map { account in
            let runtime = known[account.cardID] as? AccountProviderRuntime
                ?? AccountProviderRuntime(account: account, vault: accounts.credentialVault, http: http, now: now, claudeSessions: claudeSessions)
            runtime.account = account
            runtime.calendar = calendar
            runtime.signIns = signIns
            runtime.antigravityUsage = { try await cli.usage(profile: $0) }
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

    private func loadAntigravityAccounts() {
        guard let saved = try? AntigravityAccountFile.load(from: antigravityURL) else { return }
        for account in saved where account.kind == .antigravity {
            guard let profile = account.antigravityProfile else { continue }
            _ = try? accounts.add(kind: .antigravity, label: account.label, credential: .antigravity(profile), id: account.id)
        }
        lastSavedAntigravity = localAntigravityAccounts
    }

    private func saveAntigravityAccountsIfNeeded() {
        let local = localAntigravityAccounts
        guard local != lastSavedAntigravity else { return }
        do {
            try persistAntigravityAccounts()
        } catch {
            AppLog.warn(.auth, "saving local Antigravity accounts failed: \(error.logDescription)")
        }
    }

    private func persistAntigravityAccounts() throws {
        let local = localAntigravityAccounts
        try AntigravityAccountFile.save(local, to: antigravityURL)
        lastSavedAntigravity = local
    }
}

extension SharingKeyStore {
    /// A file only this user can read, for a machine without a Keychain.
    static func file(_ url: URL = StatsStoragePaths.mainKeyURL()) -> SharingKeyStore {
        SharingKeyStore(load: {
            FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        }, save: { key in
            try AntigravityAccountFile.writePrivateAtomically(key, to: url)
        }, delete: {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        })
    }
}
