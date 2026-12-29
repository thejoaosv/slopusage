import Foundation

/// Background actor that runs incremental local transcript & database scans off the main actor.
actor StatsScannerActor {
    private let cacheURL: URL

    init(cacheURL: URL = StatsStoragePaths.scanCacheURL()) {
        self.cacheURL = cacheURL
    }

    struct ScanOutput: Sendable {
        let records: [StatsRecord]
        let sources: [StatsSourceReport]
    }

    func scanAll(ignoreCache: Bool = false) -> ScanOutput {
        var cache = ignoreCache ? StatsScanCache() : StatsScanCache.load(from: cacheURL)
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
        var allRecords: [StatsRecord] = []
        var sources: [StatsSourceReport] = []

        for output in outputs {
            activePaths.formUnion(output.visitedPaths)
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
        return ScanOutput(records: allRecords, sources: sources)
    }
}
