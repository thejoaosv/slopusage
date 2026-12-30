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
        container = AppContainer(
            accounts: accounts, defaults: defaults, http: http,
            sharing: MachineSharing(defaults: defaults, directory: directory) { _ in nil },
            moreRuntimes: { [weak link] existing in link.map { RemoteAccountRuntime.make(from: $0, reusing: existing) } ?? [] }
        )
        container.willRefresh = { [weak link] in await link?.refresh(forced: $0) }
        link.didChange = { [weak self] in self?.update() }
        accounts.didChange = { [weak self] in self?.update() }
        update()
    }

    /// Shows what the Mac last said.
    private func update() {
        if let layout = link.limits?.layout, defaults.data(forKey: LayoutPersistence.key) == nil {
            LayoutPersistence(defaults: defaults).save(layout)
        }
        findDuplicates()
        container.syncAccounts()
        for account in link.accounts {
            if case .success(let snapshot) = RemoteAccountRuntime.reading(of: account), snapshot != container.dataStore.snapshots[account.id] {
                container.dataStore.store(snapshot, for: account.id)
            }
        }
        container.stats.sharing.setEnabled(link.host != nil)
        Task {
            guard await container.identities.update(for: container.accounts.accounts, vault: container.accounts.credentialVault) else { return }
            update()
        }
    }

    /// An account signed in on both shows once, as the iPhone's own, and its usage counts once, from the Mac.
    private func findDuplicates() {
        var own: [String: String] = [:]
        for account in container.accounts.accounts {
            if let identity = container.identities[account] { own[identity] = account.cardID }
        }
        let shared = (link.limits?.accounts.elements ?? []).filter { $0.identity.map { own[$0] != nil } == true }
        link.setDuplicates(Set(shared.map(\.id)))
        container.stats.setMacAPIHistory(link.limits?.apiHistory.elements ?? [], covering: Set(shared.compactMap { own[$0.identity!] }))
    }
}
