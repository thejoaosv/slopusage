import Foundation

/// The folder and settings the app shares with its widgets.
enum PhoneStorage {
    static let group = "group.com.thejoaosv.slopusage"
    // UserDefaults is safe to use from any thread; it just isn't marked so.
    nonisolated(unsafe) static let defaults = UserDefaults(suiteName: group) ?? .standard

    static let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        ?? URL.applicationSupportDirectory
}
