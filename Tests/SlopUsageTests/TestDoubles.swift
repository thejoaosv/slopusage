import XCTest
#if canImport(os)
import os
#endif
@testable import SlopUsage

// What the tests of the shared limit code need, which also run on Linux and Windows.

final class RoutingHTTPClient: HTTPClient, @unchecked Sendable {
    private let requestsLock = OSAllocatedUnfairLock(initialState: [HTTPRequest]())
    var requests: [HTTPRequest] { requestsLock.withLock { $0 } }
    private let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse

    init(handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requestsLock.withLock { $0.append(request) }
        return try await handler(request)
    }
}

extension HTTPResponse {
    static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: headers, body: Data(text.utf8))
    }

    /// A response with no body.
    static func status(_ status: Int, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: headers, body: Data())
    }
}

extension HTTPRequest {
    /// Claude's hourly reset-grants check, which shares the usage endpoint's path.
    var isClaudeResetGrantsCheck: Bool { url.query?.contains("cedar_ember=1") == true }

    /// The body as a JSON object, or nil when there is none or it is something else.
    var jsonBody: [String: Any]? {
        body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The fields of a form-encoded body.
    var formFields: [String: String] {
        guard
            let body = body.flatMap({ String(data: $0, encoding: .utf8) }),
            let items = URLComponents(string: "https://example.invalid/?\(body)")?.queryItems
        else { return [:] }
        return Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { _, last in last })
    }
}

/// An unsigned JWT carrying `payload`.
func unsignedJWT(_ payload: String) -> String {
    let encoded = Data(payload.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "eyJhbGciOiJub25lIn0.\(encoded).signature"
}

final class TestClock: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Date.distantPast)

    init(_ value: Date) { set(value) }

    var now: Date { lock.withLock { $0 } }

    func set(_ value: Date) { lock.withLock { $0 = value } }
}

final class TestSwitch<Value: Sendable>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    init(_ value: Value) { lock = OSAllocatedUnfairLock(initialState: value) }

    var value: Value {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}

@MainActor
final class StubRuntime: ProviderRuntime {
    let provider: Provider
    let widgetDescriptors: [WidgetDescriptor]
    var answer: @MainActor (Int) async -> Result<ProviderSnapshot, RefreshFailure>
    private(set) var refreshCount = 0

    init(provider: Provider, descriptors: [WidgetDescriptor], answer: @escaping @MainActor (Int) async -> Result<ProviderSnapshot, RefreshFailure>) {
        self.provider = provider
        self.widgetDescriptors = descriptors
        self.answer = answer
    }

    convenience init(provider: Provider, descriptors: [WidgetDescriptor], snapshot: ProviderSnapshot) {
        self.init(provider: provider, descriptors: descriptors) { _ in .success(snapshot) }
    }

    convenience init(provider: Provider, descriptors: [WidgetDescriptor], lines: [MetricLine]) {
        self.init(provider: provider, descriptors: descriptors, snapshot: ProviderSnapshot(provider: provider, plan: nil, lines: lines))
    }

    convenience init(provider: Provider, descriptors: [WidgetDescriptor], failure: RefreshFailure) {
        self.init(provider: provider, descriptors: descriptors) { _ in .failure(failure) }
    }

    convenience init(provider: Provider, descriptors: [WidgetDescriptor], results: [Result<ProviderSnapshot, RefreshFailure>]) {
        self.init(provider: provider, descriptors: descriptors) { results[min($0, results.count - 1)] }
    }

    func refresh() async -> Result<ProviderSnapshot, RefreshFailure> {
        defer { refreshCount += 1 }
        return await answer(refreshCount)
    }
}

extension Result where Success == ProviderSnapshot, Failure == RefreshFailure {
    var failure: RefreshFailure? {
        if case .failure(let failure) = self { failure } else { nil }
    }
}

extension AccountProviderRuntime {
    /// A runtime for a new account whose credential sits in its own in-memory vault.
    static func forTesting(
        _ kind: ProviderKind,
        label: String = "Work",
        credential: AccountCredential,
        http: any HTTPClient,
        now: @escaping () -> Date = Date.init
    ) throws -> AccountProviderRuntime {
        let account = Account(kind: kind, label: label)
        let vault = InMemoryCredentialVault()
        try vault.save(credential, for: account.id)
        return AccountProviderRuntime(account: account, vault: vault, http: http, now: now)
    }
}

