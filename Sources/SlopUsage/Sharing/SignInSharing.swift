import Foundation
import Observation
#if os(iOS) && !WIDGETS
import UIKit
#endif

/// Keeps the accounts the same on the user's Macs and iPhones, sign-ins included, so each checks the limits
/// itself with the others off. Any machine that is on passes the newest along, sealed; see `SignInShelf`.
@MainActor
@Observable
final class SignInSharing {
    enum State: Equatable {
        case off
        /// Finding out whether another device shares already.
        case asking
        /// Another device has to approve this one.
        case waiting
        case on
    }

    /// Where the other machines answer, and this one when it is a computer.
    struct Network: Sendable {
        var own: String?
        var others: [String] = []
        /// The others that are the user's own for certain, so their key can be trusted.
        var trusted: [String] = []

        /// What Tailscale says on a computer.
        @Sendable static func tailscale() async -> Network {
            let status = await Task.detached { Tailscale.status() }.value
            let others = status?.peers.filter(\.isOnline) ?? []
            return Network(own: status?.own?.host, others: others.map(\.host), trusted: others.filter { $0.isTagged != true }.map(\.host))
        }
    }

    /// What this device last agreed on with the others about one account.
    private struct Known: Codable {
        var account: UUID
        var label: String
        var labelAt: Int64
        var fingerprint: String
        var signInAt: Int64
        /// Another device signed in to it, so it goes when this one stops sharing.
        var isFromOthers = false
    }

    static let enabledKey = "signInSharingEnabled"
    static let knownKey = "signInSharingKnown"
    /// The user turned it on, and it waits for Tailscale or for another device's approval.
    static let wantedKey = "signInSharingWanted"
    static let ownHostKey = "signInSharingOwnHost"
    static let mainHostKey = "signInSharingMainHost"

    /// Reads the shared item-ID -> local Account UUID map without needing Keychain access (used by iOS widgets).
    static func knownAccountIDs(in defaults: UserDefaults) -> [String: UUID] {
        guard let data = defaults.data(forKey: knownKey),
              let entries = try? JSONDecoder().decode([String: Known].self, from: data) else { return [:] }
        return entries.mapValues(\.account)
    }

    private(set) var state = State.off
    /// Why turning it on failed.
    private(set) var problem: String?
    /// The devices waiting for the user's approval here.
    var requests: [JoinRequest] = []
    /// What the code on screen lets one iPhone join with.
    var code: (text: String, until: Date)?

    /// The machine that checks the limits for every device. Nil when each checks its own.
    private(set) var main: MainMachine?
    /// Why the last choice of one failed.
    var mainProblem: String?
    var isChoosingMain = false

    /// Where this computer answers. Nil on an iPhone and until it is known.
    private(set) var own: String?
    /// Last persisted `own` host from a previous launch, so non-main devices don't block first `/v1/limits` behind `sync()`.
    @ObservationIgnored private(set) var knownOwnHost: String?
    /// False until the first look at the network, which is when `own` is known.
    @ObservationIgnored private(set) var hasLooked = false

    var isOn: Bool { state == .on }
    /// Called with the card ID of an account that got another device's sign-in.
    @ObservationIgnored var didAdopt: (String) -> Void = { _ in }
    @ObservationIgnored var didAsk: (JoinRequest) -> Void = { _ in }
    /// Called when it changes which accounts here are the same as the others'.
    @ObservationIgnored var didMatch: () -> Void = {}
    /// Called when the user chose another main machine, or none.
    @ObservationIgnored var didChooseMain: () -> Void = {}
    @ObservationIgnored var approved: [String: String] = [:]
    @ObservationIgnored var denied: Set<String> = []

    @ObservationIgnored let accounts: AccountStore
    @ObservationIgnored private let shelf: SignInShelf
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keys: SharingKeyStore
    @ObservationIgnored private let network: @Sendable () async -> Network
    @ObservationIgnored let fetch: MachineDirectory.Fetch
    @ObservationIgnored let pause: @Sendable (TimeInterval) async -> Void
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored private(set) var key: SharingKey?
    @ObservationIgnored private var known: [String: Known]
    @ObservationIgnored private var joining: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var next: Task<Void, Never>?
    /// Who answered the last exchange, this computer included.
    @ObservationIgnored private var answering: [String] = []
    /// Names this device in a claim.
    @ObservationIgnored private let device = UUID().uuidString

