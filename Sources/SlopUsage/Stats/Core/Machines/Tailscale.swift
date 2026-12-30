import Foundation

/// Reads the user's Tailscale network through the `tailscale` command.
enum Tailscale {
    struct Peer: Codable, Hashable, Sendable {
        let id: String
        let name: String
        /// The full name other machines can connect to, such as `server.tail1234.ts.net`.
        let host: String
        let os: String
        let isOnline: Bool
        /// It has a tag, so it may belong to someone else on the network.
        var isTagged: Bool?
    }

    struct Status: Sendable {
        let address: String
        let userID: Int64
        /// A tagged machine belongs to the network instead of a person.
        let isTagged: Bool
        /// This machine, as the others see it.
        var own: Peer?
        /// The computers that can share usage. No phones, and nobody else's.
        let peers: [Peer]
    }

    struct Owner: Sendable {
        let userID: Int64
        let login: String
        /// What Tailscale calls the machine.
        var machine = ""
        var os = ""
    }

    private static let statusTTL: TimeInterval = 10
    private static let ownerTTL: TimeInterval = 30

    private final class SingleFlightCache<Key: Hashable, Value>: @unchecked Sendable {
        private let condition = NSCondition()
        private var entries: [Key: (value: Value, expiresAt: Date)] = [:]
        private var inFlight: Set<Key> = []

        func getOrFetch(key: Key, ttl: TimeInterval, fetch: () -> Value?) -> Value? {
            let now = Date()
            condition.lock()
            while true {
                if let cached = entries[key], cached.expiresAt > now {
                    condition.unlock()
                    return cached.value
                }
                if !inFlight.contains(key) {
                    inFlight.insert(key)
                    condition.unlock()
                    break
                }
                condition.wait()
            }
            let fetched = fetch()
            let doneAt = Date()
            condition.lock()
            inFlight.remove(key)
            if let fetched {
                if entries.count > 128 {
                    entries = entries.filter { $0.value.expiresAt > doneAt }
                }
                entries[key] = (fetched, doneAt.addingTimeInterval(ttl))
            }
            condition.broadcast()
            condition.unlock()
            return fetched
        }
    }

    private static let statusCache = SingleFlightCache<Int, Status>()
    private static let ownerCache = SingleFlightCache<String, Owner>()

    /// Strips the trailing `:port` from an IPv4 (`100.x.y.z:12345`) or IPv6 (`[fd7a:...]:12345`) address.
    private static func peerIP(from address: String) -> String {
        if address.hasPrefix("["), let close = address.firstIndex(of: "]") {
            return String(address[address.index(after: address.startIndex)..<close])
        }
        if let colon = address.lastIndex(of: ":"), address.firstIndex(of: ":") == colon {
            return String(address[..<colon])
        }
        return address
    }

    /// Nil when Tailscale isn't installed, signed in and connected.
    /// Coalesces concurrent calls and caches a connected status for 10 seconds to avoid spawning redundant CLI processes.
    static func status() -> Status? {
        statusCache.getOrFetch(key: 0, ttl: statusTTL) {
            run(["status", "--json"]).flatMap(parseStatus)
        }
    }

    /// Who the machine behind a connection from `address` (`ip:port`) belongs to.
    /// Caches verified Tailscale IP ownership for 30 seconds to avoid forking `tailscale whois` on every HTTP request.
    static func owner(of address: String) -> Owner? {
        let ip = peerIP(from: address)
        return ownerCache.getOrFetch(key: ip, ttl: ownerTTL) {
            run(["whois", "--json", address]).flatMap(parseOwner)
        }
    }

    static func parseStatus(_ data: Data) -> Status? {
        struct Node: Decodable {
            let ID: String
            let HostName: String?
            let DNSName: String?
            let OS: String?
            let UserID: Int64?
            let Tags: [String]?
            let TailscaleIPs: [String]?
            let Online: Bool?
        }
        struct Response: Decodable {
            let BackendState: String
            let `Self`: Node?
            let Peer: [String: Node]?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.BackendState == "Running",
              let own = response.`Self`, let userID = own.UserID,
              let address = own.TailscaleIPs?.first(where: { $0.contains(".") })
        else { return nil }

        func peer(_ node: Node, isOwn: Bool = false) -> Peer? {
            guard let os = node.OS, ["linux", "windows", "macOS"].contains(os),
                  let host = node.DNSName.map({ $0.hasSuffix(".") ? String($0.dropLast()) : $0 }), !host.isEmpty
            else { return nil }
            let label = host.split(separator: ".").first.map(String.init) ?? host
            return Peer(id: node.ID, name: node.HostName.flatMap { $0.isEmpty || $0 == "localhost" ? nil : $0 } ?? label,
                        host: host, os: os, isOnline: isOwn || node.Online == true, isTagged: node.Tags?.isEmpty == false ? true : nil)
        }
        let peers = (response.Peer ?? [:]).values.compactMap { node -> Peer? in
            let tags = node.Tags ?? []
            guard node.UserID == userID || !tags.isEmpty, !tags.contains("tag:mullvad-exit-node") else { return nil }
            return peer(node)
        }
        return Status(address: address, userID: userID, isTagged: own.Tags?.isEmpty == false, own: peer(own, isOwn: true),
                      peers: peers.sorted { $0.name.lowercased() < $1.name.lowercased() })
    }

    static func parseOwner(_ data: Data) -> Owner? {
        struct Response: Decodable {
            struct Profile: Decodable {
                let ID: Int64
                let LoginName: String
            }
            struct Node: Decodable {
                struct Host: Decodable { let OS: String? }
                let Name: String?
                let ComputedName: String?
                let Hostinfo: Host?
            }
            let UserProfile: Profile
            let Node: Node?
        }
        return (try? JSONDecoder().decode(Response.self, from: data)).map {
            let name = $0.Node?.ComputedName ?? $0.Node?.Name?.split(separator: ".").first.map(String.init)
            return Owner(userID: $0.UserProfile.ID, login: $0.UserProfile.LoginName, machine: name ?? "", os: $0.Node?.Hostinfo?.OS ?? "")
        }
    }

    #if os(iOS)
    /// An iPhone app can't ask Tailscale. It asks the user's machines instead; see `PhoneLink`.
    private static func run(_ arguments: [String]) -> Data? { nil }
    #else
    private static let locations: [String] = {
        #if os(Windows)
        let folders = ["ProgramFiles", "ProgramW6432"].compactMap { ProcessInfo.processInfo.environment[$0] }
        return folders.map { $0 + "\\Tailscale\\tailscale.exe" }
        #else
        return ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/bin/tailscale", "/usr/local/bin/tailscale",
                "/opt/homebrew/bin/tailscale", "/usr/sbin/tailscale", "/run/current-system/sw/bin/tailscale", "/snap/bin/tailscale"]
        #endif
    }()

    private static let executablePathLock = NSLock()
    private nonisolated(unsafe) static var cachedExecutablePath: String?

    private static func resolveExecutablePath() -> String? {
        executablePathLock.lock()
        if let cached = cachedExecutablePath {
            executablePathLock.unlock()
            return cached
        }
        executablePathLock.unlock()
        guard let found = locations.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        executablePathLock.lock()
        cachedExecutablePath = found
        executablePathLock.unlock()
        return found
    }

    private static func run(_ arguments: [String]) -> Data? {
        guard let path = resolveExecutablePath() else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        // The Mac app's own binary opens its window unless it is told to act as the command.
        process.environment = ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: deadline)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return process.terminationStatus == 0 ? data : nil
    }
    #endif
}
