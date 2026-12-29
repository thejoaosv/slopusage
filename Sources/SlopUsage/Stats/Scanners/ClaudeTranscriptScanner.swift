import Foundation

/// Scans Claude Code local JSONL transcripts under `~/.claude/projects` (or `$CLAUDE_CONFIG_DIR/projects`).
/// Matches t3code's `claudeUsage.ts` parser, including 1-hour cache writes, thinking tokens,
/// advisor iterations, and `message.id:requestId` deduplication keys.
enum ClaudeTranscriptScanner {
    static let syntheticModel = "<synthetic>"
    private static let markers = ["\"usage\""]

    static func defaultDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        let configDir: URL
        if let custom = environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            configDir = TranscriptParseSupport.expandHome(custom, home: home)
        } else {
            configDir = home.appendingPathComponent(".claude", isDirectory: true)
        }
        return [configDir.appendingPathComponent("projects", isDirectory: true)]
    }

    static func scan(
        directories: [URL]? = nil,
        cache: inout StatsScanCache
    ) -> LocalProviderScanOutput {
        let roots = directories ?? defaultDirectories()
        var allRecords: [StatsRecord] = []
        var visited = Set<String>()
        var fileCount = 0

        for root in roots {
            for file in TranscriptParseSupport.findFiles(under: root, matchingExtension: "jsonl") {
                let canonical = file.resolvingSymlinksInPath().path
                guard visited.insert(canonical).inserted else { continue }
                fileCount += 1
                allRecords.append(contentsOf: cache.records(for: file, parse: parseFile))
            }
        }

        return LocalProviderScanOutput(
            provider: .claude,
            scannedFiles: fileCount,
            records: allRecords,
            visitedPaths: visited
        )
    }

    static func parseFile(_ fileURL: URL) -> [StatsRecord] {
        var results: [StatsRecord] = []
        TranscriptParseSupport.forEachLine(in: fileURL) { line in
            guard TranscriptParseSupport.lineContainsAnyMarker(line, markers: markers) else { return }
            results.append(contentsOf: parseLine(line))
        }
        return results
    }

    static func parseLine(_ line: String) -> [StatsRecord] {
        guard let data = line.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        return parseObject(raw)
    }

    private static func parseObject(_ record: [String: Any]) -> [StatsRecord] {
        guard record["type"] as? String == "assistant",
              let message = record["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let timestampMs = TranscriptParseSupport.parseTimestampMs(record["timestamp"]),
              let model = TranscriptParseSupport.nonEmptyString(message["model"]),
              model != syntheticModel
        else { return [] }

        let messageId = message["id"] as? String
        let requestId = record["requestId"] as? String
        let dedupeKey: String? = (messageId == nil && requestId == nil)
            ? nil
            : "claude:\(messageId ?? ""):\(requestId ?? "")"

        let sessionId = record["sessionId"] as? String ?? ""
        let speed: UsageSpeed = (usage["speed"] as? String) == "fast" ? .fast : .standard
        let reportedCost = TranscriptParseSupport.finiteDouble(record["costUSD"])

        let executorTokens = extractTokens(from: usage)
        let executor1h = extractCacheCreation1h(from: usage)
        var records: [StatsRecord] = []
        if executorTokens.total > 0 || reportedCost != nil {
            records.append(StatsRecord(
                provider: .claude,
                timestampMs: timestampMs,
                model: model,
                sessionId: sessionId,
                tokens: executorTokens,
                cacheCreation1hTokens: executor1h,
                reportedCostUsd: reportedCost,
                speed: speed,
                dedupeKey: dedupeKey
            ))
        }

        // Advisor iterations run on a separate model at its own API rates.
        if let iterations = usage["iterations"] as? [[String: Any]] {
            for (index, iteration) in iterations.enumerated() {
                guard iteration["type"] as? String == "advisor_message",
                      let advisorModel = TranscriptParseSupport.nonEmptyString(iteration["model"]),
                      advisorModel != syntheticModel
                else { continue }
                let advisorTokens = extractTokens(from: iteration)
                guard advisorTokens.total > 0 else { continue }
                records.append(StatsRecord(
                    provider: .claude,
                    timestampMs: timestampMs,
                    model: advisorModel,
                    sessionId: sessionId,
                    tokens: advisorTokens,
                    cacheCreation1hTokens: extractCacheCreation1h(from: iteration),
                    reportedCostUsd: nil,
                    speed: speed,
                    dedupeKey: dedupeKey.map { "\($0):advisor:\(index)" }
                ))
            }
        }

        return records
    }

    private static func extractTokens(from usage: [String: Any]) -> TokenCounts {
        let output = TranscriptParseSupport.tokenCount(usage["output_tokens"])
        let details = usage["output_tokens_details"] as? [String: Any]
        let thinking = TranscriptParseSupport.tokenCount(details?["thinking_tokens"])
        return TokenCounts(
            uncachedInput: TranscriptParseSupport.tokenCount(usage["input_tokens"]),
            cachedInput: TranscriptParseSupport.tokenCount(usage["cache_read_input_tokens"]),
            cacheCreation: TranscriptParseSupport.tokenCount(usage["cache_creation_input_tokens"]),
            output: output,
            reasoning: min(output, thinking)
        )
    }

    private static func extractCacheCreation1h(from usage: [String: Any]) -> Int {
        guard let split = usage["cache_creation"] as? [String: Any] else { return 0 }
        return TranscriptParseSupport.tokenCount(split["ephemeral_1h_input_tokens"])
    }
}
