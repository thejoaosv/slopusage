#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(os)
import os
#endif

/// One account as the user's devices share it. Its name and its sign-in carry the time each last changed, and
/// the newer of each wins, so devices that were apart end up with the same.
struct SharedSignIn: Codable, Equatable, Sendable {
    struct Stamped<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
        var value: Value
        /// Milliseconds since 1970.
        var at: Int64

        func newer(than other: Self) -> Self { other.at >= at ? other : self }
    }

    let kind: ProviderKind
    var organization: String?
    var domain: String?
    /// The account's ID on the device that added it. The others use it too, so its place and settings fit.
    let account: UUID
    let addedAt: Date
    var label: Stamped<String>
    /// The sign-in's value is nil once the user removed the account.
    var signIn: Stamped<AccountCredential?>

    func merged(with other: SharedSignIn?) -> SharedSignIn {
        guard let other else { return self }
        var merged = other
        merged.label = label.newer(than: other.label)
        merged.signIn = signIn.newer(than: other.signIn)
        return merged
    }
}

/// The key the user's devices have in common. What it seals is AES-256-GCM over JSON, for the item and version
/// it was made for only. See "For developers" in docs/machines.md.
struct SharingKey: Equatable, Sendable {
    let data: Data

    init() { data = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    init?(data: Data) {
        guard data.count == 32 else { return nil }
        self.data = data
    }

    private var key: SymmetricKey { SymmetricKey(data: data) }

    /// What machines call the devices with this key. It doesn't give the key away.
    var group: String { hash("slopusage-group") }

    /// The shelf item that says which machine is the main one.
    var mainID: String { hash("slopusage-main") }

    /// The same item for the same account on every device, whichever added it first.
    func itemID(kind: ProviderKind, organization: String?, credential: AccountCredential, account: UUID) -> String {
        hash("\(kind.rawValue)|\(organization?.lowercased() ?? credential.identity ?? account.uuidString.lowercased())")
    }

    func seal(_ value: some Encodable, id: String, version: Int64) throws -> SignInShelf.Item {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let box = try AES.GCM.seal(encoder.encode(value), using: key, authenticating: Self.context(id, version))
        return SignInShelf.Item(version: version, box: box.combined!)
    }

    /// Nil for what another key sealed, and for an account of a provider this version doesn't know.
    func open<Value: Decodable>(_ item: SignInShelf.Item, id: String) -> Value? {
        guard let box = try? AES.GCM.SealedBox(combined: item.box),
              let data = try? AES.GCM.open(box, using: key, authenticating: Self.context(id, item.version)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(Value.self, from: data)
    }

    private static func context(_ id: String, _ version: Int64) -> Data { Data("\(id)|\(version)".utf8) }

    private func hash(_ text: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key).map { String(format: "%02x", $0) }.joined()
    }
}

/// Where a device keeps the sharing key.
struct SharingKeyStore: Sendable {
    var load: @Sendable () throws -> Data?
    var save: @Sendable (Data) throws -> Void
    var delete: @Sendable () throws -> Void

    #if canImport(Security)
    static let keychain: SharingKeyStore = {
        // A development build has a key of its own.
        let items = KeychainItems(service: "\(Bundle.main.bundleIdentifier ?? "com.thejoaosv.slopusage").sharing")
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        return SharingKeyStore(load: { try items.load(id) }, save: { try items.save($0, for: id) }, delete: { try items.delete(id) })
    }()
    #endif

    /// For sample data and tests.
    static func memory() -> SharingKeyStore {
        let key = OSAllocatedUnfairLock<Data?>(initialState: nil)
        return SharingKeyStore(load: { key.withLock { $0 } }, save: { data in key.withLock { $0 = data } }, delete: { key.withLock { $0 = nil } })
    }
}

extension AccountCredential {
    /// Changes with every new or renewed sign-in, and tells nothing about it.
    var fingerprint: String {
        let secret = switch self {
        case .oauth(let tokens): "\(tokens.accessToken)|\(tokens.refreshToken ?? "")"
        case .apiKey(let key): key
        case .antigravity(let profile): profile.id.uuidString
        }
        return SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension Account {
    /// Antigravity signs in through a command on one computer, and a hub's logins stay on the hub.
    var canShareSignIn: Bool { kind != .antigravity && hub == nil }
}
