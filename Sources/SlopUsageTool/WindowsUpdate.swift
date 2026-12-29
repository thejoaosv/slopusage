#if os(Windows)
import Foundation
import WinSDK

/// Updates the installed tool on Windows. It does the work itself instead of running the installer, because
/// antivirus programs block a background program that has a hidden PowerShell run a script from the web.
enum WindowsUpdate {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static let files = FileManager.default
    /// In the tool's own data, which the installer's `-Uninstall` deletes, and on the same disk as the
    /// installed files, which a move needs.
    private static let workspace = StatsStoragePaths.machinesURL().deletingLastPathComponent().appendingPathComponent("Update")

    /// What the last update left behind: a program that is running can be moved, but not deleted.
    static func cleanUp() {
        try? files.removeItem(at: workspace)
    }

    /// Puts the release at `address` in place, starts it, and ends this process.
    static func install(_ version: String, from address: String, allowedLogin: String?) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let local = environment["LOCALAPPDATA"], let system = environment["SystemRoot"],
              let url = URL(string: "\(address)/slopusage-windows-x86_64.zip")
        else { throw Failure("Windows didn't say where its folders are") }
        guard let archive = await Download.data(from: url) else { throw Failure("the download failed") }

        cleanUp()
        let run = workspace.appendingPathComponent(UUID().uuidString)
        let new = run.appendingPathComponent("new"), old = run.appendingPathComponent("old")
        for folder in [new, old] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        let zip = run.appendingPathComponent("new.zip")
        try archive.write(to: zip)
        // It checks every file's checksum. Windows 10 and later have it.
        _ = try output(of: "\(system)\\System32\\tar.exe", ["-xf", "new.zip", "-C", "new"], in: run)
        // A damaged or blocked program fails here, while the installed one is still in place.
        let answer = try output(of: new.appendingPathComponent("slopusage.exe").path, ["version"], in: run)
        guard answer == version else { throw Failure("the download says it is version \(answer)") }

        let installed = URL(fileURLWithPath: "\(local)\\Programs\\SlopUsage")
        try Updater.replaceFiles(in: installed, with: new, movingOldTo: old)
        try start("conhost.exe --headless \"\(local)\\Programs\\SlopUsage\\slopusage.exe\" serve"
            + (allowedLogin.map { " --allow \($0)" } ?? ""))
        exit(0) // Frees the port for the new version.
    }

    private static func output(of program: String, _ arguments: [String], in folder: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure("\(process.executableURL!.lastPathComponent) failed with \(process.terminationStatus)")
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Not a `Process`, because Windows ends those with this one.
    private static func start(_ command: String) throws {
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var process = PROCESS_INFORMATION()
        var line = Array(command.utf16) + [0]
        guard CreateProcessW(nil, &line, nil, nil, false, DWORD(DETACHED_PROCESS), nil, nil, &startup, &process) else {
            throw Failure("the new version didn't start (\(GetLastError()))")
        }
        CloseHandle(process.hThread)
        CloseHandle(process.hProcess)
    }
}
#endif
