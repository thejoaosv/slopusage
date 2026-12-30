#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import WinSDK
#endif
import Foundation

extension AntigravityCLI {
    func home(_ profile: Foundation.UUID) -> URL {
        root.appending(path: profile.uuidString, directoryHint: .isDirectory)
    }

    func checkRoot(create: Bool = false) throws {
        let fm = FileManager.default
        for directory in [root.deletingLastPathComponent(), root] {
            if create {
                #if os(Windows)
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                #else
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                #endif
            }
            var attributes = try fm.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw ProviderError.signInExpired(.antigravity)
            }
            #if os(Windows)
            try checkWindowsEntry(directory, expectDirectory: true)
            #else
            guard Self.ownerID(in: attributes) == getuid(),
                  var mode = attributes[.posixPermissions] as? Int else {
                throw ProviderError.signInExpired(.antigravity)
            }
            // Linux distros with user-private groups (umask 0002) create parent folders with 0775.
            // Tighten group-writable (never world-writable) directories owned by us to 0700 when creating profiles.
            if create, mode & 0o002 == 0, mode & 0o020 != 0 {
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
                attributes = try fm.attributesOfItem(atPath: directory.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory,
                      Self.ownerID(in: attributes) == getuid(),
                      let updatedMode = attributes[.posixPermissions] as? Int else {
                    throw ProviderError.signInExpired(.antigravity)
                }
                mode = updatedMode
            }
            guard mode & 0o022 == 0 else {
                throw ProviderError.signInExpired(.antigravity)
            }
            #endif
        }
    }

    #if !os(Windows)
    private static func ownerID(in attributes: [FileAttributeKey: Any]) -> uid_t? {
        if let uid = attributes[.ownerAccountID] as? uid_t { return uid }
        if let n = attributes[.ownerAccountID] as? NSNumber { return uid_t(n.uint32Value) }
        if let i = attributes[.ownerAccountID] as? Int { return uid_t(exactly: i) }
        return nil
    }
    #endif

