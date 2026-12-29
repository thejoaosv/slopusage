import Foundation

/// Scans GitHub Copilot CLI session logs (`~/.copilot/session-state/**/events.jsonl`).
enum CopilotTranscriptScanner {
    private static let markers = ["\"session.usage_record\""]

    static func defaultDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        let root: URL
        if let custom = environment["COPILOT_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            root = TranscriptParseSupport.expandHome(custom, home: home)
        } else {
            root = home.appendingPathComponent(".copilot", isDirectory: true)
        }
        return [root.appendingPathComponent("session-state", isDirectory: true)]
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
            for file in TranscriptParseSupport.findFiles(under: root, exactFileName: "events.jsonl") {
                let canonical = file.resolvingSymlinksInPath().path
                guard visited.insert(canonical).inserted else { continue }
                fileCount += 1
                allRecords.append(contentsOf: cache.records(for: file, parse: parseFile))
            }
        }
        return LocalProviderScanOutput(provider: .copilot, scannedFiles: fileCount, records: allRecords, visitedPaths: visited)
    }

    static func parseFile(_ fileURL: URL) -> [StatsRecord] {
        var records: [StatsRecord] = []
        TranscriptParseSupport.forEachLine(in: fileURL) { line in
            guard TranscriptParseSupport.lineContainsAnyMarker(line, markers: markers) else { return }
            if let record = parseLine(line) { records.append(record) }
        }
        return records
    }

    static func parseLine(_ line: String) -> StatsRecord? {
        guard let data = line.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              raw["type"] as? String == "session.usage_record",
              let id = TranscriptParseSupport.nonEmptyString(raw["id"]),
              let timestampMs = TranscriptParseSupport.parseTimestampMs(raw["timestamp"]),
              let payload = raw["data"] as? [String: Any],
              let usage = payload["usage"] as? [String: Any],
              let accounting = usage["accounting"] as? [String: Any],
              let sessionId = TranscriptParseSupport.nonEmptyString(accounting["sourceSessionId"]),
              let model = TranscriptParseSupport.nonEmptyString(usage["model"])
        else { return nil }

        // Copilot includes cache counters in inputTokens and reasoning in outputTokens.
        let input = TranscriptParseSupport.tokenCount(usage["inputTokens"])
        let cachedInput = min(input, TranscriptParseSupport.tokenCount(usage["cacheReadTokens"]))
        let cacheWrite = min(input - cachedInput, TranscriptParseSupport.tokenCount(usage["cacheWriteTokens"]))
        let output = TranscriptParseSupport.tokenCount(usage["outputTokens"])
        let reasoning = min(output, TranscriptParseSupport.tokenCount(usage["reasoningTokens"]))
        let tokens = TokenCounts(
            uncachedInput: input - cachedInput - cacheWrite,
            cachedInput: cachedInput,
            cacheCreation: cacheWrite,
            output: output,
            reasoning: reasoning
        )
        guard tokens.total > 0 else { return nil }

        let rateModel = ModelRateTable.normalizeDottedClaude(model.lowercased())
        return StatsRecord(
            provider: .copilot,
            timestampMs: timestampMs,
            model: model,
            rateModel: rateModel == model.lowercased() ? nil : rateModel,
            sessionId: sessionId,
            tokens: tokens,
            reportedCostUsd: nil,
            speed: .standard,
            dedupeKey: "githubCopilot:\(id)"
        )
    }
}

/// Scans Pi coding agent JSONL logs (`~/.pi/agent/sessions/**/*.jsonl`).
enum PiTranscriptScanner {
    private static let markers = ["\"usage\"", "\"session\""]
    private static let fauxProvider = "faux"

