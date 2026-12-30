#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// What a Mac tells the user's iPhone about its accounts: their last readings and where each belongs.
/// It carries account names, and never a sign-in or a key.
struct SharedLimits: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = Self.currentVersion
    /// A read of the accounts is under way, so newer limits follow in a moment.
    var isRefreshing = false
    var accounts: LossyArray<SharedAccount>
    /// Daily usage the providers reported to the Mac, for Stats.
    var apiHistory: LossyArray<PersistedAPIDay>
    /// The Mac's order and hidden rows. An iPhone starts with them, then keeps its own.
    var layout: LayoutState
}

struct SharedAccount: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let kind: ProviderKind
    let label: String
    var organization: String?
    var domain: String?
    /// Tells an iPhone that signs in to the same account not to list it twice.
    var identity: String?
    /// What the devices that share sign-ins call the account. Unlike `identity`, the Mac always has it at hand.
    var item: String?
    /// Why the account needs the user, in the Mac's language.
    var problem: String?
    var snapshot: ProviderSnapshot?

    var provider: Provider {
        Provider(
            id: id, kind: kind, accountLabel: label, organization: organization, domain: domain,
            antigravityProfileID: snapshot?.antigravityProfileID, isFromMac: true
        )
    }

    /// The same for one sign-in on every device, and of no use to anyone who doesn't have it already.
    static func identity(of credential: AccountCredential, kind: ProviderKind, organization: String?) -> String? {
        guard let name = organization?.lowercased() ?? credential.identity else { return nil }
        return SHA256.hash(data: Data("\(kind.rawValue)|\(name)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Skips the entries this version can't read, such as an account of a provider added later.
struct LossyArray<Element: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    var elements: [Element]

    private struct Entry: Decodable {
        let value: Element?
        init(from decoder: Decoder) { value = try? Element(from: decoder) }
    }

    init(_ elements: [Element]) { self.elements = elements }

    init(from decoder: Decoder) throws {
        elements = try [Entry](from: decoder).compactMap(\.value)
    }

    func encode(to encoder: Encoder) throws { try elements.encode(to: encoder) }
}

/// Reads who each account belongs to, away from the main actor: the Keychain can keep a read waiting.
@MainActor
final class AccountIdentities {
    private var known: [UUID: String] = [:]

    subscript(account: Account) -> String? { known[account.id] }

    /// Reads the accounts not read yet. True when it learned something.
    @discardableResult
    func update(for accounts: [Account], vault: any CredentialVault) async -> Bool {
        let missing = accounts.filter { known[$0.id] == nil && $0.hub == nil }
        guard !missing.isEmpty else { return false }
        let found = await Task.detached(priority: .utility) {
            missing.compactMap { account -> (UUID, String)? in
                guard let credential = account.antigravityProfile.map(AccountCredential.antigravity) ?? (try? vault.load(account.id)),
                      let identity = SharedAccount.identity(of: credential, kind: account.kind, organization: account.organization)
                else { return nil }
                return (account.id, identity)
            }
        }.value
        for (id, identity) in found { known[id] = identity }
        return !found.isEmpty
    }

    /// A new sign-in can be another account's.
    func forget(_ id: UUID) { known[id] = nil }
}
