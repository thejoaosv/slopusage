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

/// An iPhone or iPad that gets this Mac's limits and stats. Nobody can reach one, so it shows up when it asks.
struct ConnectedPhone: Codable, Hashable, Identifiable {
    let name: String
    var seenAt: Date
    var id: String { name }
}

/// Shares this Mac's usage with the user's other machines over Tailscale, and collects theirs.
/// Off until the user turns it on: until then nothing listens and nothing is asked.
@MainActor
@Observable
final class MachineSharing {
    static let enabledKey = "statsMachineSharingEnabled"
    static let leftOutKey = "statsMachinesLeftOut"
    static let phonesKey = "statsMachinePhones"
    /// An iPhone unheard of for this long isn't used with SlopUsage any more.
    private static let phoneLasts: TimeInterval = 30 * 24 * 60 * 60

    private(set) var isEnabled: Bool
    private(set) var machines: [Machine] = []
    private(set) var phones: [ConnectedPhone]
    /// False once a refresh found no Tailscale on this Mac.
    private(set) var isConnected = true
    /// The machines the user doesn't want in Stats, by `Machine.id`.
    private(set) var leftOut: Set<String>
    /// The limits an iPhone gets, or nil when it gets none. Reads them again first when told to.
    @ObservationIgnored var limits: (_ refreshing: Bool, _ body: Data) -> Data? = { _, _ in nil }
    /// Answers a device that asks to share sign-ins, or nil while this Mac shares none.
    @ObservationIgnored var join: (_ body: Data, _ machine: String) -> (status: String, body: Data)? = { _, _ in nil }
    /// Handles remote Antigravity CLI sign-in and removal requests on this Mac.
    @ObservationIgnored var antigravity: (_ body: Data) -> (status: String, body: Data)? = { _ in nil }
    /// The machine that gathers the usage of the others, if the user has one.
    @ObservationIgnored var mainHost: () -> String? = { nil }
    @ObservationIgnored let shelf: SignInShelf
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

    init(
        defaults: UserDefaults, directory: MachineDirectory, shelf: SignInShelf = SignInShelf(),
        makeServer: @escaping @MainActor (MachineSharing) -> MachineServer?
    ) {
        self.shelf = shelf
        self.defaults = defaults
        self.directory = directory
        self.makeServer = makeServer
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        leftOut = Set(defaults.stringArray(forKey: Self.leftOutKey) ?? [])
        phones = (defaults.data(forKey: Self.phonesKey).flatMap { try? JSONDecoder().decode([ConnectedPhone].self, from: $0) } ?? [])
            .filter { Date().timeIntervalSince($0.seenAt) < Self.phoneLasts }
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
        setPhones([])
        isConnected = true
    }

    func heard(from phone: String, isLeaving: Bool = false) {
        guard isEnabled, !phone.isEmpty else { return }
        // It asks many times a minute while it is open.
        if !isLeaving, let known = phones.first(where: { $0.name == phone }), Date().timeIntervalSince(known.seenAt) < 30 { return }
        setPhones((phones.filter { $0.name != phone } + (isLeaving ? [] : [ConnectedPhone(name: phone, seenAt: Date())])).sorted { $0.name < $1.name })
    }

    private func setPhones(_ phones: [ConnectedPhone]) {
        guard phones != self.phones else { return }
        self.phones = phones
        defaults.set(try? JSONEncoder().encode(phones), forKey: Self.phonesKey)
    }

    var isRefreshing: Bool { refreshing != nil }

    /// Asks every machine again. The last known usage shows at once.
    func refresh() {
        guard isEnabled, refreshing == nil else { return }
        refreshing = Task {
            if machines.isEmpty { update(await directory.saved()) }
            // A first count can take minutes, so a machine still at it is asked again.
            for _ in 0..<40 {
                let result = await directory.refresh(through: mainHost())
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
