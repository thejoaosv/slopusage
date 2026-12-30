import Foundation

/// The usage this machine offers. A request for it starts a new count when the last one is old, so an
/// idle machine does no work.
final class SharedUsageSource: @unchecked Sendable {
    struct Snapshot: Sendable {
        let body: Data
        /// Changes only when the usage does, so an unchanged count isn't sent again.
        let tag: String
    }

    private static let freshFor: TimeInterval = 2 * 60
    private let condition = NSCondition()
    private var snapshot: Snapshot?
    private var countedAt = Date.distantPast
    private var isCounting = false
    /// Starts a count in the background that ends in `publish`.
    private let count: @Sendable (SharedUsageSource) -> Void

    init(count: @escaping @Sendable (SharedUsageSource) -> Void) {
        self.count = count
    }

    func publish(_ records: [StatsRecord]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = try? encoder.encode(MachineUsage(records: records))
        condition.withLock {
            if let body { snapshot = Snapshot(body: body, tag: "\"\(MachineUsage.hash(body))\"") }
            countedAt = Date()
            isCounting = false
            condition.broadcast()
        }
    }

    /// The newest usage. When a count takes longer than `patience`, the previous one, or nil for the first.
    func latest(patience: TimeInterval) -> Snapshot? {
        let starts = condition.withLock {
            guard !isCounting, Date().timeIntervalSince(countedAt) > Self.freshFor else { return false }
            isCounting = true
            return true
        }
        if starts { count(self) }
        return condition.withLock {
            let deadline = Date().addingTimeInterval(patience)
            while isCounting, condition.wait(until: deadline) {}
            return snapshot
        }
    }
}

/// Answers the user's other machines over Tailscale, and nobody else.
///
/// It listens on this machine's Tailscale address only, and asks Tailscale who each caller is.
final class MachineServer: @unchecked Sendable {
    static let port: UInt16 = 47_613
    static let path = "/v1/usage"
    /// GET says which version runs here, and POST installs the newest release.
    static let updatePath = "/v1/update"
    /// The user's computers, for an iPhone, which can't ask Tailscale itself.
    static let machinesPath = "/v1/machines"
    /// GET gives the limits of the accounts on this Mac, and POST reads them again first.
    static let limitsPath = "/v1/limits"
    static let versionHeader = "SlopUsage-Version"
    /// Sent with every POST. A web page can't send it to another site, so it can't start anything here.
    static let updateHeader = "SlopUsage-Update"

    private let source: SharedUsageSource
    private let version: String
    /// Starts an update to the newest release, or returns false when this copy can't update itself.
    private let update: @Sendable () -> Bool
    /// The limits to share, or nil when there are none to share. Reads them again first when told to.
    private let limits: @Sendable (_ refreshing: Bool) -> Data?
    private let network: @Sendable () -> Tailscale.Status?
    /// A login to answer as well, for a tagged machine, which has no owner to compare with.
    private let allowedLogin: String?
    private let lock = NSLock()
    private var listener: TCPSocket?
    private var isStopped = false

    init(
        source: SharedUsageSource, version: String, allowedLogin: String? = nil,
        network: @escaping @Sendable () -> Tailscale.Status? = Tailscale.status,
        limits: @escaping @Sendable (_ refreshing: Bool) -> Data? = { _ in nil },
        update: @escaping @Sendable () -> Bool
    ) {
        self.source = source
        self.version = version
        self.update = update
        self.limits = limits
        self.network = network
        self.allowedLogin = allowedLogin
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "SlopUsage machine server"
        thread.start()
    }

    func stop() {
        lock.withLock {
            isStopped = true
            listener?.close()
            listener = nil
        }
    }

    /// Serves until `stop`. Waits for Tailscale when it isn't connected yet, as right after a restart.
    func run() {
        var failures = 0
        while !lock.withLock({ isStopped }) {
            guard let status = network(), let socket = TCPSocket.listen(address: status.address, port: Self.port) else {
                failures += 1
                Thread.sleep(forTimeInterval: failures < 10 ? 15 : 60)
                continue
            }
            let isCurrent = lock.withLock {
                guard !isStopped else { return false }
                listener = socket
                return true
            }
            guard isCurrent else { return socket.close() }
            failures = 0
            // shortcut: one caller at a time, enough for a person's machines. It also stays on this address, so
            // moving this machine to another Tailscale account needs a restart of SlopUsage.
            while let (connection, peer) = socket.accept() {
                connection.send(respond(to: Self.readHead(from: connection), isAllowed: {
                    Self.allows(Tailscale.owner(of: peer), on: status, allowedLogin: self.allowedLogin)
                }))
                connection.close()
            }
            lock.withLock {
                guard !isStopped else { return }
                listener?.close()
                listener = nil
            }
        }
    }

