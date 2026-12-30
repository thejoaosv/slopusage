import Foundation

/// Where an Antigravity account is signed in and its role in the failover order.
struct AntigravityMachineEntry: Identifiable, Equatable, Sendable {
    enum Role: Equatable, Sendable {
        case main
        case primary
        case fallback

        var badge: String {
            switch self {
            case .main: String(localized: "Main")
            case .primary: String(localized: "Primary")
            case .fallback: String(localized: "Fallback")
            }
        }
    }

    let id: String
    let target: AntigravityTarget
    let name: String
    let symbol: String
    let role: Role
    let isOnline: Bool
    let problem: String?
    let remoteAccountID: String?
}

/// An eligible machine where an Antigravity CLI sign-in can be added.
struct AntigravityTargetOption: Identifiable, Hashable, Sendable {
    var id: AntigravityTarget { target }
    let target: AntigravityTarget
    let name: String
    let symbol: String
    let subtitle: String
    let isMain: Bool
}

/// Summarizes where an account's sign-in lives and which machine checks its limits.
struct AccountSyncSummary: Equatable {
    /// Short single-line caption shown in the Accounts list (nil when sharing is off for a plain local account).
    let listSubtitle: String?
    /// Where the sign-in itself is stored.
    let signInLocation: String
    /// Which machine currently checks limits (nil for CLIProxyAPI hubs or unshared Mac-only accounts).
    let checkedBy: String?
    /// True when the chosen main machine isn't answering and this device is falling back locally.
    let isMainOffline: Bool
}

extension AppContainer {
    /// Every machine signed in to this Antigravity account, ordered by actual check priority:
    /// 1. Main machine -> 2. This Mac -> 3. Other signed-in machines.
    func antigravityHostEntries(for providerID: String) -> [AntigravityMachineEntry] {
        let localAccount = accounts.account(cardID: providerID)
        let localProfile = localAccount?.kind == .antigravity ? localAccount?.antigravityProfile : nil
        let localIdentity = localProfile.flatMap {
            SharedAccount.identity(of: .antigravity($0), kind: .antigravity, organization: nil)
        }
        let remoteRecord: RemoteAntigravityRecord? = if let record = remoteAntigravity.record(id: providerID) {
            record
        } else if let localIdentity {
            remoteAntigravity.record(matchingIdentity: localIdentity)
        } else {
            nil
        }

        let mainHost = signIns.main?.host
        let ownHost = signIns.own
        var entries: [AntigravityMachineEntry] = []

        // 1. Remote sources from the main machine first.
        let remoteSources = remoteRecord?.sources ?? []
        if let mainHost, let mainSource = remoteSources.first(where: { $0.host == mainHost }) {
            let online = isMachineOnline(host: mainSource.host)
            entries.append(AntigravityMachineEntry(
                id: mainSource.host,
                target: .remote(host: mainSource.host, name: mainSource.machineName),
                name: mainSource.machineName,
                symbol: symbolForHost(mainSource.host),
                role: .main,
                isOnline: online,
                problem: mainSource.problem,
                remoteAccountID: mainSource.remoteAccountID
            ))
        }

        // 2. Local sign-in on this Mac (if present).
        if localAccount?.kind == .antigravity {
            let thisMacIsMain = mainHost != nil && mainHost == ownHost
            let role: AntigravityMachineEntry.Role = thisMacIsMain ? .main : (entries.isEmpty ? .primary : .fallback)
            entries.append(AntigravityMachineEntry(
                id: "this-mac",
                target: .thisMac,
                name: String(localized: "This Mac"),
                symbol: "laptopcomputer",
                role: role,
                isOnline: true,
                problem: dataStore.problem(for: providerID),
                remoteAccountID: nil
            ))
        }

        // 3. Other signed-in remote machines.
        for source in remoteSources where source.host != mainHost && source.host != ownHost {
            let role: AntigravityMachineEntry.Role = entries.isEmpty ? .primary : .fallback
            entries.append(AntigravityMachineEntry(
                id: source.host,
                target: .remote(host: source.host, name: source.machineName),
                name: source.machineName,
                symbol: symbolForHost(source.host),
                role: role,
                isOnline: isMachineOnline(host: source.host),
                problem: source.problem,
                remoteAccountID: source.remoteAccountID
            ))
        }

        return entries
    }

    /// The Google email of an Antigravity account (local or remote), used to guide signing in on another machine.
    func antigravityExpectedEmail(for providerID: String) -> String? {
        if let email = accounts.account(cardID: providerID)?.antigravityProfile?.email, !email.isEmpty {
            return email
        }
        if let label = remoteAntigravity.record(id: providerID)?.label, label.contains("@") {
            return label
        }
        return nil
    }

