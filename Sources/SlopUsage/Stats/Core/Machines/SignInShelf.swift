import Foundation

/// Holds the sign-ins the user's devices share, sealed with a key only those devices have, so a device gets
/// the newest ones from any machine that is on. It can't read them: it only knows which copy is newer.
final class SignInShelf: @unchecked Sendable {
    struct Item: Codable, Equatable, Sendable {
        let version: Int64
        let box: Data
    }

    /// Asks to be the only device that renews a sign-in for the next half minute.
    struct Claim: Codable, Sendable {
        let id: String
        let holder: String
    }

    struct Request: Codable, Sendable {
        var group: String
        /// The version the caller has of each item.
        var have: [String: Int64] = [:]
        /// The caller's newer items, by ID.
        var items: [String: Item] = [:]
        var claim: Claim?
    }

    struct Reply: Codable, Sendable {
        /// What the caller lacks or has an older copy of.
        var items: [String: Item] = [:]
        /// What the caller has and this machine lacks or has an older copy of.
        var missing: [String] = []
        var isGranted: Bool?
    }

    private struct Group: Codable {
        var items: [String: Item] = [:]
        var usedAt = Date()
    }

    static let largestBox = 64 * 1_024
    static let mostItems = 256
    static let mostGroups = 4
    static let claimLasts: TimeInterval = 30

    /// Called after another machine brought something new, on the thread it came in on.
    var didReceive: (@Sendable () -> Void)? {
        get { lock.withLock { receive } }
        set { lock.withLock { receive = newValue } }
    }

    private let fileURL: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var receive: (@Sendable () -> Void)?
    private var claims: [String: (holder: String, until: Date)] = [:]
    private lazy var groups: [String: Group] = (try? Data(contentsOf: fileURL))
        .flatMap { try? JSONDecoder().decode([String: Group].self, from: $0) } ?? [:]

    init(fileURL: URL = StatsStoragePaths.signInShelfURL(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.now = now
    }

    func items(in group: String) -> [String: Item] { lock.withLock { groups[group]?.items ?? [:] } }

    /// Takes the items newer than its own. True when there was one.
    @discardableResult
    func store(_ items: [String: Item], in group: String) -> Bool { lock.withLock { take(items, in: group) } }

    func forget(_ group: String) {
        lock.withLock {
            guard groups.removeValue(forKey: group) != nil else { return }
            save()
        }
    }

    /// True for the one device that may renew the item now.
    func claim(_ claim: Claim, in group: String) -> Bool {
        lock.withLock {
            let time = now()
            claims = claims.filter { $0.value.until > time }
            let key = "\(group)/\(claim.id)"
            guard claims[key].map({ $0.holder == claim.holder }) ?? (claims.count < Self.mostItems) else { return false }
            claims[key] = (claim.holder, time.addingTimeInterval(Self.claimLasts))
            return true
        }
    }

    /// Answers another machine's exchange. Nil when it isn't one.
    func answer(_ body: Data) -> Data? {
        guard let request = try? JSONDecoder().decode(Request.self, from: body), Self.isID(request.group) else { return nil }
        let isNew = store(request.items, in: request.group)
        let own = items(in: request.group)
        var reply = Reply()
        reply.items = own.filter { $0.value.version > max(request.have[$0.key] ?? .min, request.items[$0.key]?.version ?? .min) }
        reply.missing = request.have.filter { $0.value > own[$0.key]?.version ?? .min }.map(\.key)
        reply.isGranted = request.claim.map { claim($0, in: request.group) }
        if isNew { didReceive?() }
        return try? JSONEncoder().encode(reply)
    }

    private func take(_ items: [String: Item], in name: String) -> Bool {
        var group = groups[name] ?? Group()
        var isNew = false
        for (id, item) in items where Self.isID(id) && item.box.count <= Self.largestBox && item.version > group.items[id]?.version ?? .min {
            guard group.items[id] != nil || group.items.count < Self.mostItems else { continue }
            group.items[id] = item
            isNew = true
        }
        guard isNew else { return false }
        group.usedAt = now()
        groups[name] = group
        // A key the user stopped using leaves its group behind.
        while groups.count > Self.mostGroups, let oldest = groups.min(by: { $0.value.usedAt < $1.value.usedAt }) { groups[oldest.key] = nil }
        save()
        return true
    }

    private func save() {
        do {
            try StatsStoragePaths.ensureParentDirectory(for: fileURL)
            try JSONEncoder().encode(groups).write(to: fileURL, options: .atomic)
        } catch {
            AppLog.warn(.cache, "saving the shared sign-ins failed: \(error.logDescription)")
        }
    }

    /// A SHA-256 in hexadecimal.
    private static func isID(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 || UInt8(ascii: "a")...UInt8(ascii: "f") ~= $0 }
    }
}
