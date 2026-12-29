import Foundation
import Observation

/// Updates SlopUsage on the user's machines at once. The other machines go first, side by side. This Mac
/// goes last, because its update restarts the app.
@MainActor
@Observable
final class MachineUpdates {
    enum Phase: Equatable {
        case updating
        case failed(String)
    }

    /// The newest stable version. Nil until the first check.
    private(set) var latest: String?
    private(set) var isRunning = false
    /// Whether this Mac updates once the others are done.
    private(set) var includesThisMac = false
    /// How the last update went, by `Machine.id`. A machine that is done isn't here.
    private(set) var phases: [String: Phase] = [:]
    private(set) var thisMacPhase: Phase?
    /// Whether this copy of the app can update itself. A development build can't.
    @ObservationIgnored var canUpdateThisMac: () -> Bool = { false }
    /// Whether the app's own updater already found an update, which can be an early access one.
    @ObservationIgnored var hasFoundUpdate: () -> Bool = { false }
    /// Starts this Mac's update, which ends in a restart or in a call with what went wrong.
    @ObservationIgnored var updateThisMac: (@escaping (String) -> Void) -> Void = { _ in }

    @ObservationIgnored private let sharing: MachineSharing
    @ObservationIgnored private let fetchLatest: () async -> String?
    @ObservationIgnored private let currentVersion: String
    /// How long to wait between asking an updating machine whether it is back.
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private var checkedAt = Date.distantPast
    @ObservationIgnored private let patience: Duration

    init(
        sharing: MachineSharing, currentVersion: String = AppInfo.version, pollInterval: Duration = .seconds(5),
        patience: Duration = .seconds(5 * 60),
        fetchLatest: @escaping () async -> String?
    ) {
        self.sharing = sharing
        self.currentVersion = currentVersion
        self.pollInterval = pollInterval
        self.patience = patience
        self.fetchLatest = fetchLatest
    }

    /// The other machines that run an older version and are on.
    var outdated: [Machine] { sharing.machines.filter(isOutdated) }

    var isThisMacOutdated: Bool {
        guard canUpdateThisMac() else { return false }
        return hasFoundUpdate() || latest.map { ReleaseVersion.isNewer($0, than: currentVersion) } == true
    }

    var hasUpdates: Bool { isThisMacOutdated || !outdated.isEmpty }
    var isUpdating: Bool { isRunning || thisMacPhase == .updating }

    func isOutdated(_ machine: Machine) -> Bool {
        guard let latest, let version = machine.version, [.ready, .counting, .incompatible].contains(machine.state) else { return false }
        return ReleaseVersion.isNewer(latest, than: version)
    }

    /// Looks up the newest version, at most every five minutes.
    func check() async {
        guard sharing.isEnabled, !isRunning, Date().timeIntervalSince(checkedAt) > 5 * 60 else { return }
        checkedAt = Date()
        if let version = await fetchLatest() {
            latest = version
        } else {
            checkedAt = .distantPast
        }
    }

    func updateAll() async {
        await run(outdated, thisMac: isThisMacOutdated)
    }

    func update(_ machine: Machine) async {
        await run([machine], thisMac: false)
    }

    private func run(_ machines: [Machine], thisMac: Bool) async {
        guard !isRunning, thisMacPhase != .updating else { return }
        isRunning = true
        includesThisMac = thisMac
        thisMacPhase = nil
        for machine in machines { phases[machine.id] = .updating }
        await withTaskGroup { group in
            for machine in machines {
                group.addTask { await self.requestUpdate(of: machine) }
            }
        }
        isRunning = false
        sharing.refresh()
        guard thisMac else { return }
        thisMacPhase = .updating
        updateThisMac { [weak self] in self?.thisMacPhase = .failed($0) }
    }

    private func requestUpdate(of machine: Machine) async {
        guard let latest else { return }
        let directory = sharing.directory
        switch await directory.requestUpdate(of: machine) {
        case 202: break
        case nil:
            phases[machine.id] = .failed(String(localized: "It didn’t answer."))
            return
        default:
            phases[machine.id] = .failed(machine.installCommand == nil
                ? String(localized: "It can’t update itself. Update SlopUsage there.")
                : String(localized: "It can’t update itself. Run the setup command there again."))
            return
        }
        let deadline = ContinuousClock.now + patience
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
            // It doesn't answer while it restarts.
            guard let version = await directory.version(of: machine), !ReleaseVersion.isNewer(latest, than: version) else { continue }
            sharing.setVersion(version, of: machine)
            phases[machine.id] = nil
            return
        }
        phases[machine.id] = .failed(String(localized: "It isn’t back on the new version after 5 minutes."))
    }
}
