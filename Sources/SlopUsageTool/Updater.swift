import Foundation

/// Keeps the installed tool current by running the installer again, the same way the user did.
enum Updater {
    private static let testURL = ProcessInfo.processInfo.environment["SLOPUSAGE_DOWNLOAD_URL"]
    private static let installers = testURL ?? "https://thejoaosv.github.io/slopusage"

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
        install(allowedLogin: allowedLogin)
    }

    /// A Tailscale login, which goes into the installer's command line.
    static func isLogin(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { byte in
            UInt8(ascii: "a")...UInt8(ascii: "z") ~= byte || UInt8(ascii: "A")...UInt8(ascii: "Z") ~= byte
                || UInt8(ascii: "0")...UInt8(ascii: "9") ~= byte || "@._+-".utf8.contains(byte)
        }
    }

    /// Starts the installer, which stops this process once the new version is in place.
    private static func install(allowedLogin: String?) {
        let process = Process()
        #if os(Windows)
        let script = "& ([scriptblock]::Create((irm '\(installers)/install.ps1' -UseBasicParsing)))"
            + (allowedLogin.map { " -Allow '\($0)'" } ?? "")
        let encoded = Data(script.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }).base64EncodedString()
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
        process.executableURL = URL(fileURLWithPath: system + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe")
        // Through a second PowerShell, because Windows ends a process's own children with it.
        process.arguments = ["-NoProfile", "-Command", """
        Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-EncodedCommand','\(encoded)'
        """]
        #else
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"curl -fsSL "$0" | sh -s -- "$@""#, "\(installers)/install.sh"]
            + (allowedLogin.map { ["--allow", $0] } ?? [])
        #endif
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            AppLog.warn(.cache, "the update didn't start: \(error.logDescription)")
        }
    }
}