    static func defaultDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        if let custom = environment["PI_CODING_AGENT_SESSION_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return [TranscriptParseSupport.expandHome(custom, home: home)]
        }
        let agentDir: URL
        if let custom = environment["PI_CODING_AGENT_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            agentDir = TranscriptParseSupport.expandHome(custom, home: home)
        } else {
            agentDir = home.appendingPathComponent(".pi/agent", isDirectory: true)
        }
        return [agentDir.appendingPathComponent("sessions", isDirectory: true)]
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
        return LocalProviderScanOutput(provider: .pi, scannedFiles: fileCount, records: allRecords, visitedPaths: visited)
    }

    static func parseFile(_ fileURL: URL) -> [StatsRecord] {
        var sessionId = ""
        var records: [StatsRecord] = []
        TranscriptParseSupport.forEachLine(in: fileURL) { line in
            guard TranscriptParseSupport.lineContainsAnyMarker(line, markers: markers) else { return }
            if let record = parseLine(line, sessionId: &sessionId) { records.append(record) }
        }
        return records
    }

    static func parseLine(_ line: String, sessionId: inout String) -> StatsRecord? {
        guard let data = line.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = raw["type"] as? String
        else { return nil }

        if type == "session" {
            if let id = TranscriptParseSupport.nonEmptyString(raw["id"]) { sessionId = id }
            return nil
        }

        guard let id = TranscriptParseSupport.nonEmptyString(raw["id"]),
              let timestampStr = TranscriptParseSupport.nonEmptyString(raw["timestamp"]),
              let timestampMs = TranscriptParseSupport.parseTimestampMs(timestampStr)
        else { return nil }

        let source: [String: Any]
        switch type {
        case "message":
            guard let msg = raw["message"] as? [String: Any],
                  let role = msg["role"] as? String,
                  role == "assistant" || role == "toolResult"
            else { return nil }
            source = msg
        case "usage", "compaction", "branch_summary":
            source = raw
        default:
            return nil
        }

        guard let usage = source["usage"] as? [String: Any] else { return nil }
        if let provider = source["provider"] as? String, provider == fauxProvider { return nil }

        let providerName = TranscriptParseSupport.nonEmptyString(source["provider"])
        let rawModel = TranscriptParseSupport.nonEmptyString(source["responseModel"])
            ?? TranscriptParseSupport.nonEmptyString(source["model"])
        let model: String
        let rateModel: String?
        if let providerName, let rawModel {
            model = "\(providerName)/\(rawModel)"
            rateModel = rawModel
        } else {
            model = "Tools/summaries"
            rateModel = nil
        }

        let output = TranscriptParseSupport.tokenCount(usage["output"])
        let tokens = TokenCounts(
            uncachedInput: TranscriptParseSupport.tokenCount(usage["input"]),
            cachedInput: TranscriptParseSupport.tokenCount(usage["cacheRead"]),
            cacheCreation: TranscriptParseSupport.tokenCount(usage["cacheWrite"]),
            output: output,
            reasoning: min(output, TranscriptParseSupport.tokenCount(usage["reasoning"]))
        )
        let cache1h = min(tokens.cacheCreation, TranscriptParseSupport.tokenCount(usage["cacheWrite1h"]))
        let costObj = usage["cost"] as? [String: Any]
        let rawCost = TranscriptParseSupport.finiteDouble(costObj?["total"])
        let reportedCost = (rawCost ?? 0) > 0 ? rawCost : nil
        guard tokens.total > 0 || reportedCost != nil else { return nil }

        return StatsRecord(
            provider: .pi,
            timestampMs: timestampMs,
            model: model,
            rateModel: rateModel,
            sessionId: sessionId,
            tokens: tokens,
            cacheCreation1hTokens: cache1h,
            reportedCostUsd: reportedCost,
            speed: .standard,
            dedupeKey: "pi:\(id):\(timestampStr):\(model)"
        )
    }
}

/// Scans Muse Code session JSONL files (`~/.muse/sessions/**/session.jsonl`).
enum MuseTranscriptScanner {
    private static let markers = ["\"model_completed\"", "\"automated_review_completed\""]

