import Foundation

/// The iPhone app's `AppContainer`, with a Mac's accounts beside the ones the iPhone signs in to itself.
@MainActor
final class PhoneSession {
    let container: AppContainer
    let link: PhoneLink
    private let defaults: UserDefaults

    init(
        accounts: AccountStore,
        defaults: UserDefaults,
        http: any HTTPClient = URLSessionHTTPClient(),
        link: PhoneLink? = nil,
        machinesURL: URL = StatsStoragePaths.machinesURL(),
        shelf: SignInShelf = SignInShelf(),
        keys: SharingKeyStore = .keychain,
        remoteAntigravityURL: URL = StatsStoragePaths.remoteAntigravityURL(),
        fetch: @escaping MachineDirectory.Fetch = MachineDirectory.download
    ) {
        let link = link ?? PhoneLink(defaults: defaults, fetch: fetch)
        self.link = link
        self.defaults = defaults
        let directory = MachineDirectory(fileURL: machinesURL, network: { [weak link] in
            guard let host = await link?.host else { return nil }
            let known = (try? Data(contentsOf: machinesURL)).flatMap { try? JSONDecoder().decode([Machine].self, from: $0) } ?? []
            return await PhoneLink.network(hosts: [host] + known.compactMap(\.host).filter { $0 != host }, known: known, fetch: fetch)
        }, fetch: fetch)
        let sharing = MachineSharing(defaults: defaults, directory: directory, shelf: shelf) { _ in nil }
        container = AppContainer(
            accounts: accounts, defaults: defaults, http: http, sharing: sharing,
            signIns: SignInSharing(accounts: accounts, shelf: shelf, defaults: defaults, keys: keys, network: { [weak link, weak sharing] in
                await MainActor.run {
                    let machines = (sharing?.machines ?? []).filter { $0.version != nil }.compactMap(\.host)
                    return SignInSharing.Network(others: (link?.host.map { [$0] } ?? []) + machines)
                }
            }, fetch: fetch),
            remoteAntigravityURL: remoteAntigravityURL,
            moreRuntimes: { [weak link] existing in link.map { RemoteAccountRuntime.make(from: $0, reusing: existing) } ?? [] }
        )
        container.willRefresh = { [weak link] in await link?.refresh(forced: $0) }
        container.extraPeerMachines = { [weak link] in
            guard let host = link?.host else { return [] }
            let name = host.split(separator: ".").first.map(String.init) ?? host
            return [(host, name)]
        }
        container.trustedRemoteHost = { [weak link] in
            guard let host = link?.host else { return nil }
            let name = host.split(separator: ".").first.map(String.init) ?? host
            return (host, name)
        }
        container.remoteAntigravity.onRemoved = { [weak link] removed in
            guard let link, let linkedHost = link.host else { return }
            let ids = Set(removed.filter { $0.host == linkedHost }.map(\.remoteAccountID))
            link.dropAccounts(ids: ids)
        }
        link.didChange = { [weak self] in self?.update() }
        accounts.didChange = { [weak self] in self?.update() }
        container.remoteAntigravity.didChange = { [weak self] in self?.update() }
        container.signIns.didMatch = { [weak self] in self?.update() }
        update()
    }

    /// Shows what the Mac last said.
    private func update() {
        if let layout = link.limits?.layout, defaults.data(forKey: LayoutPersistence.key) == nil {
            LayoutPersistence(defaults: defaults).save(layout)
        }
        findDuplicates()
        if let host = link.host, let limits = link.limits, container.signIns.isOn {
            let name = host.split(separator: ".").first.map(String.init) ?? host
            container.remoteAntigravity.ingest(limits, from: host, name: name, notify: false)
        }
        container.syncAccounts()
        for account in link.accounts {
            if case .success(let snapshot) = RemoteAccountRuntime.reading(of: account), snapshot != container.dataStore.snapshots[account.id] {
                container.dataStore.store(snapshot, for: account.id)
            }
        }
        container.stats.sharing.setEnabled(link.host != nil)
        shareSignIns()
        Task {
            guard await container.identities.update(for: container.accounts.accounts, vault: container.accounts.credentialVault) else { return }
            update()
        }
    }

    /// An iPhone shares sign-ins with the Mac it is linked to, once that Mac lets it.
    private func shareSignIns() {
        let signIns = container.signIns
        guard let host = link.host else {
            if signIns.state != .off { signIns.turnOff() }
            container.remoteAntigravity.clear()
            return
        }
        let code = link.takeCode()
        guard link.state == .connected, code != nil || (signIns.state == .off && signIns.problem == nil) else { return }
        signIns.join(host, code: code)
    }

    /// An account signed in on both shows once, as the iPhone's own, and its usage counts once, from the Mac.
    private func findDuplicates() {
        var own: [String: String] = [:]
        for account in container.accounts.accounts {
            if let identity = container.identities[account] { own[identity] = account.cardID }
        }
        let ids = Dictionary(uniqueKeysWithValues: container.accounts.accounts.map { ($0.id, $0.cardID) })
        let cardIDs = Set(ids.values)
        var hidden = Set<String>()
        var covered = Set<String>()
        for account in link.limits?.accounts.elements ?? [] {
            // Once sign-in sharing is on, RemoteAntigravity owns Antigravity accounts with main-machine-first fallback.
            if container.signIns.isOn, account.kind == .antigravity {
                hidden.insert(account.id)
                continue
            }
            // An account that came from the Mac kept its ID. One signed in to on both has two.
            let twin = cardIDs.contains(account.id) ? account.id
                : account.item.flatMap(container.signIns.account(of:)).flatMap { ids[$0] } ?? account.identity.flatMap { own[$0] }
            if let twin {
                hidden.insert(account.id)
                covered.insert(twin)
            } else if let item = account.item, container.signIns.isRemoved(item) {
                hidden.insert(account.id)
            }
        }
        link.setDuplicates(hidden)
        container.stats.setMacAPIHistory(link.limits?.apiHistory.elements ?? [], covering: covered)
    }
}
