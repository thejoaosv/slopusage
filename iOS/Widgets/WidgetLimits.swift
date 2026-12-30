import SwiftUI

/// One limit as a widget shows it.
typealias WidgetLimit = WidgetLimitRanker.Row

/// Read-only runtime so a widget can show a remote Antigravity account without needing Keychain or `RemoteAntigravity`.
@MainActor
private final class WidgetRemoteAntigravityRuntime: ProviderRuntime {
    let provider: Provider
    let snapshot: ProviderSnapshot?

    init(record: RemoteAntigravityRecord, snapshot: ProviderSnapshot?) {
        provider = record.provider
        self.snapshot = snapshot
    }

    func refresh() async -> Result<ProviderSnapshot, RefreshFailure> {
        if let snapshot { return .success(snapshot) }
        return .failure(RefreshFailure("Waiting for Usage", kind: .refused))
    }
}

/// Every account's limits, read the way the app does and with its settings, but without signing in anywhere.
@MainActor
struct WidgetLimits {
    let layout: LayoutStore
    let dataStore: WidgetDataStore
    /// Whether the remote host (main machine or linked Mac) didn't answer, so its accounts show what it said last.
    let isMacAway: Bool

    /// Asks the main machine first (if set), then the linked Mac, so a widget stays current without opening the app.
    /// Includes the iPhone's own accounts, remote Antigravity accounts, and any unshared linked-Mac accounts.
    static func load(asksMac: Bool) async -> WidgetLimits {
        let defaults = PhoneStorage.defaults
        let link = PhoneLink(defaults: defaults)
        let ownAccounts = AccountStore(defaults: defaults).accounts
        let mainHost = defaults.bool(forKey: SignInSharing.enabledKey)
            ? defaults.string(forKey: SignInSharing.mainHostKey).flatMap(PhoneLink.host(in:))
            : nil

        var mainLimits: SharedLimits?
        var mainAnswered = false
        #if !SLOPUSAGE_DEVELOPMENT
        if asksMac {
            if let mainHost {
                let answer = await PhoneLink.follow(mainHost, refreshing: false, timeout: 4, fetch: MachineDirectory.download)
                mainLimits = answer.limits
                mainAnswered = answer.state == .connected && answer.limits != nil
            }
            if !mainAnswered || (link.host != nil && link.host != mainHost) {
                await link.refresh()
            }
        }
        #endif

        let remoteRecords: [RemoteAntigravityRecord] = defaults.bool(forKey: SignInSharing.enabledKey)
            ? ((try? Data(contentsOf: StatsStoragePaths.remoteAntigravityURL()))
                .flatMap { try? JSONDecoder().decode([RemoteAntigravityRecord].self, from: $0) } ?? [])
            : []

        var freshSnapshots: [String: ProviderSnapshot] = [:]

        // Match own shared accounts against the main machine's response using the non-secret item -> account map.
        if let mainLimits {
            let itemToAccount = SignInSharing.knownAccountIDs(in: defaults)
            let cardByAccount = Dictionary(uniqueKeysWithValues: ownAccounts.map { ($0.id, $0.cardID) })
            for shared in mainLimits.accounts.elements {
                guard let item = shared.item,
                      let accountID = itemToAccount[item],
                      let cardID = cardByAccount[accountID],
                      var snapshot = shared.snapshot else { continue }
                snapshot.providerID = cardID
                freshSnapshots[cardID] = snapshot
            }
        }

        // Match remote Antigravity accounts against main machine first, then linked Mac, then fallback hosts.
        let own = ownAccounts.map { account in
            SharedAccount(id: account.cardID, kind: account.kind, label: account.label, organization: account.organization, domain: account.domain)
        }
        let ownIDs = Set(own.map(\.id))

        let localAntigravityIdentities = Set(ownAccounts.compactMap { account -> String? in
            guard account.kind == .antigravity, let profile = account.antigravityProfile else { return nil }
            return SharedAccount.identity(of: .antigravity(profile), kind: .antigravity, organization: nil)
        })
        let visibleRemoteRecords = remoteRecords.filter { record in
            guard let identity = record.identity else { return true }
            return !localAntigravityIdentities.contains(identity)
        }

        var remoteRuntimes: [WidgetRemoteAntigravityRuntime] = []
        for record in visibleRemoteRecords {
            var snapshot = bestRemoteAntigravitySnapshot(for: record, in: mainLimits, host: mainHost)
                ?? bestRemoteAntigravitySnapshot(for: record, in: link.limits, host: link.host)
                ?? record.lastSnapshot
            #if !SLOPUSAGE_DEVELOPMENT
            if asksMac, snapshot == nil || (mainLimits == nil && link.limits == nil) {
                for source in record.sources where source.host != mainHost && source.host != link.host {
                    let answer = await PhoneLink.follow(source.host, refreshing: false, timeout: 4, fetch: MachineDirectory.download)
                    if let peerSnap = bestRemoteAntigravitySnapshot(for: record, in: answer.limits, host: source.host) {
                        snapshot = peerSnap
                        break
                    }
                }
            }
            #endif
            if var snapshot {
                snapshot.providerID = record.id
                freshSnapshots[record.id] = snapshot
            }
            remoteRuntimes.append(WidgetRemoteAntigravityRuntime(record: record, snapshot: snapshot))
        }

        let remoteIDs = Set(visibleRemoteRecords.map(\.id))
        let linkedAccounts = link.accounts.filter { !ownIDs.contains($0.id) && !remoteIDs.contains($0.id) }
        let runtimes: [any ProviderRuntime] =
            own.map { RemoteAccountRuntime(account: $0, link: link) }
            + remoteRuntimes
            + linkedAccounts.map { RemoteAccountRuntime(account: $0, link: link) }

        let registry = WidgetRegistry.from(runtimes)
        let layout = LayoutStore(registry: registry, defaults: defaults)
        let dataStore = WidgetDataStore(registry: registry, providers: runtimes, defaults: defaults)

        for account in linkedAccounts {
            if let snapshot = account.snapshot, isNewer(snapshot, than: dataStore.snapshots[account.id]) {
                dataStore.snapshots[account.id] = snapshot
            }
        }
        for (id, snapshot) in freshSnapshots {
            if isNewer(snapshot, than: dataStore.snapshots[id]) {
                dataStore.snapshots[id] = snapshot
            }
        }

        let isAway: Bool
        if mainHost != nil {
            isAway = asksMac && !mainAnswered && (link.host == nil || link.state == .unreachable)
        } else {
            isAway = link.host != nil && link.state == .unreachable
        }
        return WidgetLimits(layout: layout, dataStore: dataStore, isMacAway: isAway)
    }

    private static func bestRemoteAntigravitySnapshot(
        for record: RemoteAntigravityRecord,
        in limits: SharedLimits?,
        host: String?
    ) -> ProviderSnapshot? {
        guard let limits else { return nil }
        let antigravity = limits.accounts.elements.filter { $0.kind == .antigravity && $0.problem == nil }
        if let identity = record.identity,
           let match = antigravity.first(where: { $0.identity == identity }),
           let snapshot = match.snapshot {
            return snapshot
        }
        if let host,
           let source = record.sources.first(where: { $0.host == host }),
           let match = antigravity.first(where: { $0.id == source.remoteAccountID }),
           let snapshot = match.snapshot {
            return snapshot
        }
        return nil
    }

    private static func isNewer(_ candidate: ProviderSnapshot, than existing: ProviderSnapshot?) -> Bool {
        guard let existing else { return true }
        return candidate.refreshedAt >= existing.refreshedAt
    }

    /// Ranked limits for one account or for all accounts.
    func limits(of accountID: String?, at date: Date) -> [WidgetLimit] {
        WidgetLimitRanker.rows(in: layout.displayGroups, dataStore: dataStore, accountID: accountID, at: date)
    }
}
