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

    private let source: SharedUsageSource
    /// A login to answer as well, for a tagged machine, which has no owner to compare with.
    private let allowedLogin: String?
    private let lock = NSLock()
    private var listener: TCPSocket?
    private var isStopped = false

    init(source: SharedUsageSource, allowedLogin: String? = nil) {
        self.source = source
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
            guard let status = Tailscale.status(), let socket = TCPSocket.listen(address: status.address, port: Self.port) else {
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
        guard lines[0].hasPrefix("GET "), Self.isAddressedHere(lines) else { return Self.response("400 Bad Request") }
        guard isAllowed() else { return Self.response("403 Forbidden") }
        guard lines[0].hasPrefix("GET \(Self.path) ") else { return Self.response("404 Not Found") }
        guard let usage = source.latest(patience: 5) else { return Self.response("503 Service Unavailable") }
        let known = lines.dropFirst().first { $0.lowercased().hasPrefix("if-none-match:") }?.dropFirst("if-none-match:".count)
        if known?.trimmingCharacters(in: .whitespaces) == usage.tag {
            return Self.response("304 Not Modified", tag: usage.tag)
        }
        return Self.response("200 OK", tag: usage.tag, body: usage.body)
    }

    /// Refuses other host names: a web page open on one of the user's machines could point its own name at
    /// this address to read the answer.
    private static func isAddressedHere(_ lines: [String]) -> Bool {
        guard let line = lines.first(where: { $0.lowercased().hasPrefix("host:") }) else { return false }
        let host = line.dropFirst("host:".count).trimmingCharacters(in: .whitespaces).lowercased()
            .split(separator: ":").first.map(String.init) ?? ""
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

    private static func response(_ status: String, tag: String? = nil, body: Data = Data()) -> Data {
        var head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if let tag { head += "ETag: \(tag)\r\n" }
        return Data((head + "\r\n").utf8) + body
    }
}
