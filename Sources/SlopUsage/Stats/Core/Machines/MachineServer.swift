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
    /// POST swaps sealed sign-ins with this machine's `SignInShelf`.
    static let shelfPath = "/v1/shelf"
    /// POST asks this Mac for the key that opens them.
    static let joinPath = "/v1/join"
    /// POST gives a machine that runs the tool the key and makes it the main one.
    static let mainPath = "/v1/main"
    /// POST runs or removes an Antigravity CLI sign-in on this machine.
    static let antigravityPath = "/v1/antigravity"
    /// POST tells that the iPhone that asks disconnected.
    static let leavePath = "/v1/leave"
    /// Lists the other machines this one saved usage of. With an ID after it, gives that one's.
    static let savedPath = "/v1/saved"
    static let versionHeader = "SlopUsage-Version"
    /// Sent with every POST. A web page can't send it to another site, so it can't start anything here.
    static let updateHeader = "SlopUsage-Update"

    private let source: SharedUsageSource
    private let version: String
    /// Starts an update to the newest release, or returns false when this copy can't update itself.
    private let update: @Sendable () -> Bool
    /// The limits to share, or nil when there are none to share. Reads them again first when told to.
    private let limits: @Sendable (_ refreshing: Bool, _ body: Data) -> Data?
    private let shelf: SignInShelf
    /// Answers a device that asks to share sign-ins, given its request and what Tailscale calls it. Nil when
    /// this machine shares none of its own.
    private let join: @Sendable (_ body: Data, _ machine: String) -> (status: String, body: Data)?
    /// Makes this the main machine. False for a request that isn't one, and nil where the user can't.
    private let takeOver: @Sendable (_ body: Data) -> Bool?
    /// Starts, polls, completes, cancels, or removes an Antigravity CLI sign-in on this machine.
    private let antigravity: @Sendable (_ body: Data) -> (status: String, body: Data)?
    /// Hears of every iPhone that asks for something, and of one that disconnects.
    private let phone: @Sendable (_ name: String, _ isLeaving: Bool) -> Void
    private let network: @Sendable () -> Tailscale.Status?
    /// The other machines with the usage they last shared, for a device that can't reach them now.
    private let saved: @Sendable () -> [Machine]
    /// A login to answer as well, for a tagged machine, which has no owner to compare with.
    private let allowedLogin: String?
    private let lock = NSLock()
    private var listener: TCPSocket?
    private var isStopped = false

    init(
        source: SharedUsageSource, version: String, allowedLogin: String? = nil,
        network: @escaping @Sendable () -> Tailscale.Status? = Tailscale.status,
        saved: @escaping @Sendable () -> [Machine] = { MachineDirectory.read() },
        limits: @escaping @Sendable (_ refreshing: Bool, _ body: Data) -> Data? = { _, _ in nil },
        shelf: SignInShelf = SignInShelf(),
        join: @escaping @Sendable (_ body: Data, _ machine: String) -> (status: String, body: Data)? = { _, _ in nil },
        takeOver: @escaping @Sendable (_ body: Data) -> Bool? = { _ in nil },
        antigravity: @escaping @Sendable (_ body: Data) -> (status: String, body: Data)? = { _ in nil },
        phone: @escaping @Sendable (_ name: String, _ isLeaving: Bool) -> Void = { _, _ in },
        update: @escaping @Sendable () -> Bool
    ) {
        self.source = source
        self.version = version
        self.update = update
        self.limits = limits
        self.shelf = shelf
        self.join = join
        self.takeOver = takeOver
        self.antigravity = antigravity
        self.phone = phone
        self.network = network
        self.saved = saved
        self.allowedLogin = allowedLogin
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "SlopUsage machine server"
        // The Linux build's threads get 128 KB otherwise.
        thread.stackSize = 4 << 20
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
            // Handle connections concurrently (bounded) so slow `/v1/usage` scans never block
            // fast `/v1/limits`, `/v1/shelf`, or `/v1/antigravity` requests.
            let workerLimit = DispatchSemaphore(value: 16)
            while let (connection, peer) = socket.accept() {
                workerLimit.wait()
                let work: @Sendable () -> Void = { [self] in
                    defer {
                        connection.close()
                        workerLimit.signal()
                    }
                    let request = Self.readRequest(from: connection)
                    connection.send(respond(to: request.head, body: request.body) {
                        guard let owner = Tailscale.owner(of: peer), Self.allows(owner, on: status, allowedLogin: self.allowedLogin) else { return nil }
                        if owner.os == "iOS" { self.phone(owner.machine, false) }
                        return owner.machine
                    })
                }
                #if os(Linux)
                let thread = Thread { work() }
                thread.stackSize = 4 << 20
                thread.start()
                #else
                DispatchQueue.global(qos: .userInitiated).async(execute: work)
                #endif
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

    /// `caller` names the machine that asks, or is nil for one that gets no answer.
    func respond(to head: String, body: Data = Data(), caller: () -> String?) -> Data {
        let lines = head.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        // A path is read only with its own method, so nothing changes by opening a link.
        let isPost = request.first == "POST" && Self.header(Self.updateHeader, in: lines) != nil
        guard isPost || request.first == "GET", request.count > 1, Self.isAddressedHere(lines) else { return Self.response("400 Bad Request") }
        guard let machine = caller() else { return Self.response("403 Forbidden") }
        switch (String(request[1]), isPost) {
        // The caller's choice ends at whether to update: what is installed is always the newest release.
        case (Self.updatePath, true): return response(update() ? "202 Accepted" : "501 Not Implemented")
        case (Self.updatePath, false): return response("200 OK")
        case (Self.limitsPath, _):
            guard let body = limits(isPost, body) else { return response("501 Not Implemented") }
            let tag = "\"\(MachineUsage.hash(body))\""
            if !isPost, Self.header("If-None-Match", in: lines) == tag {
                return response("304 Not Modified", tag: tag)
            }
            return response("200 OK", tag: tag, body: body)
        case (Self.shelfPath, true): return shelf.answer(body).map { response("200 OK", body: $0) } ?? response("400 Bad Request")
        case (Self.joinPath, true): return join(body, machine).map { response($0.status, body: $0.body) } ?? response("501 Not Implemented")
        case (Self.mainPath, true):
            return response(takeOver(body).map { $0 ? "200 OK" : "400 Bad Request" } ?? "501 Not Implemented")
        case (Self.antigravityPath, true):
            return antigravity(body).map { response($0.status, body: $0.body) } ?? response("501 Not Implemented")
        case (Self.leavePath, true):
            phone(machine, true)
            return response("200 OK")
        case (Self.machinesPath, false):
            guard let status = network(), let body = try? JSONEncoder().encode((status.own.map { [$0] } ?? []) + status.peers) else {
                return response("503 Service Unavailable")
            }
            return response("200 OK", body: body)
        case (Self.path, false): return usage(for: lines)
        case (let path, false) where path == Self.savedPath || path.hasPrefix(Self.savedPath + "/"):
            return savedUsage(of: path.dropFirst(Self.savedPath.count + 1))
        default: return response(isPost ? "400 Bad Request" : "404 Not Found")
        }
    }

    private func usage(for lines: [String]) -> Data {
        guard let usage = source.latest(patience: 5) else { return response("503 Service Unavailable") }
        if Self.header("If-None-Match", in: lines) == usage.tag { return response("304 Not Modified", tag: usage.tag) }
        return response("200 OK", tag: usage.tag, body: usage.body)
    }

    private func savedUsage(of id: Substring) -> Data {
        let machines = saved().filter { $0.usage != nil }.map {
            var copy = $0
            if id.isEmpty { copy.usage = nil }
            return copy
        }
        if id.isEmpty { return response("200 OK", body: (try? JSONEncoder().encode(machines)) ?? Data()) }
        guard let machine = machines.first(where: { $0.id == id }), let body = try? JSONEncoder().encode(machine) else { return response("404 Not Found") }
        return response("200 OK", body: body)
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

    private static let largestBody = 8 << 20

    static func readRequest(from connection: TCPSocket) -> (head: String, body: Data) {
        var data = Data()
        while data.range(of: headEnd) == nil {
            guard data.count < 16_384 else { return ("", Data()) }
            let chunk = connection.receive(upTo: 4_096)
            guard !chunk.isEmpty else { break }
            data += chunk
        }
        let end = data.range(of: headEnd)
        let head = String(decoding: data[..<(end?.lowerBound ?? data.endIndex)], as: UTF8.self)
        var body = Data(data[(end?.upperBound ?? data.endIndex)...])
        guard let size = header("Content-Length", in: head.components(separatedBy: "\r\n")).flatMap(Int.init), size > 0 else { return (head, Data()) }
        guard size <= largestBody else { return ("", Data()) }
        while body.count < size {
            let chunk = connection.receive(upTo: min(65_536, size - body.count))
            guard !chunk.isEmpty else { break }
            body += chunk
        }
        return (head, body)
    }

    private static let headEnd = Data("\r\n\r\n".utf8)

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
