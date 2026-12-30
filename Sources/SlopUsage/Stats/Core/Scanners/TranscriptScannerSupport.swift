import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(ucrt)
import ucrt
#endif

enum TranscriptParseSupport {
    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoWhole = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    /// Parses an ISO-8601 timestamp string or numeric epoch (seconds or milliseconds) to epoch milliseconds.
    static func parseTimestampMs(_ value: Any?) -> Int64? {
        if let string = value as? String {
            if let fastMs = SlopUsageISO8601.timestampMs(from: string) {
                return fastMs
            }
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
        if !string.isEmpty,
           let first = string.utf8.first, first > 0x20,
           let last = string.utf8.last, last > 0x20 {
            return string
        }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    struct DiscoveredFile: Sendable {
        let url: URL
        let canonicalPath: String
        let prefetchedFingerprint: StatsFileFingerprint?
    }

    /// Walks `root` recursively and returns matching regular files.
    static func findFiles(
        under root: URL,
        matchingExtension ext: String? = nil,
        exactFileName: String? = nil,
        fileManager: FileManager = .default
    ) -> [URL] {
        let exts: Set<String>? = ext.map { [$0.lowercased()] }
        return findFilesWithMetadata(
            under: root,
            matchingExtensions: exts,
            exactFileName: exactFileName,
            fileManager: fileManager
        ).map(\.url)
    }

    /// Single-pass directory walk that prefetches file size & mtime alongside regular-file checks,
    /// avoiding redundant `stat()` syscalls and repeated directory traversals.
    static func findFilesWithMetadata(
        under root: URL,
        matchingExtensions exts: Set<String>? = nil,
        exactFileName: String? = nil,
        excludingFileNames: Set<String> = [],
        fileManager: FileManager = .default
    ) -> [DiscoveredFile] {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let keySet = Set(keys)
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        let rootCanonical = root.resolvingSymlinksInPath().path
        let rootRaw = root.path
        let privateRootCanonical = "/private" + rootCanonical
        var sawSymlink = false

        var results: [DiscoveredFile] = []
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keySet) else { continue }
            let isSymlink = values.isSymbolicLink == true
            if isSymlink { sawSymlink = true }
            guard values.isRegularFile == true else { continue }
            let fileName = fileURL.lastPathComponent
            if !excludingFileNames.isEmpty, excludingFileNames.contains(fileName) { continue }
            if let exactFileName {
                guard fileName == exactFileName else { continue }
            } else if let exts {
                guard exts.contains(fileURL.pathExtension.lowercased()) else { continue }
            }
            let canonical: String
            if isSymlink || sawSymlink {
                canonical = fileURL.resolvingSymlinksInPath().path
            } else {
                let raw = fileURL.path
                if raw.hasPrefix(rootCanonical) {
                    canonical = raw
                } else if raw.hasPrefix(privateRootCanonical) {
                    canonical = String(raw.dropFirst("/private".count))
                } else if rootCanonical != rootRaw, raw.hasPrefix(rootRaw) {
                    canonical = rootCanonical + raw.dropFirst(rootRaw.count)
                } else {
                    canonical = fileURL.resolvingSymlinksInPath().path
                }
            }
            let fingerprint: StatsFileFingerprint?
            if !isSymlink, let size = values.fileSize, let modified = values.contentModificationDate {
                fingerprint = StatsFileFingerprint(
                    size: Int64(size),
                    mtimeMs: Int64((modified.timeIntervalSince1970 * 1000.0).rounded())
                )
            } else {
                fingerprint = nil
            }
            results.append(DiscoveredFile(url: fileURL, canonicalPath: canonical, prefetchedFingerprint: fingerprint))
        }
        return results.sorted { $0.url.path < $1.url.path }
    }

