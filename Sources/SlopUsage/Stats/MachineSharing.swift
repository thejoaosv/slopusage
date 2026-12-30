import Foundation
import Observation

/// Whose usage the Stats tab shows.
enum StatsScope: Hashable, RawRepresentable, Sendable {
    case allMachines
    case thisMac
    /// One other machine, by `Machine.id`.
    case machine(String)

    private static let machinePrefix = "machine:"

    init?(rawValue: String) {
        switch rawValue {
        case "allMachines": self = .allMachines
        case "thisMac": self = .thisMac
        case _ where rawValue.hasPrefix(Self.machinePrefix): self = .machine(String(rawValue.dropFirst(Self.machinePrefix.count)))
        default: return nil
        }
    }

    var rawValue: String {
        switch self {
        case .allMachines: "allMachines"
        case .thisMac: "thisMac"
        case .machine(let id): Self.machinePrefix + id
        }
    }
}

/// Shares this Mac's usage with the user's other machines over Tailscale, and collects theirs.
/// Off until the user turns it on: until then nothing listens and nothing is asked.
@MainActor
@Observable
final class MachineSharing {
    static let enabledKey = "statsMachineSharingEnabled"
    static let leftOutKey = "statsMachinesLeftOut"
    static let limitsKey = "phoneLimitsShared"

    private(set) var isEnabled: Bool
    private(set) var machines: [Machine] = []
    /// False once a refresh found no Tailscale on this Mac.
    private(set) var isConnected = true
    /// The machines the user doesn't want in Stats, by `Machine.id`.
    private(set) var leftOut: Set<String>
    /// Whether an iPhone also gets the accounts' limits.
    private(set) var sharesLimits: Bool
    /// This Mac's name on Tailscale, for an iPhone to connect to. Nil until it is known.
    private(set) var ownHost: String?
    /// The limits an iPhone gets, or nil when it gets none. Reads them again first when told to.
    @ObservationIgnored var limits: (_ refreshing: Bool) -> Data? = { _ in nil }
    /// Installs the newest release on this Mac when another of the user's machines asks for it. False when
    /// this copy can't.
    @ObservationIgnored var installUpdate: () -> Bool = { false }
    /// Called when `isEnabled`, `machines` or `leftOut` changes.
    @ObservationIgnored var didChange: () -> Void = {}

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let directory: MachineDirectory
    @ObservationIgnored private let makeServer: @MainActor (MachineSharing) -> MachineServer?
    @ObservationIgnored private var server: MachineServer?
    @ObservationIgnored private var refreshing: Task<Void, Never>?

    init(defaults: UserDefaults, directory: MachineDirectory, makeServer: @escaping @MainActor (MachineSharing) -> MachineServer?) {
        self.defaults = defaults
        self.directory = directory
        self.makeServer = makeServer
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        sharesLimits = defaults.bool(forKey: Self.limitsKey)
        leftOut = Set(defaults.stringArray(forKey: Self.leftOutKey) ?? [])
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        defaults.set(enabled, forKey: Self.enabledKey)
        isEnabled = enabled
        if enabled {
            start()
        } else {
            stop()
        }
        didChange()
    }

    /// An iPhone reaches this Mac through the same server as the other machines, so this turns sharing on too.
    func setSharesLimits(_ shares: Bool) {
        defaults.set(shares, forKey: Self.limitsKey)
        sharesLimits = shares
        if shares { setEnabled(true) }
    }

    func findOwnHost() async {
        ownHost = await Task.detached(priority: .userInitiated) { Tailscale.status()?.own?.host }.value
    }

    /// Does nothing while sharing is off.
    func start() {
        guard isEnabled, server == nil else { return }
        server = makeServer(self)
        server?.start()
        refresh()
    }

    func stop() {
        server?.stop()
        server = nil
        refreshing?.cancel()
        refreshing = nil
        machines = []
        isConnected = true
    }

    var isRefreshing: Bool { refreshing != nil }

    /// Asks every machine again. The last known usage shows at once.
    func refresh() {
        guard isEnabled, refreshing == nil else { return }
        refreshing = Task {
            if machines.isEmpty { update(await directory.saved()) }
            // A first count can take minutes, so a machine still at it is asked again.
            for _ in 0..<40 {
                let result = await directory.refresh()
                guard !Task.isCancelled else { return }
                isConnected = result.isConnected
                update(result.machines)
                guard result.machines.contains(where: { $0.state == .counting }) else { break }
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
            }
            refreshing = nil
        }
    }

    func setLeftOut(_ isLeftOut: Bool, _ machine: Machine) {
        if isLeftOut { leftOut.insert(machine.id) } else { leftOut.remove(machine.id) }
        defaults.set(leftOut.sorted(), forKey: Self.leftOutKey)
        didChange()
    }

    func setVersion(_ version: String, of machine: Machine) {
        guard let index = machines.firstIndex(where: { $0.id == machine.id }) else { return }
        machines[index].version = version
    }

    /// Forgets the usage of a machine that no longer answers.
    func remove(_ machine: Machine) {
        Task { update(await directory.remove(machine.id)) }
    }

    private func update(_ machines: [Machine]) {
        guard isEnabled, machines != self.machines else { return }
        self.machines = machines
        didChange()
    }
}

extension Machine {
    /// The command that sets this machine up, for the systems that have one.
    var installCommand: String? {
        switch os {
        case "linux": "curl -fsSL https://thejoaosv.github.io/slopusage/install.sh | sh"
        case "windows": "irm https://thejoaosv.github.io/slopusage/install.ps1 | iex"
        default: nil
        }
    }

    var uninstallCommand: String? {
        switch os {
        case "linux": "curl -fsSL https://thejoaosv.github.io/slopusage/install.sh | sh -s -- --uninstall"
        case "windows": "& ([scriptblock]::Create((irm https://thejoaosv.github.io/slopusage/install.ps1))) -Uninstall"
        default: nil
        }
    }
}
