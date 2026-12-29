import Foundation

/// Keeps the installed tool current by running the installer again, the same way the user did.
enum Updater {
    private static let testURL = ProcessInfo.processInfo.environment["SLOPUSAGE_DOWNLOAD_URL"]
    private static let releases = testURL ?? "https://github.com/thejoaosv/slopusage/releases/latest/download"
    private static let installers = testURL ?? "https://thejoaosv.github.io/slopusage"

    /// Checks ten minutes after the tool starts, then every six hours.
    static func start(allowedLogin: String?) {
        #if !os(Windows)
        // The installer restarts the tool through systemd. Without it, a new version would never start.
        guard ProcessInfo.processInfo.environment["INVOCATION_ID"] != nil else { return }
        #endif
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(10 * 60))
            while true {
                if let url = URL(string: "\(releases)/slopusage-version.txt"), let data = await Download.data(from: url) {
                    let latest = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if isNewer(latest, than: ToolVersion.current) {
                        AppLog.warn(.cache, "updating from \(ToolVersion.current) to \(latest)")
                        install(allowedLogin: allowedLogin)
                    }
                }
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    /// Only a plain release counts as newer, and a development build never updates.
    static func isNewer(_ latest: String, than current: String) -> Bool {
        func numbers(_ version: Substring) -> [Int]? {
            let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return parts.count == 3 && !parts.contains(nil) ? parts.compactMap { $0 } : nil
        }
        let currentParts = current.split(separator: "-", maxSplits: 1)
        guard let new = numbers(latest[...]), let old = currentParts.first.flatMap(numbers) else { return false }
        // A test build is older than the release it leads to.
        return new == old ? currentParts.count == 2 : old.lexicographicallyPrecedes(new)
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
        let script = "& ([scriptblock]::Create((irm '\(installers)/install.ps1' -UseBasicParsing))) -Update"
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
            AppLog.warn(.cache, "the update didn’t start: \(error.logDescription)")
        }
    }
}