    static func allows(_ caller: Tailscale.Owner?, on status: Tailscale.Status, allowedLogin: String?) -> Bool {
        guard let caller else { return false }
        if let allowedLogin { return caller.login.lowercased() == allowedLogin.lowercased() }
        return !status.isTagged && caller.userID == status.userID
    }

    func respond(to head: String, isAllowed: () -> Bool) -> Data {
        let lines = head.components(separatedBy: "\r\n")
        // The caller's choice ends at whether to update: what is installed is always the newest release.
        let canPost = Self.header(Self.updateHeader, in: lines) != nil
        let isUpdate = canPost && lines[0].hasPrefix("POST \(Self.updatePath) ")
        let refreshesLimits = canPost && lines[0].hasPrefix("POST \(Self.limitsPath) ")
        guard isUpdate || refreshesLimits || lines[0].hasPrefix("GET "), Self.isAddressedHere(lines) else { return Self.response("400 Bad Request") }
        guard isAllowed() else { return Self.response("403 Forbidden") }
        if isUpdate { return response(update() ? "202 Accepted" : "501 Not Implemented") }
        if lines[0].hasPrefix("GET \(Self.updatePath) ") { return response("200 OK") }
        if refreshesLimits || lines[0].hasPrefix("GET \(Self.limitsPath) ") {
            return limits(refreshesLimits).map { response("200 OK", body: $0) } ?? response("501 Not Implemented")
        }
        if lines[0].hasPrefix("GET \(Self.machinesPath) ") {
            guard let status = network(), let body = try? JSONEncoder().encode((status.own.map { [$0] } ?? []) + status.peers) else {
                return response("503 Service Unavailable")
            }
            return response("200 OK", body: body)
        }
        guard lines[0].hasPrefix("GET \(Self.path) ") else { return response("404 Not Found") }
        guard let usage = source.latest(patience: 5) else { return response("503 Service Unavailable") }
        if Self.header("If-None-Match", in: lines) == usage.tag { return response("304 Not Modified", tag: usage.tag) }
        return response("200 OK", tag: usage.tag, body: usage.body)
    }

    private static func header(_ name: String, in lines: [String]) -> String? {
        let start = name.lowercased() + ":"
        return lines.dropFirst().first { $0.lowercased().hasPrefix(start) }
            .map { $0.dropFirst(start.count).trimmingCharacters(in: .whitespaces) }
    }

    /// Refuses other host names: a web page open on one of the user's machines could point its own name at
    /// this address to read the answer.
    private static func isAddressedHere(_ lines: [String]) -> Bool {
        let host = header("Host", in: lines)?.lowercased().split(separator: ":").first.map(String.init) ?? ""
        return host.hasSuffix(".ts.net") || host.split(separator: ".").compactMap { UInt8($0) }.count == 4
    }

    private static func readHead(from connection: TCPSocket) -> String {
        var head = Data()
        while head.count < 16_384, head.range(of: Data("\r\n\r\n".utf8)) == nil {
            let chunk = connection.receive(upTo: 4_096)
            guard !chunk.isEmpty else { break }
            head += chunk
        }
        return String(decoding: head, as: UTF8.self)
    }

    /// An answer to one of the user's own machines, which may know the version.
    private func response(_ status: String, tag: String? = nil, body: Data = Data()) -> Data {
        Self.response(status, version: version, tag: tag, body: body)
    }

    private static func response(_ status: String, version: String? = nil, tag: String? = nil, body: Data = Data()) -> Data {
        var head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if let version { head += "\(versionHeader): \(version)\r\n" }
        if let tag { head += "ETag: \(tag)\r\n" }
        return Data((head + "\r\n").utf8) + body
    }
}
