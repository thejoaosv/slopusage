import Foundation

/// Background actor that runs incremental local transcript & database scans off the main actor.
actor StatsScannerActor {
    private let cacheURL: URL
    /// In-memory cache avoids re-decoding multi-megabyte `scan-cache-v1.json` on every incremental rescan.
    private var cachedScan: StatsScanCache?

    init(cacheURL: URL = StatsStoragePaths.scanCacheURL()) {
        self.cacheURL = cacheURL
    }

    struct ScanOutput: Sendable {
        let records: [StatsRecord]
        let sources: [StatsSourceReport]
    }

    func scanAll(ignoreCache: Bool = false) -> ScanOutput {
        var cache: StatsScanCache
        if ignoreCache {
            cache = StatsScanCache()
            cache.isDirty = true
        } else if let inMemory = cachedScan {
            cache = inMemory
        } else {
            cache = StatsScanCache.load(from: cacheURL)
        }

        let outputs: [LocalProviderScanOutput] = [
            ClaudeTranscriptScanner.scan(cache: &cache),
            CodexTranscriptScanner.scan(cache: &cache),
            CopilotTranscriptScanner.scan(cache: &cache),
            OpenCodeDatabaseScanner.scan(cache: &cache),
            AntigravityDatabaseScanner.scan(cache: &cache),
            PiTranscriptScanner.scan(cache: &cache),
            MuseTranscriptScanner.scan(cache: &cache),
            GrokTranscriptScanner.scan(cache: &cache)
        ]

        var activePaths = Set<String>()
        var totalCount = 0
        for output in outputs {
            activePaths.formUnion(output.visitedPaths)
            totalCount += output.records.count
        }

        var allRecords: [StatsRecord] = []
        allRecords.reserveCapacity(totalCount)
        var sources: [StatsSourceReport] = []

        for output in outputs {
            allRecords.append(contentsOf: output.records)
            if output.scannedFiles > 0 || !output.records.isEmpty {
                sources.append(StatsSourceReport(
                    provider: output.provider,
                    origin: .localLogs,
                    scannedFiles: output.scannedFiles,
                    records: output.records.count
                ))
            }
        }

        cache.prune(keeping: activePaths)
        cache.save(to: cacheURL)
        cachedScan = cache
        return ScanOutput(records: allRecords, sources: sources)
    }
}