    init(
        accounts: AccountStore, shelf: SignInShelf, defaults: UserDefaults, keys: SharingKeyStore = .keychain,
        network: @escaping @Sendable () async -> Network, fetch: @escaping MachineDirectory.Fetch = MachineDirectory.download,
        now: @escaping () -> Date = Date.init,
        pause: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.accounts = accounts
        self.shelf = shelf
        self.defaults = defaults
        self.keys = keys
        self.network = network
        self.fetch = fetch
        self.now = now
        self.pause = pause
        knownOwnHost = defaults.string(forKey: Self.ownHostKey)
        known = defaults.data(forKey: Self.knownKey).flatMap { try? JSONDecoder().decode([String: Known].self, from: $0) } ?? [:]
        accounts.didRemove = { [weak self] in self?.shareRemoval(of: $0) }
        shelf.didReceive = { [weak self] in Task { @MainActor in await self?.sync() } }
        guard defaults.bool(forKey: Self.enabledKey) else { return }
        do {
            key = try keys.load().flatMap(SharingKey.init(data:))
            state = key == nil ? .off : .on
            readMain()
        } catch {
            AppLog.error(.auth, "could not read the sharing key: \(error.logDescription)")
        }
    }

    // MARK: Turning it on and off

    /// Joins the devices that share already, once one of them approves. The first device just starts.
    func turnOn() {
        guard state == .off else { return }
        defaults.set(true, forKey: Self.wantedKey)
        join(startsAlone: true) { [network] in
            let network = await network()
            // Without a network nobody can say whether they share already.
            return network.own == nil ? nil : network.trusted
        }
    }

    /// Goes on with turning it on where Tailscale was off or the app quit before another device approved.
    func resume() {
        if state == .off, problem == nil, defaults.bool(forKey: Self.wantedKey) { turnOn() }
    }

    /// The accounts that go when this device stops sharing.
    var borrowed: [UUID] { isOn ? known.values.filter(\.isFromOthers).map(\.account) : [] }

    /// Joins the computer whose code was scanned or whose address was typed.
    func join(_ host: String, code: String?) {
        join(startsAlone: false, code: code) { [host] }
    }

    /// The accounts signed in to on this device stay. Those that came from the others go, or both sides would
    /// renew one sign-in without telling each other.
    func turnOff() {
        let borrowed = borrowed
        joining?.cancel()
        joining = nil
        problem = nil
        state = .off
        code = nil
        requests = []
        defaults.set(false, forKey: Self.enabledKey)
        defaults.set(false, forKey: Self.wantedKey)
        defaults.removeObject(forKey: Self.mainHostKey)
        if let key { shelf.forget(key.group) }
        key = nil
        main = nil
        mainProblem = nil
        remember([:])
        do {
            try keys.delete()
        } catch {
            AppLog.error(.auth, "could not delete the sharing key: \(error.logDescription)")
        }
        for account in borrowed { try? accounts.remove(account) }
    }

    private func join(startsAlone: Bool, code: String? = nil, asking hosts: @escaping @Sendable () async -> [String]?) {
        joining?.cancel()
        problem = nil
        if !isOn { state = .asking }
        joining = Task {
            guard let hosts = await hosts() else {
                if !Task.isCancelled, !isOn { state = .off }
                return
            }
            let answer = await ask(hosts, code: code)
            guard !Task.isCancelled else { return }
            switch answer {
            case .key(let key): start(with: key)
            case .nobody where startsAlone: start(with: SharingKey())
            case .denied:
                defaults.set(false, forKey: Self.wantedKey)
                problem = String(localized: "Your other device didn’t approve this one.")
                if !isOn { state = .off }
            case .nobody: if !isOn { state = .off }
            }
        }
    }

    func setWaiting() { if !isOn { state = .waiting } }

