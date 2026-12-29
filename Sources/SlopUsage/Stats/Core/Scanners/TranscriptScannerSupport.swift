import Foundation

enum TranscriptParseSupport {
    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoWhole = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    /// Parses an ISO-8601 timestamp string or numeric epoch (seconds or milliseconds) to epoch milliseconds.
    static func parseTimestampMs(_ value: Any?) -> Int64? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let date = SlopUsageISO8601.date(from: trimmed)
                ?? (try? isoFractional.parse(trimmed))
                ?? (try? isoWhole.parse(trimmed)) {
                return Int64((date.timeIntervalSince1970 * 1000.0).rounded())
            }
            return nil
        }
        if let number = finiteDouble(value) {
            let ms = number > 1e12 ? number : number * 1000.0
            guard ms.isFinite, ms > 0 else { return nil }
            return Int64(ms.rounded())
        }
        return nil
    }

    static func tokenCount(_ value: Any?) -> Int {
        guard let number = finiteDouble(value), number > 0 else { return 0 }
        return Int(number.rounded(.towardZero))
    }

    static func finiteDouble(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, !isBoolean(number) {
            let d = number.doubleValue
            return d.isFinite ? d : nil
        }
        if let d = value as? Double, d.isFinite { return d }
        if let i = value as? Int { return Double(i) }
        return nil
    }

    static func isBoolean(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        // JSON numbers are never one byte wide here; booleans always are.
        String(cString: number.objCType) == "c"
        #endif
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Walks `root` recursively and returns matching regular files.
    static func findFiles(
        under root: URL,
        matchingExtension ext: String? = nil,
        exactFileName: String? = nil,
        fileManager: FileManager = .default
    ) -> [URL] {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true
            else { continue }
            if let exactFileName {
                guard fileURL.lastPathComponent == exactFileName else { continue }
            } else if let ext {
                guard fileURL.pathExtension.lowercased() == ext else { continue }
            }
            results.append(fileURL)
        }
        return results.sorted { $0.path < $1.path }
    }

    /// Reads the UTF-8 lines of `fileURL` that contain a marker, one chunk at a time: logs reach hundreds of
    /// megabytes, and most lines have no usage in them.
    static func forEachLine(in fileURL: URL, containingAny markers: [String], body: (String) -> Void) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return }
        defer { try? handle.close() }

        let markers = markers.map { Data($0.utf8) }
        func visit(_ line: Data) {
            guard markers.contains(where: { line.range(of: $0) != nil }),
                  let text = String(data: line.last == 0x0D ? line.dropLast() : line, encoding: .utf8)
            else { return }
            body(text)
        }

        // The start of a line whose end isn't read yet.
        var rest = Data()
        /// False at the end of the file.
        func visitChunk() -> Bool {
            guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            var start = chunk.startIndex
            while let end = chunk[start...].firstIndex(of: 0x0A) {
                visit(rest.isEmpty ? chunk[start..<end] : rest + chunk[start..<end])
                rest = Data()
                start = chunk.index(after: end)
            }
            rest += chunk[start...]
            return true
        }
        #if canImport(Darwin)
        // Without a pool, everything Foundation makes while parsing stays in memory until the whole scan ends.
        while autoreleasepool(invoking: visitChunk) {}
        #else
        while visitChunk() {}
        #endif
        visit(rest)
    }

    static func expandHome(_ path: String, home: URL) -> URL {
        if path == "~" { return home }
        if path.hasPrefix("~/") {
            return home.appendingPathComponent(String(path.dropFirst(2)))
        }
        return URL(fileURLWithPath: path)
    }
}

struct StatsFileFingerprint: Codable, Hashable, Sendable {
    let size: Int64
    let mtimeMs: Int64

    static func measure(at url: URL, includingWAL: Bool = false) -> StatsFileFingerprint? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              let modified = attrs[.modificationDate] as? Date
        else { return nil }
        var totalSize = size
        var latestMtime = Int64((modified.timeIntervalSince1970 * 1000.0).rounded())
        if includingWAL {
            let walURL = URL(fileURLWithPath: url.path + "-wal")
            if let walAttrs = try? FileManager.default.attributesOfItem(atPath: walURL.path),
               let walSize = (walAttrs[.size] as? NSNumber)?.int64Value,
               let walMod = walAttrs[.modificationDate] as? Date {
                totalSize &+= walSize
                latestMtime = max(latestMtime, Int64((walMod.timeIntervalSince1970 * 1000.0).rounded()))
            }
        }
        return StatsFileFingerprint(size: totalSize, mtimeMs: latestMtime)
    }
}

struct CachedScannedFile: Codable, Hashable, Sendable {
    let fingerprint: StatsFileFingerprint
    let records: [StatsRecord]
}

/// Disk-backed incremental cache of parsed local log/database files keyed by canonical file path.
struct StatsScanCache: Codable, Sendable {
    static let currentVersion = 1
    var version: Int = Self.currentVersion
    var files: [String: CachedScannedFile] = [:]

    static func load(from url: URL = StatsStoragePaths.scanCacheURL()) -> StatsScanCache {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(StatsScanCache.self, from: data),
              decoded.version == currentVersion
        else {
            return StatsScanCache()
        }
        return decoded
    }

    func save(to url: URL = StatsStoragePaths.scanCacheURL()) {
        do {
            try StatsStoragePaths.ensureParentDirectory(for: url)
            let data = try JSONEncoder().encode(self)
            try data.write(to: url, options: .atomic)
        } catch {
            AppLog.warn(.cache, "stats scan cache save failed: \(error.logDescription)")
        }
    }

    /// Reads `url` using the cached records when its fingerprint is unchanged, otherwise calls `parse`.
    mutating func records(
        for url: URL,
        includingWAL: Bool = false,
        parse: (URL) -> [StatsRecord]
    ) -> [StatsRecord] {
        let key = url.resolvingSymlinksInPath().path
        guard let fingerprint = StatsFileFingerprint.measure(at: url, includingWAL: includingWAL) else {
            return []
        }
        if let cached = files[key], cached.fingerprint == fingerprint {
            return cached.records
        }
        let parsed = parse(url)
        files[key] = CachedScannedFile(fingerprint: fingerprint, records: parsed)
        return parsed
    }

    mutating func prune(keeping activeKeys: Set<String>) {
        files = files.filter { activeKeys.contains($0.key) }
    }
}

struct LocalProviderScanOutput: Sendable {
    let provider: StatsProvider
    let scannedFiles: Int
    let records: [StatsRecord]
    let visitedPaths: Set<String>
}
