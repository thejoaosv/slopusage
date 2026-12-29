import Foundation

enum ReleaseVersion {
    /// Holds the newest stable version, in the newest stable release.
    static let latestURL = URL(string: "https://github.com/thejoaosv/slopusage/releases/latest/download/slopusage-version.txt")!

    /// The version in the file at `latestURL`. Nil for anything else, such as an error page.
    static func parse(_ data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return numbers(text[...]) == nil ? nil : text
    }

    /// Only a plain release counts as newer, and a development build is never behind.
    static func isNewer(_ latest: String, than current: String) -> Bool {
        let currentParts = current.split(separator: "-", maxSplits: 1)
        guard let new = numbers(latest[...]), let old = currentParts.first.flatMap(numbers) else { return false }
        // A test build is older than the release it leads to.
        return new == old ? currentParts.count == 2 : old.lexicographicallyPrecedes(new)
    }

    private static func numbers(_ version: Substring) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.count == 3 && !parts.contains(nil) ? parts.compactMap { $0 } : nil
    }
}