    func checkHome(_ directory: URL) throws {
        try checkRoot()
        let fm = FileManager.default
        let attributes = try fm.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw ProviderError.signInExpired(.antigravity)
        }
        #if os(Windows)
        try checkWindowsEntry(directory, expectDirectory: true)
        #else
        guard attributes[.posixPermissions] as? Int == 0o700,
              Self.ownerID(in: attributes) == getuid() else {
            throw ProviderError.signInExpired(.antigravity)
        }
        #endif
        var pendingLog: String?
        var directories = [(directory, "")]
        while let (parent, prefix) = directories.popLast() {
            for entry in try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
                let path = prefix + entry.lastPathComponent
                let info = try fm.attributesOfItem(atPath: entry.path)
                switch info[.type] as? FileAttributeType {
                case .typeDirectory:
                    #if os(Windows)
                    try checkWindowsEntry(entry, expectDirectory: true)
                    #endif
                    directories.append((entry, path + "/"))
                case .typeRegular:
                    #if os(Windows)
                    try checkWindowsEntry(entry, expectDirectory: false)
                    #else
                    guard info[.referenceCount] as? Int == 1 else { throw ProviderError.signInExpired(.antigravity) }
                    #endif
                    if path == pendingLog { pendingLog = nil }
                case .typeSymbolicLink where path == ".gemini/antigravity-cli/cli.log":
                    // agy links cli.log to its current log. Verify the file on descent without following the link.
                    let target = try fm.destinationOfSymbolicLink(atPath: entry.path)
                    guard target.wholeMatch(of: #/log/cli-[0-9]{8}_[0-9]{6}\.log/#) != nil else {
                        throw ProviderError.signInExpired(.antigravity)
                    }
                    pendingLog = prefix + target
                default: throw ProviderError.signInExpired(.antigravity)
                }
            }
        }
        guard pendingLog == nil else { throw ProviderError.signInExpired(.antigravity) }
    }

    #if os(Windows)
    /// Rejects NTFS reparse points (directory junctions and symlinks) and multi-link files (hard links).
    private func checkWindowsEntry(_ url: URL, expectDirectory: Bool) throws {
        let path = url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
        try path.withCString(encodedAs: UTF16.self) { wide in
            let attrs = GetFileAttributesW(wide)
            guard attrs != INVALID_FILE_ATTRIBUTES,
                  (attrs & DWORD(FILE_ATTRIBUTE_REPARSE_POINT)) == 0,
                  ((attrs & DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0) == expectDirectory else {
                throw ProviderError.signInExpired(.antigravity)
            }
            guard !expectDirectory else { return }
            let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
            let handle = CreateFileW(wide, 0, share, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            guard let handle, handle != INVALID_HANDLE_VALUE else {
                throw ProviderError.signInExpired(.antigravity)
            }
            defer { CloseHandle(handle) }
            var info = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(handle, &info), info.nNumberOfLinks == 1 else {
                throw ProviderError.signInExpired(.antigravity)
            }
        }
    }
    #endif

    /// agy starts a new log on every run and never deletes old ones, so keep only the one `cli.log`
    /// points to. Call after `checkHome`, which rules out links and shared files in the folder.
    func pruneLogs(_ directory: URL) {
        let fm = FileManager.default
        let folder = directory.appending(path: ".gemini/antigravity-cli", directoryHint: .isDirectory)
        let current = try? fm.destinationOfSymbolicLink(atPath: folder.appending(path: "cli.log").path)
        guard let names = try? fm.contentsOfDirectory(atPath: folder.appending(path: "log").path) else { return }
        for name in names where "log/" + name != current && name.wholeMatch(of: #/cli-[0-9]{8}_[0-9]{6}\.log/#) != nil {
            do { try fm.removeItem(at: folder.appending(path: "log/" + name)) } catch {
                AppLog.error(LogTag.auth("antigravity"), "could not remove an old CLI log")
            }
        }
    }

    private func pending(_ id: Foundation.UUID) -> URL {
        home(id).appending(path: ".slopusage-pending")
    }

    func markPending(_ id: Foundation.UUID) throws {
        try checkHome(home(id))
        try Data().write(to: pending(id), options: .withoutOverwriting)
    }

    func accept(_ id: Foundation.UUID) throws {
        try checkHome(home(id))
        try FileManager.default.removeItem(at: pending(id))
    }

    @MainActor
    func recoverInterruptedSignIns(defaults: UserDefaults) {
        do {
            let stored = defaults.object(forKey: AccountStore.storageKey) ?? Data("[]".utf8)
            guard let data = stored as? Data, let entries = try JSONSerialization.jsonObject(with: data) as? [Any] else {
                throw ProviderError.invalidResponse
            }
            let ids = Set(entries.compactMap { entry -> Foundation.UUID? in
                let profile = (entry as? [String: Any])?["antigravityProfile"] as? [String: Any]
                return (profile?["id"] as? String).flatMap(Foundation.UUID.init)
            })
            recoverInterruptedSignIns(keeping: ids)
        } catch {
            AppLog.error(LogTag.auth("antigravity"), "could not recover interrupted sign-ins")
        }
    }

    func recoverInterruptedSignIns(keeping ids: Set<Foundation.UUID>) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return }
        do {
            try checkRoot()
            for name in try fm.contentsOfDirectory(atPath: root.path) {
                guard let id = Foundation.UUID(uuidString: name), name == id.uuidString,
                      (try? fm.attributesOfItem(atPath: home(id).path)[.type] as? FileAttributeType) == .typeDirectory,
                      (try? fm.attributesOfItem(atPath: pending(id).path)[.type] as? FileAttributeType) == .typeRegular else { continue }
                do {
                    if ids.contains(id) { try accept(id) } else { try remove(profile: id) }
                } catch {
                    AppLog.error(LogTag.auth("antigravity"), "could not recover an interrupted sign-in")
                }
            }
        } catch CocoaError.fileReadNoSuchFile {
            return
        } catch {
            AppLog.error(LogTag.auth("antigravity"), "could not recover interrupted sign-ins")
        }
    }
}
