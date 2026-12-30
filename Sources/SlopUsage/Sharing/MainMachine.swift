import Foundation

/// The machine the user made the main one. It checks every limit, renews the sign-ins and gathers the usage of
/// the others, and each device asks it first. One that can't reach it does all that itself, as without one.
struct MainMachine: Codable, Equatable, Sendable {
    let host: String
    let name: String
    let os: String
    /// The user's own, because a provider's usage by the day is counted there.
    var timeZone = TimeZone.current.identifier

    /// A Mac has the key already. The tool on Linux and Windows gets it when the user makes it the main machine.
    var needsKey: Bool { os != "macOS" }
}

/// The user's choice, as it lies on the shelf. Nil once they chose none.
struct MainChoice: Codable, Equatable, Sendable {
    var machine: MainMachine?
}

/// What makes a machine that runs the tool the main one.
struct MainHandover: Codable, Sendable {
    let key: Data
    let machine: MainMachine
}

extension SignInSharing {
    /// Changes the main machine for every device. False when the machine can't be it, and `mainProblem` says why.
    @discardableResult
    func choose(_ machine: MainMachine?) async -> Bool {
        guard isOn, !isChoosingMain else { return false }
        isChoosingMain = true
        defer { isChoosingMain = false }
        mainProblem = nil
        if let machine, machine.needsKey {
            mainProblem = await handOver(to: machine)
            guard mainProblem == nil else { return false }
        }
        keep(machine)
        // The one that was it before gives it up once it hears of this.
        await sync()
        return true
    }

    /// Gives a machine the key, without which it can only pass the sign-ins on. What went wrong, or nil.
    func handOver(to machine: MainMachine) async -> String? {
        guard let key, let body = try? JSONEncoder().encode(MainHandover(key: key.data, machine: machine)),
              let request = MachineDirectory.request(host: machine.host, path: MachineServer.mainPath, body: body, timeout: 10),
              let answer = await fetch(request) else { return String(localized: "\(machine.name) didn’t answer.") }
        return switch answer.status {
        case 200: nil
        case 400, 404: String(localized: "Update SlopUsage on \(machine.name) first.")
        default: String(localized: "\(machine.name) can’t be the main machine.")
        }
    }

    /// Becomes the main machine, in the tool. False when the request isn't one.
    func takeOver(_ body: Data) -> Bool {
        guard let handover = try? JSONDecoder().decode(MainHandover.self, from: body), let key = SharingKey(data: handover.key) else { return false }
        // The accounts of other devices, which nobody could look after once their key is gone.
        if isOn, key != self.key { turnOff() }
        guard start(with: key) else { return false }
        keep(handover.machine)
        return true
    }

    /// Ends the role of a machine that would go on renewing the sign-ins this Mac keeps, as it stops sharing.
    func releaseMain() {
        guard let main, main.needsKey, main.host != own else { return }
        keep(nil)
        guard let request = mainRequest() else { return }
        Task { [fetch] in _ = await Self.exchange(request, with: main.host, fetch: fetch) }
    }
}