    @discardableResult
    func start(with key: SharingKey) -> Bool {
        do {
            try keys.save(key.data)
        } catch {
            AppLog.error(.auth, "could not save the sharing key: \(error.logDescription)")
            problem = error.localizedDescription
            if !isOn { state = .off }
            return false
        }
        if self.key != key {
            if let old = self.key { shelf.forget(old.group) }
            remember([:])
        }
        self.key = key
        defaults.set(true, forKey: Self.enabledKey)
        state = .on
        Task { await sync() }
        return true
    }

    // MARK: Renewing a sign-in

    /// A provider takes a renewal only once, so before this device renews it takes the newest sign-in from the
    /// others and claims the renewal. With no other device in reach it goes ahead.
    func willRenew(_ account: Account) async {
        guard isOn, account.canShareSignIn else { return }
        for _ in 0..<10 {
            let before = known.first { $0.value.account == account.id }?.value.fingerprint
            await sync()
            guard isOn, let (id, current) = known.first(where: { $0.value.account == account.id }) else { return }
            if let before, current.fingerprint != before { return }
            if await claim(id) { return }
            // Another device is renewing it, and its answer is a moment away.
            await pause(.random(in: 1...3))
        }
    }

    /// The machine every device picks when they reach the same ones.
    private func claim(_ id: String) async -> Bool {
        guard let key, let host = answering.min() else { return true }
        let claim = SignInShelf.Claim(id: id, holder: device)
        if host == own { return shelf.claim(claim, in: key.group) }
        return await exchange(.init(group: key.group, claim: claim), with: host)?.isGranted ?? true
    }

    // MARK: Sharing

    /// Brings this device and every machine in reach to the same state. A call during one waits for the next.
    func sync() async {
        if let next { return await next.value }
        let previous = running
        let task = Task {
            await previous?.value
            next = nil
            await run()
        }
        next = task
        running = task
        await task.value
    }

    private func run() async {
        guard isOn else { return }
        // A renewed sign-in goes on the shelf before anything can interrupt it. For accounts that are new here,
        // what the others have comes first: one they share already is not new.
        await reconcile(onlyKnown: true)
        await exchangeWithAll()
        for _ in 0..<3 {
            guard await reconcile(), await exchangeWithAll() else { break }
        }
        readMain()
    }

    private func readMain() {
        guard let key else { return }
        let choice: MainChoice? = shelf.items(in: key.group)[key.mainID].flatMap { key.open($0, id: key.mainID) }
        if let host = choice?.machine?.host {
            if defaults.string(forKey: Self.mainHostKey) != host { defaults.set(host, forKey: Self.mainHostKey) }
        } else if defaults.object(forKey: Self.mainHostKey) != nil {
            defaults.removeObject(forKey: Self.mainHostKey)
        }
        guard main != choice?.machine else { return }
        main = choice?.machine
        didChooseMain()
    }

    /// Puts the choice where every device finds it.
    func keep(_ machine: MainMachine?) {
        guard let key else { return }
        put(MainChoice(machine: machine), id: key.mainID, over: shelf.items(in: key.group)[key.mainID], at: Int64(now().timeIntervalSince1970 * 1_000), with: key)
        readMain()
    }

    /// Tells one machine about the choice alone.
    func mainRequest() -> SignInShelf.Request? {
        guard let key else { return nil }
        return .init(group: key.group, items: shelf.items(in: key.group).filter { $0.key == key.mainID })
    }

    /// Swaps the newer items with every machine in reach. True when something new came in.
    @discardableResult
    private func exchangeWithAll() async -> Bool {
        guard let key else { return false }
        let network = await network()
        own = network.own
        if let host = network.own, host != knownOwnHost {
            knownOwnHost = host
            defaults.set(host, forKey: Self.ownHostKey)
        }
        hasLooked = true
        let items = shelf.items(in: key.group)
        let request = SignInShelf.Request(group: key.group, have: items.mapValues(\.version))
        let replies = await withTaskGroup(of: (String, SignInShelf.Reply)?.self) { group in
            for host in Set(network.others) {
                group.addTask { [fetch] in
                    guard let reply = await Self.exchange(request, with: host, fetch: fetch) else { return nil }
                    if !reply.missing.isEmpty {
                        let missing = items.filter { reply.missing.contains($0.key) }
                        _ = await Self.exchange(.init(group: request.group, have: request.have, items: missing), with: host, fetch: fetch)
                    }
                    return (host, reply)
                }
            }
            var replies: [(String, SignInShelf.Reply)] = []
            for await case let reply? in group { replies.append(reply) }
            return replies
        }
        answering = replies.map(\.0) + (own.map { [$0] } ?? [])
        return replies.reduce(false) { shelf.store($1.1.items, in: key.group) || $0 }
    }

