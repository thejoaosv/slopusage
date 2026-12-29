import Foundation

/// SlopUsage's first builds kept their own data under the names of OpenUsage, the app it is forked from.
/// This moves that data to SlopUsage's names once. It only touches this app's settings, the Keychain items
/// of accounts and hubs listed in them, and the Stats folder, which OpenUsage doesn't have.
@MainActor
enum FormerNamesMigration {
    static let doneKey = "slopusage.formerNames.moved"
    private static let formerPrefix = "openusage."

    static func run(
        defaults: UserDefaults = .standard,
        support: URL = .applicationSupportDirectory,
        moveSecret: (_ id: UUID, _ from: String, _ to: String) throws -> Void = moveKeychainItem
    ) {
        guard !defaults.bool(forKey: doneKey) else { return }

        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(formerPrefix) {
            let renamed = "slopusage." + key.dropFirst(formerPrefix.count)
            if defaults.object(forKey: renamed) == nil { defaults.set(value, forKey: renamed) }
            defaults.removeObject(forKey: key)
        }

        let files = FileManager.default
        let stats = support.appending(path: "OpenUsage/Stats")
        let destination = support.appending(path: "SlopUsage/Stats")
        if files.fileExists(atPath: stats.path), !files.fileExists(atPath: destination.path) {
            do {
                try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.moveItem(at: stats, to: destination)
            } catch {
                // Stats rebuilds what it can from the logs, so this doesn't hold up the rest.
                AppLog.error(.config, "could not move the stats folder to its new name: \(error.logDescription)")
            }
        }

        var movedAll = true
        for (storageKey, from, to) in [
            (AccountStore.storageKey, "com.robinebers.openusage.accounts", KeychainCredentialVault.service),
            (AccountStore.hubsStorageKey, "com.robinebers.openusage.cliproxy-hubs", KeychainHubKeyVault.service)
        ] {
            for id in ids(in: defaults.data(forKey: storageKey)) {
                do {
                    try moveSecret(id, from, to)
                } catch {
                    movedAll = false
                    AppLog.error(.config, "could not move a Keychain item to its new name, trying again next launch: \(error.logDescription)")
                }
            }
        }
        if movedAll { defaults.set(true, forKey: doneKey) }
    }

    /// Every stored entry's id, including entries this build can't otherwise read.
    private static func ids(in data: Data?) -> [UUID] {
        guard let data, let entries = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return entries.compactMap { (($0 as? [String: Any])?["id"] as? String).flatMap(UUID.init) }
    }

    /// Deletes the old item only once the new one reads back. A sign-in already saved under the new name is newer, so it stays.
    private nonisolated static func moveKeychainItem(_ id: UUID, from: String, to: String) throws {
        let old = KeychainItems(service: from)
        let new = KeychainItems(service: to)
        guard let secret = try old.load(id) else { return }
        if try new.load(id) == nil { try new.save(secret, for: id) }
        guard try new.load(id) != nil else { throw CredentialVaultError.missingCredential }
        try old.delete(id)
    }
}
