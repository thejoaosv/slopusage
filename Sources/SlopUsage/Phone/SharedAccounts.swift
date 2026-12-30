import Foundation

extension SharedLimits {
    /// The limits of a Mac's accounts, or the main machine's, for the user's other devices.
    @MainActor
    init(
        of accounts: [Account], in dataStore: WidgetDataStore, signIns: SignInSharing, identities: AccountIdentities,
        isRefreshing: Bool, apiHistory: [PersistedAPIDay], layout: LayoutState = LayoutState(), hasMainKey: Bool = true
    ) {
        self.init(
            isRefreshing: isRefreshing || !dataStore.refreshingProviderIDs.isEmpty,
            supportsResetSync: true,
            hasMainKey: hasMainKey,
            accounts: LossyArray(accounts.filter(\.isEnabled).map { account in
                let item = signIns.item(of: account.id)
                var snapshot = dataStore.snapshots[account.cardID]
                // It is what a device needs to use a reset, which it does only with a sign-in of its own.
                if item == nil {
                    snapshot?.resetGrants = nil
                    snapshot?.zaiResets = nil
                }
                let identity = identities[account]
                    ?? account.antigravityProfile.flatMap { SharedAccount.identity(of: .antigravity($0), kind: .antigravity, organization: nil) }
                return SharedAccount(
                    id: account.cardID, kind: account.kind, label: account.label, organization: account.organization,
                    domain: account.domain, identity: identity, item: item,
                    problem: dataStore.problem(for: account.cardID),
                    refreshGeneration: dataStore.refreshGenerations[account.cardID],
                    resetsGeneration: dataStore.providersByID[account.cardID]?.resetsRefreshGeneration,
                    snapshot: snapshot
                )
            }),
            apiHistory: LossyArray(apiHistory), layout: layout
        )
    }

    func encoded() -> Data? {
        do {
            return try JSONEncoder().encode(self)
        } catch {
            AppLog.error(.refresh, "could not encode the limits for another device: \(error.logDescription)")
            return nil
        }
    }
}