    private func exchange(_ request: SignInShelf.Request, with host: String) async -> SignInShelf.Reply? {
        await Self.exchange(request, with: host, fetch: fetch)
    }

    nonisolated static func exchange(
        _ request: SignInShelf.Request, with host: String, fetch: MachineDirectory.Fetch
    ) async -> SignInShelf.Reply? {
        guard let body = try? JSONEncoder().encode(request),
              let request = MachineDirectory.request(host: host, path: MachineServer.shelfPath, body: body, timeout: 4),
              let answer = await fetch(request), answer.status == 200 else { return nil }
        return try? JSONDecoder().decode(SignInShelf.Reply.self, from: answer.body)
    }

    /// Puts this device's changes on the shelf, and the others' changes into its accounts. True when the others
    /// have something to learn.
    @discardableResult
    private func reconcile(onlyKnown: Bool = false) async -> Bool {
        let shared = accounts.accounts.filter(\.canShareSignIn)
        let credentials = await credentials(of: shared.map(\.id))
        guard isOn, let key else { return false }
        let items = shelf.items(in: key.group)
        var others = items.reduce(into: [String: SharedSignIn]()) { $0[$1.key] = key.open($1.value, id: $1.key) }
        var known = known
        var ids = Dictionary(known.map { ($0.value.account, $0.key) }, uniquingKeysWith: { first, _ in first })
        let time = Int64(now().timeIntervalSince1970 * 1_000)

        for account in shared {
            // One that can't be read now, or that changed meanwhile, waits for the next time.
            guard let credential = credentials[account.id],
                  let current = accounts.accounts.first(where: { $0.id == account.id }) else { continue }
            guard !onlyKnown || ids[account.id] != nil else { continue }
            let id = ids[account.id] ?? key.itemID(kind: account.kind, organization: account.organization, credential: credential, account: account.id)
            // Two accounts can't be one item. A second one with the same sign-in stays on this device.
            guard known[id]?.account ?? account.id == account.id else { continue }
            let other = others.removeValue(forKey: id)
            var mine = known[id] ?? Known(account: account.id, label: current.label, labelAt: 0, fingerprint: credential.fingerprint, signInAt: 0)
            if known[id] == nil, other?.signIn.value == nil {
                // New to the others, or added again after it was removed.
                mine.labelAt = max(time, (other?.label.at ?? 0) + 1)
                mine.signInAt = max(time, (other?.signIn.at ?? 0) + 1)
            }
            if mine.label != current.label { (mine.label, mine.labelAt) = (current.label, max(time, mine.labelAt + 1)) }
            if mine.fingerprint != credential.fingerprint {
                (mine.fingerprint, mine.signInAt) = (credential.fingerprint, max(time, mine.signInAt + 1))
            }
            let merged = SharedSignIn(
                kind: account.kind, organization: account.organization, domain: account.domain, account: account.id, addedAt: account.addedAt,
                label: .init(value: mine.label, at: mine.labelAt), signIn: .init(value: credential, at: mine.signInAt)
            ).merged(with: other)
            if merged != other { put(merged, id: id, over: items[id], at: time, with: key) }

            guard merged.signIn.at > mine.signInAt else {
                mine.labelAt = merged.label.at
                mine.label = merged.label.value
                known[id] = mine
                ids[account.id] = id
                if merged.label.value != current.label { accounts.rename(account.id, to: merged.label.value) }
                continue
            }
            // Renewed, signed in again or removed on another device.
            guard (try? accounts.credential(for: account.id))?.fingerprint == credential.fingerprint else { continue }
            do {
                guard let newer = merged.signIn.value else {
                    known[id] = nil
                    remember(known)
                    try accounts.remove(account.id)
                    continue
                }
                if newer.fingerprint != credential.fingerprint { try accounts.credentialVault.save(newer, for: account.id) }
                known[id] = Known(account: account.id, label: merged.label.value, labelAt: merged.label.at, fingerprint: newer.fingerprint, signInAt: merged.signIn.at, isFromOthers: mine.isFromOthers)
                remember(known)
                if merged.label.value != current.label { accounts.rename(account.id, to: merged.label.value) }
                didAdopt(account.cardID)
            } catch {
                AppLog.error(.auth, "\(account.cardID) could not take over a shared sign-in: \(error.logDescription)")
            }
        }

        for (id, other) in others.sorted(by: { $0.value.addedAt < $1.value.addedAt }) where !onlyKnown {
            guard let credential = other.signIn.value else { continue }
            // Known, but its Keychain item couldn't be read just now.
            if let account = known[id]?.account, accounts.accounts.contains(where: { $0.id == account }) { continue }
            do {
                // The user may have added it here a moment ago; the next time finds them the same.
                try accounts.checkForDuplicate(credential, kind: other.kind, organization: other.organization)
                let account = try accounts.add(
                    kind: other.kind, label: other.label.value, organization: other.organization, domain: other.domain, credential: credential, id: other.account
                )
                known[id] = Known(account: account.id, label: account.label, labelAt: other.label.at, fingerprint: credential.fingerprint, signInAt: other.signIn.at, isFromOthers: true)
            } catch {
                AppLog.warn(.auth, "a shared \(other.kind.rawValue) account was not added: \(error.logDescription)")
            }
        }
        remember(known)
        return shelf.items(in: key.group) != items
    }