    /// Scans discovered files with incremental cache lookup and parallel parsing across CPU cores
    /// for all uncached/modified files. Preserves deterministic file order in the returned records.
    static func scanFiles(
        provider: StatsProvider,
        files: [DiscoveredFile],
        cache: inout StatsScanCache,
        includingWAL: Bool = false,
        parse: @escaping @Sendable (URL) -> [StatsRecord]
    ) -> LocalProviderScanOutput {
        var visited = Set<String>()
        visited.reserveCapacity(files.count)

        struct Slot {
            let canonical: String
            let url: URL
            let fingerprint: StatsFileFingerprint?
            let cachedRecords: [StatsRecord]?
        }

        var slots: [Slot] = []
        slots.reserveCapacity(files.count)
        var uncachedIndices: [Int] = []

        for file in files {
            guard visited.insert(file.canonicalPath).inserted else { continue }
            let fingerprint: StatsFileFingerprint?
            if !includingWAL, let prefetched = file.prefetchedFingerprint {
                fingerprint = prefetched
            } else {
                fingerprint = StatsFileFingerprint.measure(at: file.url, includingWAL: includingWAL)
            }
            guard let fingerprint else {
                slots.append(Slot(canonical: file.canonicalPath, url: file.url, fingerprint: nil, cachedRecords: []))
                continue
            }
            if let cached = cache.files[file.canonicalPath], cached.fingerprint == fingerprint {
                slots.append(Slot(canonical: file.canonicalPath, url: file.url, fingerprint: fingerprint, cachedRecords: cached.records))
            } else {
                uncachedIndices.append(slots.count)
                slots.append(Slot(canonical: file.canonicalPath, url: file.url, fingerprint: fingerprint, cachedRecords: nil))
            }
        }

        var parsedResults: [[StatsRecord]] = Array(repeating: [], count: uncachedIndices.count)
        if uncachedIndices.count == 1 {
            let idx = uncachedIndices[0]
            parsedResults[0] = parse(slots[idx].url)
        } else if uncachedIndices.count > 1 {
            let urls = uncachedIndices.map { slots[$0].url }
            parsedResults.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let base = buffer.baseAddress!
                DispatchQueue.concurrentPerform(iterations: urls.count) { i in
                    base[i] = parse(urls[i])
                }
            }
        }

        var uncachedPos = 0
        var totalRecords = 0
        for (idx, slot) in slots.enumerated() {
            if let cached = slot.cachedRecords {
                totalRecords += cached.count
            } else {
                let parsed = parsedResults[uncachedPos]
                uncachedPos += 1
                totalRecords += parsed.count
                if let fp = slot.fingerprint {
                    cache.files[slot.canonical] = CachedScannedFile(fingerprint: fp, records: parsed)
                }
            }
            _ = idx
        }

        var allRecords: [StatsRecord] = []
        allRecords.reserveCapacity(totalRecords)
        uncachedPos = 0
        for slot in slots {
            if let cached = slot.cachedRecords {
                allRecords.append(contentsOf: cached)
            } else {
                allRecords.append(contentsOf: parsedResults[uncachedPos])
                uncachedPos += 1
            }
        }