    static func defaultDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        let root: URL
        if let custom = environment["MUSE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            root = TranscriptParseSupport.expandHome(custom, home: home)
        } else {
            root = home.appendingPathComponent(".muse", isDirectory: true)
        }
        return [root.appendingPathComponent("sessions", isDirectory: true)]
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
            for file in TranscriptParseSupport.findFiles(under: root, exactFileName: "session.jsonl") {
                let canonical = file.resolvingSymlinksInPath().path
                guard visited.insert(canonical).inserted else { continue }
                fileCount += 1
                allRecords.append(contentsOf: cache.records(for: file, parse: parseFile))
            }
        }
        return LocalProviderScanOutput(provider: .muse, scannedFiles: fileCount, records: allRecords, visitedPaths: visited)
    }

    static func parseFile(_ fileURL: URL) -> [StatsRecord] {
        var records: [StatsRecord] = []
        TranscriptParseSupport.forEachLine(in: fileURL) { line in
            guard TranscriptParseSupport.lineContainsAnyMarker(line, markers: markers) else { return }
            if let record = parseLine(line) { records.append(record) }
        }
        return records
    }

    static func parseLine(_ line: String) -> StatsRecord? {
        guard let data = line.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              raw["record_type"] as? String == "event",
              raw["payload_type"] as? String == "runtime.session",
              let id = TranscriptParseSupport.nonEmptyString(raw["id"]),
              let recordedAt = TranscriptParseSupport.finiteDouble(raw["recorded_at"]),
              recordedAt >= 0,
              let stream = raw["stream"] as? [String: Any],
              stream["kind"] as? String == "session",
              let sessionId = TranscriptParseSupport.nonEmptyString(stream["id"]),
              let payload = raw["payload"] as? [String: Any],
              let event = payload["event"] as? [String: Any],
              let kind = event["kind"] as? String,
              kind == "model_completed" || kind == "automated_review_completed",
              let usage = event["usage"] as? [String: Any]
        else { return nil }

        let model: String?
        if let m = TranscriptParseSupport.nonEmptyString(event["model"]) {
            model = m
        } else if let mObj = event["model"] as? [String: Any] {
            model = TranscriptParseSupport.nonEmptyString(mObj["model_id"])
        } else {
            model = nil
        }
        guard let model else { return nil }

        let input = TranscriptParseSupport.tokenCount(usage["input_tokens"])
        let cachedInput = min(
            input,
            TranscriptParseSupport.tokenCount(
                usage["cache_read_tokens"] ?? usage["cached_input_tokens"] ?? usage["cached_tokens"]
            )
        )
        let cacheWrite = min(input - cachedInput, TranscriptParseSupport.tokenCount(usage["cache_write_tokens"]))
        let output = TranscriptParseSupport.tokenCount(usage["output_tokens"])
        let tokens = TokenCounts(
            uncachedInput: input - cachedInput - cacheWrite,
            cachedInput: cachedInput,
            cacheCreation: cacheWrite,
            output: output,
            reasoning: min(output, TranscriptParseSupport.tokenCount(usage["reasoning_tokens"]))
        )
        guard tokens.total > 0 else { return nil }

        // Muse `recorded_at` is in microseconds.
        let timestampMs = Int64((recordedAt / 1_000.0).rounded(.towardZero))
        let dedupeSource = TranscriptParseSupport.nonEmptyString(payload["source_run_record_id"]) ?? id
        return StatsRecord(
            provider: .muse,
            timestampMs: timestampMs,
            model: model,
            sessionId: sessionId,
            tokens: tokens,
            reportedCostUsd: nil,
            speed: .standard,
            dedupeKey: "muse:\(dedupeSource)"
        )
    }
}

/// Scans Grok CLI JSONL transcripts (`turn_completed` events with `usage` / `modelUsage`).
enum GrokTranscriptScanner {
    private static let markers = ["\"turn_completed\""]
    private static let ticksPerDollar = 10_000_000_000.0