    /// What every device calls an account they share, whatever its ID on each.
    func item(of account: UUID) -> String? { known.first { $0.value.account == account }?.key }

    func account(of item: String) -> UUID? { known[item]?.account }

    /// True once a device removed the account, which one that was off or is slow to answer may still list.
    func isRemoved(_ item: String) -> Bool {
        guard let key, let held = shelf.items(in: key.group)[item], let signIn: SharedSignIn = key.open(held, id: item) else { return false }
        return signIn.signIn.value == nil
    }

    private func credentials(of ids: [UUID]) async -> [UUID: AccountCredential] {
        let vault = accounts.credentialVault
        return await Task.detached(priority: .utility) {
            ids.reduce(into: [:]) { $0[$1] = (try? vault.load($1)) ?? nil }
        }.value
    }

    private func shareRemoval(of account: Account) {
        guard let key, let (id, mine) = known.first(where: { $0.value.account == account.id }) else { return }
        let time = Int64(now().timeIntervalSince1970 * 1_000)
        let item = shelf.items(in: key.group)[id]
        known[id] = nil
        remember(known)
        put(SharedSignIn(
            kind: account.kind, organization: account.organization, domain: account.domain, account: account.id, addedAt: account.addedAt,
            label: .init(value: mine.label, at: mine.labelAt), signIn: .init(value: nil, at: max(time, mine.signInAt + 1))
        ), id: id, over: item, at: time, with: key)
        Task { await sync() }
    }

    private func put(_ value: some Encodable, id: String, over item: SignInShelf.Item?, at time: Int64, with key: SharingKey) {
        do {
            let version = max(time, (item?.version ?? 0) + 1)
            shelf.store([id: try key.seal(value, id: id, version: version)], in: key.group)
        } catch {
            AppLog.error(.auth, "could not seal what the devices share: \(error.logDescription)")
        }
    }

    private func remember(_ known: [String: Known]) {
        let isSame = known.mapValues(\.account) == self.known.mapValues(\.account)
        self.known = known
        defaults.set(try? JSONEncoder().encode(known), forKey: Self.knownKey)
        if !isSame { didMatch() }
    }
}

extension SignInSharing {
    /// Keeps an iPhone from putting the app to sleep between a renewal and telling the others about it.
    func holdAwake() -> @MainActor () -> Void {
        #if os(iOS) && !WIDGETS
        guard isOn else { return {} }
        let task = UIApplication.shared.beginBackgroundTask()
        return { UIApplication.shared.endBackgroundTask(task) }
        #else
        return {}
        #endif
    }
}
