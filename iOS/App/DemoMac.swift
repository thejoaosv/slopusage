#if SLOPUSAGE_DEVELOPMENT
import Foundation

/// A pretend Mac with the demo's accounts and usage, which answers the iPhone as a real one does.
@MainActor
final class DemoMac {
    private static let host = "macbook-pro.demo.ts.net"
    private let container: AppContainer

    private init() {
        container = DemoSession.makeContainer(defaults: UserDefaults(suiteName: DevelopmentDataMode.demoBundleID)!)
        container.stats.sharing.setEnabled(true)
        container.signIns.turnOn()
    }

    static func makeSession() -> PhoneSession {
        let mac = DemoMac()
        let defaults = PhoneStorage.defaults
        defaults.set(host, forKey: PhoneLink.hostKey)
        return PhoneSession(
            accounts: AccountStore(defaults: defaults, vault: InMemoryCredentialVault(), hubKeys: InMemoryHubKeyVault()),
            defaults: defaults, http: DemoHTTPClient(), keys: .memory()
        ) { await mac.answer($0) }
    }

    private func answer(_ request: URLRequest) async -> MachineDirectory.Answer? {
        while !container.signIns.isOn || container.dataStore.snapshots.isEmpty { await Task.yield() }
        let isMac = request.url?.host() == Self.host
        let body: Data? = switch request.url?.path() {
        case MachineServer.limitsPath where isMac: container.sharedLimits(refreshing: false)
        case MachineServer.machinesPath where isMac: try? JSONEncoder().encode([
            Tailscale.Peer(id: "mac", name: "MacBook Pro", host: Self.host, os: "macOS", isOnline: true),
            Tailscale.Peer(id: "linux", name: "Build Server", host: "build.demo.ts.net", os: "linux", isOnline: true),
        ])
        case MachineServer.path: usage(onMac: isMac)
        default: nil
        }
        return body.map { MachineDirectory.Answer(status: 200, version: AppInfo.version, body: $0) }
    }

    /// The demo's usage, three parts of it on the Mac and one on the server.
    private func usage(onMac isMac: Bool) -> Data? {
        let records = (container.demo?.usage(now: Date()) ?? []).enumerated().filter { ($0.offset % 4 != 0) == isMac }.map(\.element)
        return try? JSONEncoder().encode(MachineUsage(records: records))
    }
}
#endif