extension WidgetDataStore {
    static func forTesting(
        _ runtimes: [ProviderRuntime],
        registry: WidgetRegistry? = nil,
        defaults: UserDefaults,
        now: @escaping () -> Date = Date.init,
        providerRefreshTimeout: TimeInterval = WidgetDataStore.defaultProviderRefreshTimeout,
        // None by default: their waits are real time and would outlive the test, so an offline failure counts at once.
        offlineRetryDelays: [TimeInterval] = []
    ) -> WidgetDataStore {
        WidgetDataStore(
            registry: registry ?? .from(runtimes),
            providers: runtimes,
            defaults: defaults,
            now: now,
            providerRefreshTimeout: providerRefreshTimeout,
            offlineRetryDelays: offlineRetryDelays
        )
    }
}

extension XCTestCase {
    /// A store whose one account has reported `lines`.
    @MainActor
    func refreshedStore(_ provider: Provider, _ descriptors: [WidgetDescriptor], lines: [MetricLine]) async -> WidgetDataStore {
        let runtime = StubRuntime(provider: provider, descriptors: descriptors, lines: lines)
        let store = WidgetDataStore.forTesting([runtime], defaults: isolatedDefaults())
        await store.refreshAll()
        return store
    }
}

/// An in-memory vault a test can intercept: a hook runs before its operation, and may throw or block.
final class HookedVault: CredentialVault, @unchecked Sendable {
    typealias Hook = @Sendable (AccountCredential?) throws -> Void
    let onLoad = TestSwitch<Hook?>(nil)
    let onSave = TestSwitch<Hook?>(nil)
    let onUpdate = TestSwitch<Hook?>(nil)
    let onDelete = TestSwitch<Hook?>(nil)
    private let stored = InMemoryCredentialVault()

    func load(_ id: UUID) throws -> AccountCredential? {
        try onLoad.value?(nil)
        return try stored.load(id)
    }

    func save(_ credential: AccountCredential, for id: UUID) throws {
        try onSave.value?(credential)
        try stored.save(credential, for: id)
    }

    func update(_ credential: AccountCredential, for id: UUID) throws {
        try onUpdate.value?(credential)
        try stored.update(credential, for: id)
    }

    func delete(_ id: UUID) throws {
        try onDelete.value?(nil)
        try stored.delete(id)
    }
}

/// The smallest usage answers, for tests that need a read to succeed and care about nothing in it.
enum ProviderFixtures {
    static let claudeUsage = #"{"five_hour":{"utilization":42,"resets_at":"2099-01-01T00:00:00.000Z"}}"#
    static let openCodeUsage = #"{"usage":{"rolling":{"percent":12,"resetsAt":"2026-07-12T13:30:00Z"},"weekly":{"percent":8,"resetsAt":"2026-07-13T00:00:00Z"},"monthly":{"percent":40,"resetsAt":"2026-08-04T11:18:32Z"}}}"#
}

/// A stored account list with a Claude account and an entry of a kind this build does not have, with a
/// field this build does not know, as a build with another provider would save it.
enum StoredAccountList {
    static let claude = Account(
        id: UUID(uuidString: "8AD3B217-0000-4000-8000-000000000000")!,
        kind: .claude,
        label: "Work",
        addedAt: Date(timeIntervalSinceReferenceDate: 0)
    )
    static let futureEntry = #"{"id":"F00DF00D-0000-4000-8000-000000000000","kind":"future-provider","label":"Future","seats":[{"id":1}],"addedAt":1}"#
    static let data = Data((#"[{"id":"8AD3B217-0000-4000-8000-000000000000","kind":"claude","label":"Work","addedAt":0},"# + futureEntry + "]").utf8)
}

extension XCTestCase {
    func isolatedDefaults() -> UserDefaults {
        let suite = "\(type(of: self)).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    /// An account store on its own defaults suite, with in-memory vaults.
    @MainActor
    func makeAccountStore(vault: any CredentialVault = InMemoryCredentialVault()) -> AccountStore {
        AccountStore(defaults: isolatedDefaults(), vault: vault, hubKeys: InMemoryHubKeyVault())
    }
}

@MainActor
extension XCTestCase {
    func waitUntil(
        timeout: Duration = .seconds(2), _ condition: @MainActor () -> Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// A response the test holds open until it calls `release()`.
actor HeldResponse {
    private var released = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var arrived = false
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []

    func hold() async {
        arrived = true
        for waiter in arrivalWaiters { waiter.resume() }
        arrivalWaiters = []
        guard !released else { return }
        await withCheckedContinuation { held.append($0) }
    }

    func waitUntilHeld() async {
        guard !arrived else { return }
        await withCheckedContinuation { arrivalWaiters.append($0) }
    }

    func release() {
        released = true
        for continuation in held { continuation.resume() }
        held = []
    }
}
