import Foundation

/// An account the user's Mac signs in to. The iPhone shows what the Mac last read and never signs in itself.
@MainActor
final class RemoteAccountRuntime: ProviderRuntime {
    private(set) var account: SharedAccount
    private let link: PhoneLink
    private var isForced = false

    init(account: SharedAccount, link: PhoneLink) {
        self.account = account
        self.link = link
    }

    var provider: Provider { account.provider }

    /// One runtime per account the Mac shares, keeping those that still fit.
    static func make(from link: PhoneLink, reusing existing: [any ProviderRuntime]) -> [RemoteAccountRuntime] {
        let known = Dictionary(existing.compactMap { $0 as? RemoteAccountRuntime }.map { ($0.account.id, $0) }, uniquingKeysWith: { first, _ in first })
        return link.accounts.map { account in
            guard let runtime = known[account.id], runtime.link === link else { return RemoteAccountRuntime(account: account, link: link) }
            runtime.account = account
            return runtime
        }
    }

    /// The store calls this before a refresh the user asked for.
    func forgetHourlyReads() { isForced = true }

    func refresh() async -> Result<ProviderSnapshot, RefreshFailure> {
        let forced = isForced
        isForced = false
        await link.refresh(forced: forced)
        account = link.account(account.id) ?? account
        return Self.reading(of: account)
    }

    /// The Mac's last reading. When the Mac is off it only grows old, which its date shows.
    static func reading(of account: SharedAccount) -> Result<ProviderSnapshot, RefreshFailure> {
        guard var snapshot = account.snapshot else {
            guard let problem = account.problem else { return .failure(RefreshFailure("Your Mac hasn’t read this account yet.", kind: .refused)) }
            return .failure(RefreshFailure(message: problem, kind: .refused, logMessage: "the Mac reports a problem"))
        }
        snapshot.notice = account.problem ?? snapshot.notice
        return .success(snapshot)
    }
}