    static func defaultDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        let root: URL
        if let custom = environment["GROK_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            root = TranscriptParseSupport.expandHome(custom, home: home)
        } else {
            root = home.appendingPathComponent(".grok", isDirectory: true)
        }
        return [root.appendingPathComponent("sessions", isDirectory: true)]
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
        return LocalProviderScanOutput(provider: .grok, scannedFiles: fileCount, records: allRecords, visitedPaths: visited)
    }

    static func parseFile(_ fileURL: URL) -> [StatsRecord] {
        var records: [StatsRecord] = []
        TranscriptParseSupport.forEachLine(in: fileURL) { line in
            guard TranscriptParseSupport.lineContainsAnyMarker(line, markers: markers) else { return }
            records.append(contentsOf: parseLine(line))
        }
        return records
    }

    static func parseLine(_ line: String) -> [StatsRecord] {
        guard let data = line.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let params = raw["params"] as? [String: Any],
              let update = params["update"] as? [String: Any],
              update["sessionUpdate"] as? String == "turn_completed",
              let usage = update["usage"] as? [String: Any]
        else { return [] }

        let sessionId = params["sessionId"] as? String ?? ""
        let promptId = update["prompt_id"] as? String
        let meta = params["_meta"] as? [String: Any]
        guard let timestampMs = TranscriptParseSupport.parseTimestampMs(meta?["agentTimestampMs"])
            ?? TranscriptParseSupport.parseTimestampMs(raw["timestamp"])
        else { return [] }

        let topTokens = parseUsageTotals(usage)
        let topCostUsd = costUsd(from: usage["costUsdTicks"])

        if let modelUsage = usage["modelUsage"] as? [String: Any], !modelUsage.isEmpty {
            var entries: [(model: String, tokens: TokenCounts, cost: Double?, calls: Int)] = []
            for (model, value) in modelUsage where !model.isEmpty {
                guard let dict = value as? [String: Any] else { continue }
                let tokens = parseUsageTotals(dict)
                guard tokens.total > 0 else { continue }
                entries.append((
                    model: model,
                    tokens: tokens,
                    cost: costUsd(from: dict["costUsdTicks"]),
                    calls: max(1, TranscriptParseSupport.tokenCount(dict["modelCalls"]))
                ))
            }
            if !entries.isEmpty {
                let tickedCost = entries.compactMap(\.cost).reduce(0, +)
                let untickedTokens = entries.filter { $0.cost == nil }.reduce(0) { $0 + $1.tokens.total }
                let remainingCost = topCostUsd.map { max(0, $0 - tickedCost) }

                return entries.map { entry in
                    let resolvedCost: Double?
                    if let cost = entry.cost {
                        resolvedCost = cost
                    } else if let remainingCost, untickedTokens > 0 {
                        resolvedCost = remainingCost * (Double(entry.tokens.total) / Double(untickedTokens))
                    } else {
                        resolvedCost = nil
                    }
                    return StatsRecord(
                        provider: .grok,
                        timestampMs: timestampMs,
                        model: entry.model,
                        sessionId: sessionId,
                        tokens: entry.tokens,
                        reportedCostUsd: resolvedCost,
                        speed: .standard,
                        modelCalls: entry.calls,
                        dedupeKey: promptId.map { "grok:\(sessionId):\($0):\(timestampMs):\(entry.model)" }
                    )
                }
            }
        }

        guard topTokens.total > 0 else { return [] }
        return [StatsRecord(
            provider: .grok,
            timestampMs: timestampMs,
            model: "grok",
            sessionId: sessionId,
            tokens: topTokens,
            reportedCostUsd: topCostUsd,
            speed: .standard,
            modelCalls: max(1, TranscriptParseSupport.tokenCount(usage["modelCalls"])),
            dedupeKey: promptId.map { "grok:\(sessionId):\($0):\(timestampMs):grok" }
        )]
    }

    private static func parseUsageTotals(_ dict: [String: Any]) -> TokenCounts {
        let input = TranscriptParseSupport.tokenCount(dict["inputTokens"])
        let cached = min(input, TranscriptParseSupport.tokenCount(dict["cachedReadTokens"]))
        let cacheWrite = min(input - cached, TranscriptParseSupport.tokenCount(dict["cacheCreationTokens"]))
        let output = TranscriptParseSupport.tokenCount(dict["outputTokens"])
        let reasoning = min(output, TranscriptParseSupport.tokenCount(dict["reasoningTokens"]))
        return TokenCounts(
            uncachedInput: input - cached - cacheWrite,
            cachedInput: cached,
            cacheCreation: cacheWrite,
            output: output,
            reasoning: reasoning
        )
    }

    private static func costUsd(from value: Any?) -> Double? {
        guard let ticks = TranscriptParseSupport.finiteDouble(value), ticks >= 0 else { return nil }
        return ticks / ticksPerDollar
    }
}