        return LocalProviderScanOutput(
            provider: provider,
            scannedFiles: slots.count,
            records: allRecords,
            visitedPaths: visited
        )
    }

    /// Reads the UTF-8 lines of `fileURL` that contain a marker, one chunk at a time.
    static func forEachLine(in fileURL: URL, containingAny markers: [String], body: (String) -> Void) {
        forEachLineData(in: fileURL, containingAny: markers) { data in
            if let text = String(data: data, encoding: .utf8) {
                body(text)
            }
        }
    }

    /// High-throughput raw-byte line scanner using libc `memchr` + `memcmp` on 1 MB chunks.
    /// Non-matching lines (typically 75-95% of large JSONL transcripts) perform zero heap allocations.
    static func forEachLineData(
        in fileURL: URL,
        containingAny markers: [String],
        requiringAll required: [String] = [],
        body: (Data) -> Void
    ) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return }
        defer { try? handle.close() }

        let anyPatterns = markers.map { Array($0.utf8) }.filter { !$0.isEmpty }
        let allPatterns = required.map { Array($0.utf8) }.filter { !$0.isEmpty }

        @inline(__always)
        func containsPattern(_ needle: [UInt8], in haystack: UnsafePointer<UInt8>, count: Int) -> Bool {
            let nLen = needle.count
            guard nLen > 0, count >= nLen else { return false }
            let first = Int32(needle[0])
            let lastStart = count - nLen
            var pos = 0
            return needle.withUnsafeBufferPointer { nBuf in
                guard let nBase = nBuf.baseAddress else { return false }
                while pos <= lastStart {
                    guard let found = memchr(haystack.advanced(by: pos), first, lastStart - pos + 1) else {
                        return false
                    }
                    let offset = UnsafePointer(found.assumingMemoryBound(to: UInt8.self)) - haystack
                    if nLen == 1 || memcmp(haystack.advanced(by: offset), nBase, nLen) == 0 {
                        return true
                    }
                    pos = offset + 1
                }
                return false
            }
        }

        @inline(__always)
        func lineMatches(_ ptr: UnsafePointer<UInt8>, count: Int) -> Bool {
            guard count > 0 else { return false }
            if !anyPatterns.isEmpty {
                var matchedAny = false
                for p in anyPatterns {
                    if containsPattern(p, in: ptr, count: count) {
                        matchedAny = true
                        break
                    }
                }
                guard matchedAny else { return false }
            }
            for p in allPatterns {
                if !containsPattern(p, in: ptr, count: count) { return false }
            }
            return true
        }

        @inline(__always)
        func emit(_ ptr: UnsafePointer<UInt8>, rawCount: Int) {
            var len = rawCount
            if len > 0, ptr[len - 1] == 0x0D { len -= 1 }
            guard lineMatches(ptr, count: len) else { return }
            body(Data(bytes: ptr, count: len))
        }

        var rest = Data()
        func visitChunk() -> Bool {
            guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            chunk.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
                let total = rawBuf.count
                var pos = 0
                while pos < total {
                    guard let nlPtr = memchr(base.advanced(by: pos), 0x0A, total - pos) else {
                        break
                    }
                    let nlOffset = UnsafePointer(nlPtr.assumingMemoryBound(to: UInt8.self)) - base
                    let segLen = nlOffset - pos
                    if rest.isEmpty {
                        emit(base.advanced(by: pos), rawCount: segLen)
                    } else {
                        rest.append(base.advanced(by: pos), count: segLen)
                        rest.withUnsafeBytes { rBuf in
                            if let rBase = rBuf.bindMemory(to: UInt8.self).baseAddress {
                                emit(rBase, rawCount: rBuf.count)
                            }
                        }
                        rest.removeAll(keepingCapacity: true)
                    }
                    pos = nlOffset + 1
                }
                if pos < total {
                    rest.append(base.advanced(by: pos), count: total - pos)
                }
            }
            return true
        }

        #if canImport(Darwin)
        while autoreleasepool(invoking: visitChunk) {}
        #else
        while visitChunk() {}
        #endif

        if !rest.isEmpty {
            rest.withUnsafeBytes { rBuf in
                if let rBase = rBuf.bindMemory(to: UInt8.self).baseAddress {
                    emit(rBase, rawCount: rBuf.count)
                }
            }
        }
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
    var files: [String: CachedScannedFile] = [:] {
        didSet { isDirty = true }
    }
    var isDirty: Bool = false

    private enum CodingKeys: String, CodingKey {
        case version
        case files
    }

    init(version: Int = Self.currentVersion, files: [String: CachedScannedFile] = [:]) {
        self.version = version
        self.files = files
        self.isDirty = !files.isEmpty
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decode(Int.self, forKey: .version)
        self.files = try container.decode([String: CachedScannedFile].self, forKey: .files)
        self.isDirty = false
    }

    private static let memoryCacheLock = NSLock()
    private nonisolated(unsafe) static var memoryCache: [String: (fingerprint: StatsFileFingerprint, cache: StatsScanCache)] = [:]

    static func load(from url: URL = StatsStoragePaths.scanCacheURL()) -> StatsScanCache {
        let key = url.path
        let diskFingerprint = StatsFileFingerprint.measure(at: url)
        if let diskFingerprint {
            memoryCacheLock.lock()
            let hit = memoryCache[key]
            memoryCacheLock.unlock()
            if let hit, hit.fingerprint == diskFingerprint {
                return hit.cache
            }
        }
        guard let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode(StatsScanCache.self, from: data),
              decoded.version == currentVersion
        else {
            return StatsScanCache()
        }
        decoded.isDirty = false
        if let diskFingerprint {
            memoryCacheLock.lock()
            memoryCache[key] = (diskFingerprint, decoded)
            memoryCacheLock.unlock()
        }
        return decoded
    }

    mutating func save(to url: URL = StatsStoragePaths.scanCacheURL(), force: Bool = false) {
        guard force || isDirty else { return }
        do {
            try StatsStoragePaths.ensureParentDirectory(for: url)
            let data = try JSONEncoder().encode(self)
            try data.write(to: url, options: .atomic)
            isDirty = false
            if let fp = StatsFileFingerprint.measure(at: url) {
                Self.memoryCacheLock.lock()
                Self.memoryCache[url.path] = (fp, self)
                Self.memoryCacheLock.unlock()
            }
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
        guard files.keys.contains(where: { !activeKeys.contains($0) }) else { return }
        files = files.filter { activeKeys.contains($0.key) }
    }
}

struct LocalProviderScanOutput: Sendable {
    let provider: StatsProvider
    let scannedFiles: Int
    let records: [StatsRecord]
    let visitedPaths: Set<String>
}
