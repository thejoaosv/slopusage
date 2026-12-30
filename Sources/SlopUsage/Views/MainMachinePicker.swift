import SwiftUI

/// Chooses the machine that checks the limits and gathers the stats for all the user's devices.
struct MainMachinePicker: View {
    @Environment(AppContainer.self) private var container

    private var signIns: SignInSharing { container.signIns }

    var body: some View {
        SettingsPicker("Main Machine", selection: Binding(get: { signIns.main?.host }, set: { choose($0) }), options: options)
            .disabled(signIns.isChoosingMain)
    }

    private var options: [(String?, String)] {
        [(nil, String(localized: "None"))] + container.mainMachineChoices.map { ($0.host, $0.host == signIns.own ? String(localized: "This Mac") : $0.name) }
    }

    private func choose(_ host: String?) {
        let machine = container.mainMachineChoices.first { $0.host == host }
        Task {
            guard await signIns.choose(machine) else { return }
            await container.refreshNow()
        }
    }
}

/// How the main machine is doing, or what one is for.
struct MainMachineNote: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        if let problem { Text(verbatim: problem).foregroundStyle(Theme.notice) } else { Text(text) }
    }

    private var problem: String? {
        let signIns = container.signIns
        if let problem = signIns.mainProblem { return problem }
        guard let main = signIns.main, main.host != signIns.own, container.mainLimits.isAnswering == false else { return nil }
        return String(localized: "\(main.name) isn’t answering, so this device checks your limits itself until it’s back.")
    }

    private var text: LocalizedStringKey {
        switch container.signIns.main {
        case nil: "Checks your limits and collects your stats for all your devices, so they get everything at once. Choose one that’s always on. It gets your sign-ins."
        case let main? where main.host == container.signIns.own: "This Mac checks your limits and collects your stats for your other devices."
        case let main?: "\(main.name) checks your limits and collects your stats. When it’s off, each device does that itself."
        }
    }
}

extension AppContainer {
    /// The computers that can be the main machine. The chosen one is there even when it can't be reached.
    var mainMachineChoices: [MainMachine] {
        var choices = stats.sharing.machines.compactMap { machine in
            machine.version == nil ? nil : machine.host.map { MainMachine(host: $0, name: machine.name, os: machine.os) }
        }
        if let own = signIns.own { choices.insert(MainMachine(host: own, name: own.split(separator: ".").first.map(String.init) ?? own, os: "macOS"), at: 0) }
        if let main = signIns.main, !choices.contains(where: { $0.host == main.host }) { choices.append(main) }
        return choices
    }

    /// With one device there is nothing to choose.
    var offersMainMachine: Bool {
        signIns.isOn && (signIns.main != nil || !stats.sharing.phones.isEmpty || mainMachineChoices.contains { $0.host != signIns.own })
    }
}