    /// All machines eligible for an Antigravity sign-in, ordered Main machine -> This Mac -> other ready machines.
    /// When `excluding providerID` is given, omits machines that already hold a sign-in for that account.
    func antigravityAvailableTargets(excluding providerID: String? = nil) -> [AntigravityTargetOption] {
        let existingTargets = Set(providerID.map { antigravityHostEntries(for: $0).map(\.target) } ?? [])
        var options: [AntigravityTargetOption] = []
        var seenHosts = Set<String>()

        let mainHost = signIns.main?.host
        let ownHost = signIns.own

        // 1. Main machine (when remote and sharing is active).
        if signIns.isOn, let main = signIns.main, main.host != ownHost {
            let target = AntigravityTarget.remote(host: main.host, name: main.name)
            seenHosts.insert(main.host)
            if !existingTargets.contains(target) {
                options.append(AntigravityTargetOption(
                    target: target,
                    name: main.name,
                    symbol: symbolForHost(main.host, fallbackOS: main.os),
                    subtitle: String(localized: "Main machine · checks limits for all devices"),
                    isMain: true
                ))
            }
        }

        // 2. This Mac (macOS only).
        #if os(macOS)
        if !existingTargets.contains(.thisMac) {
            let thisMacIsMain = mainHost != nil && mainHost == ownHost
            let hasRemoteMain = signIns.isOn && mainHost != nil && mainHost != ownHost
            let subtitle: String = if thisMacIsMain {
                String(localized: "Main machine · checks limits for all devices")
            } else if hasRemoteMain || !existingTargets.isEmpty {
                String(localized: "Local fallback if main machine is offline")
            } else {
                String(localized: "Checks limits on this Mac")
            }
            options.append(AntigravityTargetOption(
                target: .thisMac,
                name: String(localized: "This Mac"),
                symbol: "laptopcomputer",
                subtitle: subtitle,
                isMain: thisMacIsMain
            ))
        }
        #endif

        // 3. Trusted linked Mac (on iOS when no main machine is chosen) and other ready peer machines.
        if signIns.isOn {
            if let trusted = trustedRemoteHost(), trusted.host != ownHost, seenHosts.insert(trusted.host).inserted {
                let target = AntigravityTarget.remote(host: trusted.host, name: trusted.name)
                if !existingTargets.contains(target) {
                    let subtitle = mainHost != nil || !existingTargets.isEmpty
                        ? String(localized: "Fallback machine")
                        : String(localized: "Linked Mac")
                    options.append(AntigravityTargetOption(
                        target: target,
                        name: trusted.name,
                        symbol: symbolForHost(trusted.host, fallbackOS: "macOS"),
                        subtitle: subtitle,
                        isMain: false
                    ))
                }
            }
            for machine in stats.sharing.machines where machine.state == .ready && machine.version != nil {
                guard let host = machine.host, host != ownHost, seenHosts.insert(host).inserted else { continue }
                let target = AntigravityTarget.remote(host: host, name: machine.name)
                guard !existingTargets.contains(target) else { continue }
                options.append(AntigravityTargetOption(
                    target: target,
                    name: machine.name,
                    symbol: machine.symbol,
                    subtitle: String(localized: "Fallback machine"),
                    isMain: false
                ))
            }
        }

        return options
    }

    /// Number of Antigravity accounts currently signed in on `host` (or on This Mac when `host == nil`).
    func antigravityAccountCount(on host: String?) -> Int {
        if let host {
            if host == signIns.own {
                return accounts.accounts.count { $0.kind == .antigravity && $0.antigravityProfile != nil }
            }
            return remoteAntigravity.records.count { record in
                record.sources.contains { $0.host == host }
            }
        }
        return accounts.accounts.count { $0.kind == .antigravity && $0.antigravityProfile != nil }
    }

