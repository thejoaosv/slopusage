#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import Synchronization

struct AntigravityCLI: Sendable {
    #if os(macOS) && !SLOPUSAGE_TOOL
    var root = URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "com.thejoaosv.slopusage.dev")
        .appending(path: "Antigravity")
    #else
    var root = StatsStoragePaths.baseDirectory()
        .appendingPathComponent("antigravity", isDirectory: true)
    #endif
    var executable = Self.findExecutable()
    var loginTimeout: Duration = .seconds(600)

    private static let install = ProviderError.unavailable("Install Antigravity CLI (agy) 1.5.22 or later, then try again.")
    private static let failed = ProviderError.unavailable("Antigravity CLI couldn’t complete the request. Try again.")
    private static let timedOut = ProviderError.unavailable("Antigravity CLI timed out. Try again.")
    private static let running = Mutex<[URL: [Process]]>([:])
    #if canImport(Glibc) || canImport(Musl)
    private static let ignoreSIGPIPE: Void = { _ = signal(SIGPIPE, SIG_IGN) }()
    #endif

    static func findExecutable(
        home: URL = FileManager.default.homeDirectoryForCurrentUser, systemRoot: URL = URL(filePath: "/")
    ) -> URL? {
        #if os(Windows)
        let env = ProcessInfo.processInfo.environment
        var candidates: [URL] = [
            home.appendingPathComponent(".local/bin/agy.exe")
        ]
        if let localAppData = env["LOCALAPPDATA"] {
            let base = URL(fileURLWithPath: localAppData, isDirectory: true)
            candidates.append(base.appendingPathComponent("Programs/antigravity-cli/agy.exe"))
            candidates.append(base.appendingPathComponent("antigravity-cli/agy.exe"))
        }
        if let path = env["PATH"] {
            for dir in path.split(separator: ";") where !dir.isEmpty {
                candidates.append(URL(fileURLWithPath: String(dir), isDirectory: true).appendingPathComponent("agy.exe"))
            }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
        #else
        let mise = home.appending(path: ".local/share/mise/installs/antigravity-cli")
        return [
            home.appending(path: ".local/bin/agy"),
            systemRoot.appending(path: "opt/homebrew/bin/agy"),
            systemRoot.appending(path: "usr/local/bin/agy"),
            systemRoot.appending(path: "usr/bin/agy"),
            mise.appending(path: "global/agy"),
            mise.appending(path: "latest/agy")
        ].first { FileManager.default.isExecutableFile(atPath: $0.path) }
        #endif
    }

    func create(profile: UUID) throws {
        do {
            try checkRoot(create: true)
            #if os(Windows)
            try FileManager.default.createDirectory(at: home(profile), withIntermediateDirectories: false)
            #else
            try FileManager.default.createDirectory(
                at: home(profile), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            #endif
        } catch {
            AppLog.error(LogTag.auth("antigravity"), "could not create the private sign-in folder: \(error.logDescription)")
            throw ProviderError.unavailable("SlopUsage couldn’t create a private Antigravity sign-in folder.")
        }
    }

    func remove(profile: UUID) throws {
        try Self.running.withLock { running in
            let directory = home(profile)
            for process in running.removeValue(forKey: directory) ?? [] { Self.stop(process) }
            do {
                try checkRoot()
                try FileManager.default.removeItem(at: directory)
            } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
                return
            } catch {
                AppLog.error(LogTag.auth("antigravity"), "could not remove the private sign-in folder")
                throw ProviderError.unavailable("SlopUsage couldn’t remove the private Antigravity sign-in folder.")
            }
        }
    }

    func usage(profile: UUID) async throws -> Data {
        try await run(["usage", "--json"], profile: profile, timeout: .seconds(30))
    }

    func signIn(
        profile: UUID, prompt: @Sendable (LoginPrompt) async -> Void, pastedCode: AsyncStream<String>
    ) async throws -> Data {
        let data = try await run(["--version"], profile: profile, timeout: .seconds(5))
        let parts = String(decoding: data, as: UTF8.self).trimmed
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]),
              (major, minor, patch) >= (1, 5, 22) else { throw Self.install }
        return try await run(
            ["acp", "--login", "--disable-telemetry"], profile: profile, timeout: loginTimeout,
            pastedCode: pastedCode, prompt: prompt
        )
    }

    private func run(
        _ arguments: [String], profile: UUID, timeout: Duration,
        pastedCode: AsyncStream<String>? = nil, prompt: @Sendable (LoginPrompt) async -> Void = { _ in }
    ) async throws -> Data {
        try Task.checkCancellation()
        guard let executable else { throw Self.install }
        let directory = home(profile)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // Both agy commands use HOME/.gemini/antigravity-cli. File storage keeps them out of the shared Keychain.
        #if os(Windows)
        var environment = [
            "USERPROFILE": directory.path,
            "HOME": directory.path,
            "APPDATA": directory.appendingPathComponent("AppData/Roaming").path,
            "LOCALAPPDATA": directory.appendingPathComponent("AppData/Local").path,
            "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true"
        ]
        if let systemRoot = ProcessInfo.processInfo.environment["SystemRoot"] { environment["SystemRoot"] = systemRoot }
        if let path = ProcessInfo.processInfo.environment["PATH"] { environment["PATH"] = path }
        process.environment = environment
        #else
        #if canImport(Glibc) || canImport(Musl)
        _ = Self.ignoreSIGPIPE
        #endif
        process.environment = [
            "HOME": directory.path, "PATH": "/usr/bin:/bin",
            "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1", "AGY_CLI_DISABLE_AUTO_UPDATE": "true"
        ]
        #endif
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = pastedCode == nil ? FileHandle.nullDevice : input
        process.standardOutput = output
        process.standardError = errors
        #if canImport(Darwin)
        for handle in [output.fileHandleForReading, errors.fileHandleForReading, input.fileHandleForWriting] {
            guard fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw Self.failed }
        }
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw Self.failed }
        #endif

        try Self.running.withLock { running in
            do { try checkHome(directory) } catch {
                throw ProviderError.signInExpired(.antigravity)
            }
            // Another run in this profile may be about to link cli.log to a log pruning would delete.
            if running[directory] == nil { pruneLogs(directory) }
            do { try process.run() } catch { throw Self.install }
            running[directory, default: []].append(process)
        }
        defer {
            Self.running.withLock { running in
                Self.stop(process)
                running[directory]?.removeAll { $0 === process }
                if running[directory]?.isEmpty == true { running[directory] = nil }
            }
        }

        let deadline = ContinuousClock.now + timeout
        var stdout = Data(), stderr = Data()
        var sentCode = false
        #if !canImport(Darwin)
        let stdoutCollector = PipeCollector(handle: output.fileHandleForReading)
        let stderrCollector = PipeCollector(handle: errors.fileHandleForReading)
        #endif
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Self.timedOut }
            let exited = !process.isRunning
            #if canImport(Darwin)
            try Self.drain(output.fileHandleForReading, into: &stdout)
            try Self.drain(errors.fileHandleForReading, into: &stderr)
            #else
            stdout = try stdoutCollector.snapshot()
            stderr = try stderrCollector.snapshot()
            #endif
            if exited {
                #if !canImport(Darwin)
                stdoutCollector.wait(until: deadline)
                stderrCollector.wait(until: deadline)
                stdout = try stdoutCollector.snapshot()
                stderr = try stderrCollector.snapshot()
                #endif
                break
            }
            if let pastedCode, !sentCode, let url = try AntigravityLogin.authorizationURL(in: stdout) {
                await prompt(.browser(url, acceptsPastedCode: true))
                let code = try await Self.waitForCode(pastedCode, process: process, deadline: deadline)
                do {
                    try input.fileHandleForWriting.write(contentsOf: Data((code + "\n").utf8))
                    try input.fileHandleForWriting.close()
                } catch { throw Self.failed }
                sentCode = true
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard process.terminationStatus == 0 else {
            let message = String(decoding: stderr, as: UTF8.self)
            if message.contains(#"unexpected argument "usage""#) { throw Self.install }
            if message.contains("Please sign in to view account usage") {
                throw ProviderError.signInExpired(.antigravity)
            }
            if pastedCode != nil { throw LoginError.failed("Antigravity couldn’t sign you in. Try signing in again.") }
            throw Self.failed
        }
        guard pastedCode == nil || sentCode else { throw LoginError.invalidResponse }
        return stdout
    }

    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        #if canImport(Darwin)
        let pid = process.processIdentifier
        guard kill(pid, SIGKILL) == 0 else { return }
        // Process.waitUntilExit can stall a worker's run loop. Leave reaping to Foundation.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
        #elseif canImport(Glibc) || canImport(Musl)
        _ = kill(process.processIdentifier, SIGKILL)
        #else
        process.terminate()
        #endif
    }

    #if canImport(Darwin)
    private static func drain(_ handle: FileHandle, into data: inout Data) throws {
        var bytes = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(handle.fileDescriptor, &bytes, bytes.count)
            if count == 0 || (count < 0 && errno == EAGAIN) { return }
            if count < 0 && errno == EINTR { continue }
            guard count > 0, data.count + count <= 4_194_304 else { throw failed }
            data.append(contentsOf: bytes.prefix(count))
        }
    }
    #else
    private final class PipeCollector: @unchecked Sendable {
        private static let limit = 4_194_304
        private let condition = NSCondition()
        private var data = Data()
        private var overflowed = false
        private var finished = false

        init(handle: FileHandle) {
            let thread = Thread { [self] in
                while true {
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { break }
                    let stop = condition.withLock {
                        if data.count + chunk.count > Self.limit {
                            overflowed = true
                            return true
                        }
                        data.append(chunk)
                        return false
                    }
                    if stop { break }
                }
                condition.withLock {
                    finished = true
                    condition.broadcast()
                }
            }
            thread.stackSize = 1 << 20
            thread.start()
        }

        func snapshot() throws -> Data {
            try condition.withLock {
                if overflowed { throw AntigravityCLI.failed }
                return data
            }
        }

        func wait(until deadline: ContinuousClock.Instant) {
            let remaining = ContinuousClock.now.duration(to: deadline)
            let seconds = max(0, Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18)
            let limit = Date().addingTimeInterval(min(seconds, 1))
            condition.withLock {
                while !finished, condition.wait(until: limit) {}
            }
        }
    }
    #endif

    private static func waitForCode(
        _ input: AsyncStream<String>, process: Process, deadline: ContinuousClock.Instant
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { tasks in
            defer { tasks.cancelAll() }
            tasks.addTask {
                var iterator = input.makeAsyncIterator()
                guard let value = await iterator.next() else {
                    try Task.checkCancellation()
                    throw LoginError.cancelled
                }
                let code = value.trimmed
                guard !code.isEmpty, code.utf8.count <= 8192, !code.contains(where: \.isNewline) else {
                    throw LoginError.invalidCode
                }
                return code
            }
            tasks.addTask {
                while process.isRunning {
                    guard ContinuousClock.now < deadline else { throw timedOut }
                    try await Task.sleep(for: .milliseconds(200))
                }
                throw failed
            }
            guard let code = try await tasks.next() else { throw LoginError.cancelled }
            return code
        }
    }
}
