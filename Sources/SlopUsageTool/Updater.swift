import Foundation

/// Keeps the installed tool current. On Linux it runs the installer again, the same way the user did.
enum Updater {
    private static let testURL = ProcessInfo.processInfo.environment["SLOPUSAGE_DOWNLOAD_URL"]

    /// The installer restarts the tool through systemd. Without it, a new version would never start.
    static let isSupported: Bool = {
        #if os(Windows)
        true
        #else
        ProcessInfo.processInfo.environment["INVOCATION_ID"] != nil
        #endif
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var startedAt = Date.distantPast

    /// Checks ten minutes after the tool starts, then every six hours.
    static func start(allowedLogin: String?) {
        guard isSupported else { return }
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(10 * 60))
            #if os(Windows)
            WindowsUpdate.cleanUp()
            #endif
            while true {
                await check(allowedLogin: allowedLogin)
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    /// Installs the newest release if this isn't it.
    static func check(allowedLogin: String?) async {
        let url = testURL.flatMap { URL(string: "\($0)/slopusage-version.txt") } ?? ReleaseVersion.latestURL
        guard let latest = await Download.data(from: url).flatMap(ReleaseVersion.parse),
              ReleaseVersion.isNewer(latest, than: ToolVersion.current) else { return }
        // Two installers at once would replace each other's files, and one is done well within five minutes.
        let isFirst = lock.withLock {
            guard Date().timeIntervalSince(startedAt) > 5 * 60 else { return false }
            startedAt = Date()
            return true
        }
        guard isFirst else { return }
        AppLog.warn(.cache, "updating from \(ToolVersion.current) to \(latest)")
        await install(latest, allowedLogin: allowedLogin)
    }

    /// A Tailscale login, which goes into the installer's command line.
    static func isLogin(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { byte in
            UInt8(ascii: "a")...UInt8(ascii: "z") ~= byte || UInt8(ascii: "A")...UInt8(ascii: "Z") ~= byte
                || UInt8(ascii: "0")...UInt8(ascii: "9") ~= byte || "@._+-".utf8.contains(byte)
        }
    }

    /// Moves files one by one, because Windows can't rename the folder of a program that is running. When one
    /// can't move, the old files go back.
    static func replaceFiles(in folder: URL, with new: URL, movingOldTo old: URL) throws {
        let files = FileManager.default
        var moves: [(from: URL, to: URL)] = []
        func move(from source: URL, to target: URL) throws {
            for name in try files.contentsOfDirectory(atPath: source.path) {
                let move = (from: source.appendingPathComponent(name), to: target.appendingPathComponent(name))
                try files.moveItem(at: move.from, to: move.to)
                moves.append(move)
            }
        }
        do {
            try move(from: folder, to: old)
            try move(from: new, to: folder)
        } catch {
            for move in moves.reversed() { try? files.moveItem(at: move.to, to: move.from) }
            throw error
        }
    }

    /// Installs the newest version and starts it in place of this one.
    private static func install(_ version: String, allowedLogin: String?) async {
        do {
            #if os(Windows)
            try await WindowsUpdate.install(version, from: testURL ?? "https://github.com/thejoaosv/slopusage/releases/latest/download", allowedLogin: allowedLogin)
            #else
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", #"curl -fsSL "$0" | sh -s -- "$@""#, "\(testURL ?? "https://thejoaosv.github.io/slopusage")/install.sh"]
                + (allowedLogin.map { ["--allow", $0] } ?? [])
            try process.run()
            process.waitUntilExit()
            #endif
        } catch {
            AppLog.warn(.cache, "the update failed: \(error.logDescription)")
        }
    }
}
