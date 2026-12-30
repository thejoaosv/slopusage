import Foundation

// What the app's own code asks for that Linux and Windows don't have. iOS/Shared does the same for the iPhone.

/// The tool speaks English only.
struct LocalizedStringResource: ExpressibleByStringInterpolation, Sendable, Hashable {
    let key: String
    init(stringLiteral value: String) { key = value }
    var english: String { key }
}

extension String {
    init(localized resource: LocalizedStringResource) { self = resource.key }
    var localized: String { self }
}

protocol UserFacingError: LocalizedError {
    var message: LocalizedStringResource { get }
}

extension UserFacingError {
    var errorDescription: String? { message.english }
}

extension Error {
    var logDescription: String { (self as? UserFacingError)?.message.english ?? localizedDescription }
}

#if !canImport(os)
final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State

    init(initialState: State) { state = initialState }

    func withLock<Result>(_ body: (inout State) throws -> Result) rethrows -> Result {
        try lock.withLock { try body(&state) }
    }
}
#endif

/// Antigravity's sign-ins stay on the computer they were made on.
struct AntigravityCLI: Sendable {
    func usage(profile: UUID) async throws -> Data { throw ProviderError.unavailable("Antigravity isn't checked on this machine.") }
    func remove(profile: UUID) throws {}
    func accept(_ profile: UUID) throws {}
}

/// A hub's logins aren't shared either.
enum CLIProxyHubClient {
    static let tokenPlaceholder = "$TOKEN$"
}

enum HubRefusal {
    case noToken
    func error(host: String, upstream: String?) -> ProviderError { .invalidResponse }
}

/// The app's reads its saved limits for the Mac's own command.
enum UsageReader {
    static func select(_ providers: [Provider], matching providerID: String?) throws -> [Provider] { providers }
}

#if !canImport(Security)
typealias KeychainCredentialVault = InMemoryCredentialVault
typealias KeychainHubKeyVault = InMemoryHubKeyVault

extension SharingKeyStore {
    static var keychain: SharingKeyStore { .memory() }
}
#endif