    /// Summarizes sync & check status for any account (list row subtitle and detail Sync card).
    func accountSyncSummary(for provider: Provider) -> AccountSyncSummary {
        if let hubHost = provider.hubHost {
            return AccountSyncSummary(
                listSubtitle: String(localized: "via \(hubHost)"),
                signInLocation: String(localized: "Managed by \(hubHost)"),
                checkedBy: nil,
                isMainOffline: false
            )
        }
        if provider.isFromMac {
            return AccountSyncSummary(
                listSubtitle: String(localized: "On your Mac"),
                signInLocation: String(localized: "Signed in on your Mac"),
                checkedBy: nil,
                isMainOffline: false
            )
        }
        if provider.kind == .antigravity {
            let hosts = antigravityHostEntries(for: provider.id)
            let names = hosts.map(\.name)
            let listSubtitle: String? = switch names.count {
            case 0: String(localized: "Not signed in")
            case 1: names[0]
            case 2: "\(names[0]) · \(names[1])"
            default: String(localized: "\(names[0]) + \(names.count - 1) more")
            }
            let location = names.isEmpty
                ? String(localized: "Not signed in")
                : String(localized: "Signed in on \(names.formatted(.list(type: .and)))")
            let primary = hosts.first
            let checkedBy: String? = primary.map {
                $0.role == .main ? String(localized: "\($0.name) (Main)") : $0.name
            }
            return AccountSyncSummary(
                listSubtitle: listSubtitle,
                signInLocation: location,
                checkedBy: checkedBy,
                isMainOffline: primary?.isOnline == false
            )
        }

        // Standard shareable account (Claude, Codex, Z.ai, Cursor, Copilot, etc.)
        guard signIns.isOn else {
            #if os(macOS)
            let local = String(localized: "This Mac only")
            #else
            let local = String(localized: "This iPhone only")
            #endif
            return AccountSyncSummary(
                listSubtitle: nil,
                signInLocation: local,
                checkedBy: nil,
                isMainOffline: false
            )
        }

        if let main = signIns.main {
            if main.host == signIns.own {
                return AccountSyncSummary(
                    listSubtitle: String(localized: "Shared · This Mac (Main)"),
                    signInLocation: String(localized: "Shared across your devices"),
                    checkedBy: String(localized: "This Mac (Main)"),
                    isMainOffline: false
                )
            }
            let offline = mainLimits.isAnswering == false
            return AccountSyncSummary(
                listSubtitle: offline
                    ? String(localized: "Shared · \(main.name) offline")
                    : String(localized: "Shared · via \(main.name)"),
                signInLocation: String(localized: "Shared across your devices"),
                checkedBy: offline
                    ? String(localized: "This device (\(main.name) offline)")
                    : String(localized: "\(main.name) (Main)"),
                isMainOffline: offline
            )
        }

        return AccountSyncSummary(
            listSubtitle: String(localized: "Shared"),
            signInLocation: String(localized: "Shared across your devices"),
            checkedBy: String(localized: "Each device checks directly"),
            isMainOffline: false
        )
    }

    /// Removes an Antigravity account from one specific machine. Returns an error message on failure.
    func removeAntigravity(from entry: AntigravityMachineEntry, providerID: String) async -> String? {
        switch entry.target {
        case .thisMac:
            guard let account = accounts.account(cardID: providerID) else { return nil }
            do {
                try accounts.remove(account.id)
                return nil
            } catch {
                return error.localizedDescription
            }
        case .remote(let host, let name):
            let recordID = remoteRecordID(for: providerID) ?? providerID
            guard let remoteAccountID = entry.remoteAccountID else { return nil }
            let removed = await remoteAntigravity.removeSource(host: host, remoteAccountID: remoteAccountID, recordID: recordID)
            guard removed else {
                return String(localized: "Couldn’t remove the sign-in from \(name). Try again when it’s online.")
            }
            return nil
        }
    }

    /// Removes an Antigravity account from every machine that hosts it (both local and remote).
    /// Returns an error message if any machine could not be reached or refused removal.
    func removeAntigravityEverywhere(providerID: String) async -> String? {
        var failedNames: [String] = []
        if let recordID = remoteRecordID(for: providerID) {
            failedNames.append(contentsOf: await remoteAntigravity.remove(recordID: recordID))
        }
        if let account = accounts.account(cardID: providerID) {
            do {
                try accounts.remove(account.id)
            } catch {
                return error.localizedDescription
            }
        }
        guard failedNames.isEmpty else {
            return String(localized: "Couldn’t remove the sign-in from \(failedNames.formatted(.list(type: .and))). Try again when it’s online.")
        }
        return nil
    }

    private func remoteRecordID(for providerID: String) -> String? {
        if remoteAntigravity.record(id: providerID) != nil { return providerID }
        if let profile = accounts.account(cardID: providerID)?.antigravityProfile,
           let identity = SharedAccount.identity(of: .antigravity(profile), kind: .antigravity, organization: nil) {
            return remoteAntigravity.record(matchingIdentity: identity)?.id
        }
        return nil
    }

    private func isMachineOnline(host: String) -> Bool {
        if host == signIns.own { return true }
        if host == signIns.main?.host, let answering = mainLimits.isAnswering { return answering }
        if let machine = stats.sharing.machines.first(where: { $0.host == host }) {
            return machine.state != .offline
        }
        return true
    }

    private func symbolForHost(_ host: String, fallbackOS: String? = nil) -> String {
        if host == signIns.own { return "laptopcomputer" }
        if let machine = stats.sharing.machines.first(where: { $0.host == host }) {
            return machine.symbol
        }
        switch fallbackOS?.lowercased() {
        case "macos": return "laptopcomputer"
        case "linux": return "server.rack"
        default: return "desktopcomputer"
        }
    }
}
