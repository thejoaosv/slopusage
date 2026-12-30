import Foundation

/// `slopusage` for Linux and Windows: counts this machine's AI usage and shares it with the user's others.
@main
struct SlopUsageTool {
    // Everything printed is plain ASCII, because Windows PowerShell garbles the rest.
    static let usage = """
    Usage: slopusage <command>

      status                 Show this machine's usage and whether it is shared.
      stats [options]        Print usage totals.
        --all-machines       Add the usage your other machines share.
        --range <range>      all, 30d, 7d or today. The default is all.
        --json               Print everything the Stats tab shows, as JSON.
      serve [options]        Share this machine's usage over Tailscale until stopped.
        --allow <login>      Answer this Tailscale login. Only a tagged machine needs it.
      version                Print the version.

    """

    static func main() async {
        var arguments = Array(CommandLine.arguments.dropFirst())
        let command = arguments.isEmpty ? "help" : arguments.removeFirst()
        switch command {
        case "serve": await serve(allowedLogin: takeValue("--allow", from: &arguments), rest: arguments)
        case "status": await status(rest: arguments)
        case "stats": await stats(arguments)
        case "version", "--version": print(ToolVersion.current)
        case "help", "--help", "-h": print(usage, terminator: "")
        default: fail("there is no command \"\(command)\".\n\n\(usage)")
        }
    }

    @MainActor
    private static func serve(allowedLogin: String?, rest: [String]) async {
        rejectExtra(rest)
        if let allowedLogin, !Updater.isLogin(allowedLogin) { fail("\"\(allowedLogin)\" isn't a Tailscale login.") }
        Updater.start(allowedLogin: allowedLogin)
        let scanner = StatsScannerActor()
        let source = SharedUsageSource { source in
            Task.detached(priority: .utility) { source.publish(await scanner.scanAll().records) }
        }
        // The first count reads every log, so it starts before anyone asks.
        _ = source.latest(patience: 0)
        let shelf = SignInShelf()
        let role = MainMachineRole(shelf: shelf)
        MachineServer(
            source: source, version: ToolVersion.current, allowedLogin: allowedLogin,
            limits: { refreshing in onMainActor { role.limits(refreshing: refreshing) } },
            shelf: shelf, takeOver: { body in onMainActor { role.takeOver(body) } }
        ) {
            guard Updater.isSupported else { return false }
            Task.detached(priority: .utility) { await Updater.check(allowedLogin: allowedLogin) }
            return true
        }.start()
        await role.run()
    }

    /// The server answers on its own thread.
    nonisolated static func onMainActor<Answer: Sendable>(_ body: @escaping @MainActor @Sendable () -> Answer) -> Answer {
        let isDone = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var answer: Answer!
        Task { @MainActor in
            answer = body()
            isDone.signal()
        }
        isDone.wait()
        return answer
    }

    private static func status(rest: [String]) async {
        rejectExtra(rest)
        guard let network = Tailscale.status() else {
            fail("Tailscale isn't connected on this machine. Install it from https://tailscale.com/download, sign in, and try again.")
        }
        let request = MachineDirectory.request(host: network.address, path: MachineServer.path)!
        switch await MachineDirectory.download(request)?.status {
        case 200:
            print("Sharing this machine's usage. Your Mac finds it by itself.")
            if FileManager.default.fileExists(atPath: StatsStoragePaths.mainKeyURL().path) {
                print("It is your main machine: it checks your limits for your other devices.")
            }
        case 503: print("Counting this machine's usage for the first time. Your Mac finds it when that's done.")
        case 403 where network.isTagged:
            fail("this machine has a Tailscale tag, so it has no owner to share with. Run \"slopusage serve --allow <your Tailscale login>\".")
        default: fail("the sharing service isn't running on this machine. Run the installer again.")
        }
    }

    private static func stats(_ given: [String]) async {
        var arguments = given
        let ranges: [String: StatsTimeRange] = ["all": .allTime, "30d": .days30, "7d": .days7, "today": .today]
        let rangeName = takeValue("--range", from: &arguments) ?? "all"
        guard let range = ranges[rangeName] else { fail("\"\(rangeName)\" isn't a range. Use all, 30d, 7d or today.") }
        let printsJSON = takeFlag("--json", from: &arguments)
        let includesOthers = takeFlag("--all-machines", from: &arguments)
        rejectExtra(arguments)

        async let rates = ModelPricingLoader(fetch: Download.data).load()
        let scan = await StatsScannerActor().scanAll()
        var records = scan.records
        if includesOthers {
            let others = await MachineDirectory().refresh()
            if !others.isConnected { AppLog.warn(.cache, "Tailscale isn't connected, so other machines count as they last were.") }
            records = MachineUsage(records: records).statsRecords + others.machines.flatMap { $0.usage?.statsRecords ?? [] }
        }
        let snapshot = StatsAggregator.aggregate(localRecords: records, apiHistory: [], sources: scan.sources, rates: await rates, range: range)

        if printsJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(snapshot) else { fail("the totals could not be written as JSON.") }
            print(String(decoding: data, as: UTF8.self))
        } else {
            print("\(grouped(snapshot.tokens.total)) tokens, $\(String(format: "%.2f", snapshot.totalCostUsd)) at API prices, \(snapshot.totalSessions) chats, \(snapshot.streak.activeDays) active days")
            for provider in snapshot.providersByTokens {
                print("  \(provider.provider.displayName): \(grouped(provider.tokens.total)) tokens, $\(String(format: "%.2f", provider.costUsd))")
            }
        }
    }

    private static func grouped(_ number: Int) -> String {
        var digits = String(number)
        var index = digits.count - 3
        while index > 0 {
            digits.insert(",", at: digits.index(digits.startIndex, offsetBy: index))
            index -= 3
        }
        return digits
    }

    private static func takeFlag(_ name: String, from arguments: inout [String]) -> Bool {
        guard let index = arguments.firstIndex(of: name) else { return false }
        arguments.remove(at: index)
        return true
    }

    private static func takeValue(_ name: String, from arguments: inout [String]) -> String? {
        guard let index = arguments.firstIndex(of: name) else { return nil }
        guard arguments.indices.contains(index + 1) else { fail("\(name) needs a value.") }
        arguments.remove(at: index)
        return arguments.remove(at: index)
    }

    private static func rejectExtra(_ arguments: [String]) {
        if let extra = arguments.first { fail("\"\(extra)\" isn't an option here.\n\n\(usage)") }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("slopusage: \(message)\n".utf8))
        exit(1)
    }
}
