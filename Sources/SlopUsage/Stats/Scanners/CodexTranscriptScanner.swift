import Foundation

/// Scans Codex CLI JSONL rollouts under `~/.codex/sessions` and `~/.codex/archived_sessions`
/// (or `$CODEX_HOME`). Inspired by t3code's `codexUsage.ts`: handles `session_meta` fork-copy
/// suppression, `turn_context` model carry, `thread_settings_applied` speed tiers,
/// `token_usage_record` request ledgers, and legacy `token_count` cumulative reconciliation.
enum CodexTranscriptScanner {
    private static let markers = [
        "\"token_count\"",
        "\"token_usage_record\"",
        "\"turn_context\"",
        "\"thread_settings_applied\"",
        "\"session_meta\""
    ]

    private static let forkCopyMaxGapMs: Int64 = 1_000

    struct CodexTokenUsage: Equatable {
        let inputTokens: Int
        let cachedInputTokens: Int
        let cacheWriteInputTokens: Int
        let outputTokens: Int
        let reasoningOutputTokens: Int
        let totalTokens: Int

        static func parse(_ value: Any?) -> CodexTokenUsage? {
            guard let raw = value as? [String: Any],
                  let inputD = TranscriptParseSupport.finiteDouble(raw["input_tokens"]),
                  let outputD = TranscriptParseSupport.finiteDouble(raw["output_tokens"]),
                  inputD >= 0, outputD >= 0
            else { return nil }
            let input = Int(inputD.rounded(.towardZero))
            let output = Int(outputD.rounded(.towardZero))
            let cached = TranscriptParseSupport.tokenCount(raw["cached_input_tokens"])
            let cacheWrite = TranscriptParseSupport.tokenCount(raw["cache_write_input_tokens"])
            let reasoning = TranscriptParseSupport.tokenCount(raw["reasoning_output_tokens"])
            let total = raw["total_tokens"] == nil
                ? input + output
                : TranscriptParseSupport.tokenCount(raw["total_tokens"])
            guard cached + cacheWrite <= input,
                  reasoning <= output,
                  total >= input + output
            else { return nil }
            return CodexTokenUsage(
                inputTokens: input,
                cachedInputTokens: cached,
                cacheWriteInputTokens: cacheWrite,
                outputTokens: output,
                reasoningOutputTokens: reasoning,
                totalTokens: total
            )
        }

        func adding(_ other: CodexTokenUsage) -> CodexTokenUsage {
            CodexTokenUsage(
                inputTokens: inputTokens + other.inputTokens,
                cachedInputTokens: cachedInputTokens + other.cachedInputTokens,
                cacheWriteInputTokens: cacheWriteInputTokens + other.cacheWriteInputTokens,
                outputTokens: outputTokens + other.outputTokens,
                reasoningOutputTokens: reasoningOutputTokens + other.reasoningOutputTokens,
                totalTokens: totalTokens + other.totalTokens
            )
        }

        func subtracting(_ other: CodexTokenUsage) -> CodexTokenUsage? {
            let input = inputTokens - other.inputTokens
            let cached = cachedInputTokens - other.cachedInputTokens
            let cacheWrite = cacheWriteInputTokens - other.cacheWriteInputTokens
            let output = outputTokens - other.outputTokens
            let reasoning = reasoningOutputTokens - other.reasoningOutputTokens
            let total = totalTokens - other.totalTokens
            guard input >= 0, cached >= 0, cacheWrite >= 0, output >= 0, reasoning >= 0, total >= 0,
                  cached + cacheWrite <= input, reasoning <= output, total >= input + output
            else { return nil }
            return CodexTokenUsage(
                inputTokens: input,
                cachedInputTokens: cached,
                cacheWriteInputTokens: cacheWrite,
                outputTokens: output,
                reasoningOutputTokens: reasoning,
                totalTokens: total
            )
        }

        func isLowerThan(_ other: CodexTokenUsage) -> Bool {
            inputTokens < other.inputTokens ||
            cachedInputTokens < other.cachedInputTokens ||
            cacheWriteInputTokens < other.cacheWriteInputTokens ||
            outputTokens < other.outputTokens ||
            reasoningOutputTokens < other.reasoningOutputTokens ||
            totalTokens < other.totalTokens
        }

        func toTokenCounts() -> TokenCounts {
            // Codex reports `input_tokens` inclusive of cached & cache-write tokens.
            TokenCounts(
                uncachedInput: max(0, inputTokens - cachedInputTokens - cacheWriteInputTokens),
                cachedInput: cachedInputTokens,
                cacheCreation: cacheWriteInputTokens,
                output: outputTokens,
                reasoning: min(outputTokens, reasoningOutputTokens)
            )
        }
    }

    struct PendingRequest {
        let timestampMs: Int64
        let model: String
        let speed: UsageSpeed
        let usage: CodexTokenUsage
    }

    struct ScanState {
        var model = ""
        var speed: UsageSpeed = .standard
        var sessionId = ""
        var sawSessionMeta = false
        var requestLedgerActive = false
        var lastCumulativeUsage: CodexTokenUsage?
        var lastUsageSignature: CodexTokenUsage?
        var sequenceStartTimestamp: Int64?
        var sequenceStartUsage: CodexTokenUsage?
        var latestCumulativeAtMs: Int64?
        var unreportedRequests: [PendingRequest] = []
        var suppressingForkCopies = false
        var forkCopyAnchorMs: Int64 = 0
    }

    static func defaultDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        let codexHome: URL
        if let custom = environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            codexHome = TranscriptParseSupport.expandHome(custom, home: home)
        } else {
            codexHome = home.appendingPathComponent(".codex", isDirectory: true)
        }
        return [
            codexHome.appendingPathComponent("sessions", isDirectory: true),
            codexHome.appendingPathComponent("archived_sessions", isDirectory: true)
        ]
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
            provider: .codex,
            scannedFiles: fileCount,
            records: allRecords,
            visitedPaths: visited
        )
    }

    static func parseFile(_ fileURL: URL) -> [StatsRecord] {
        var state = ScanState()
        var results: [StatsRecord] = []
        TranscriptParseSupport.forEachLine(in: fileURL) { line in
            guard TranscriptParseSupport.lineContainsAnyMarker(line, markers: markers) else { return }
            results.append(contentsOf: parseLine(line, state: &state))
        }
        return results
    }

    static func parseLine(_ line: String, state: inout ScanState) -> [StatsRecord] {
        guard let data = line.data(using: .utf8),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = record["payload"] as? [String: Any]
        else { return [] }

        let topType = record["type"] as? String
        let payloadType = payload["type"] as? String

        if topType == "session_meta" {
            guard !state.sawSessionMeta else { return [] }
            state.sawSessionMeta = true
            if let id = (payload["id"] as? String) ?? (payload["session_id"] as? String) {
                state.sessionId = id
            }
            if let metaMs = TranscriptParseSupport.parseTimestampMs(record["timestamp"]),
               isForkedSessionMeta(payload) {
                state.suppressingForkCopies = true
                state.forkCopyAnchorMs = metaMs
            }
            return []
        }

        if topType == "turn_context" {
            state.requestLedgerActive = false
            if let model = TranscriptParseSupport.nonEmptyString(payload["model"]) {
                state.model = model
            }
            return []
        }

        if topType == "token_usage_record" {
            guard let timestampMs = TranscriptParseSupport.parseTimestampMs(record["timestamp"]),
                  let usage = CodexTokenUsage.parse(payload["usage"]),
                  !state.model.isEmpty
            else { return [] }
            if isForkCopy(state: &state, timestampMs: timestampMs) { return [] }

            if let responseId = TranscriptParseSupport.nonEmptyString(payload["response_id"]) {
                let pending = state.unreportedRequests
                state.unreportedRequests = []
                state.requestLedgerActive = true
                for req in pending {
                    state.lastCumulativeUsage = state.lastCumulativeUsage?.adding(req.usage) ?? req.usage
                }
                state.lastCumulativeUsage = state.lastCumulativeUsage?.adding(usage) ?? usage
                dateBaseline(&state, timestampMs: timestampMs)

                var emitted = pending.map { req in
                    makeRecord(state: state, usage: req.usage, timestampMs: req.timestampMs, model: req.model, speed: req.speed, dedupeKey: nil)
                }
                emitted.append(makeRecord(
                    state: state,
                    usage: usage,
                    timestampMs: timestampMs,
                    model: state.model,
                    speed: state.speed,
                    dedupeKey: "codex:\(state.sessionId):\(responseId)"
                ))
                return emitted
            } else {
                state.requestLedgerActive = false
                state.unreportedRequests.append(PendingRequest(
                    timestampMs: timestampMs, model: state.model, speed: state.speed, usage: usage
                ))
                return []
            }
        }

        if payloadType == "thread_settings_applied" {
            if let settings = payload["thread_settings"] as? [String: Any] {
                state.speed = parseSpeed(settings["service_tier"])
            }
            return []
        }

        guard payloadType == "token_count",
              let info = payload["info"] as? [String: Any],
              let timestampMs = TranscriptParseSupport.parseTimestampMs(record["timestamp"]),
              !state.model.isEmpty
        else { return [] }

        let rawLast = info["last_token_usage"]
        let rawCumulative = info["total_token_usage"]
        let hasCumulative = rawCumulative != nil && !(rawCumulative is NSNull)
        if (rawLast == nil || rawLast is NSNull) && !hasCumulative { return [] }

        let last = CodexTokenUsage.parse(rawLast)
        let cumulative = hasCumulative ? CodexTokenUsage.parse(rawCumulative) : nil

        if isForkCopy(state: &state, timestampMs: timestampMs) {
            if let cumulative {
                rebase(&state, cumulative: cumulative, timestampMs: timestampMs)
            } else if !hasCumulative, let last, last != state.lastUsageSignature {
                state.lastCumulativeUsage = state.lastCumulativeUsage?.adding(last) ?? last
                dateBaseline(&state, timestampMs: timestampMs)
            }
            state.lastUsageSignature = last
            return []
        }

        if state.requestLedgerActive {
            if let cumulative { rebase(&state, cumulative: cumulative, timestampMs: timestampMs) }
            return []
        }

        let previous = state.lastCumulativeUsage
        let latestAtMs = state.latestCumulativeAtMs
        let pending = state.unreportedRequests
        let unchangedCumulative = cumulative != nil && previous != nil && cumulative == previous

        if let cumulative { rebase(&state, cumulative: cumulative, timestampMs: timestampMs) }
        if unchangedCumulative && !pending.isEmpty { state.unreportedRequests = pending }

        guard let last, (!hasCumulative || cumulative != nil) else { return [] }
        if last.inputTokens + last.outputTokens == 0 {
            state.lastUsageSignature = nil
            return []
        }
        if unchangedCumulative { return [] }
        guard last.totalTokens == last.inputTokens + last.outputTokens else { return [] }

        var unreported: [PendingRequest] = []
        if let cumulative {
            let restarted = cumulative == last
            if restarted, state.sequenceStartTimestamp == timestampMs, state.sequenceStartUsage == last {
                state.lastCumulativeUsage = previous
                if !pending.isEmpty { state.unreportedRequests = pending }
                if latestAtMs == nil { state.latestCumulativeAtMs = nil }
                return []
            }
            let lowered = previous.map { cumulative.isLowerThan($0) } ?? false
            let rewound = lowered && latestAtMs != nil && timestampMs > latestAtMs!
            let reconciled: Bool
            if previous == nil || rewound {
                reconciled = cumulative.subtracting(last) != nil
            } else {
                reconciled = cumulative.subtracting(previous!) == last
            }
            if !restarted && !reconciled {
                if let bridged = bridgeUnreported(previous: previous, cumulative: cumulative, last: last, pending: pending) {
                    unreported = bridged
                } else {
                    let replayed = latestAtMs != nil && (
                        timestampMs < latestAtMs! ||
                        (timestampMs == latestAtMs! && lowered && cumulative.inputTokens + cumulative.outputTokens > 0)
                    )
                    if replayed {
                        state.lastCumulativeUsage = previous
                        if !pending.isEmpty { state.unreportedRequests = pending }
                    }
                    return []
                }
            }
            if restarted {
                state.sequenceStartTimestamp = timestampMs
                state.sequenceStartUsage = last
            }
        } else {
            if last == state.lastUsageSignature { return [] }
            state.lastCumulativeUsage = previous?.adding(last) ?? last
            dateBaseline(&state, timestampMs: timestampMs)
        }

        state.lastUsageSignature = last
        var emitted = unreported.map { req in
            makeRecord(state: state, usage: req.usage, timestampMs: req.timestampMs, model: req.model, speed: req.speed, dedupeKey: nil)
        }
        emitted.append(makeRecord(
            state: state,
            usage: last,
            timestampMs: timestampMs,
            model: state.model,
            speed: state.speed,
            dedupeKey: nil
        ))
        return emitted
    }

    private static func makeRecord(
        state: ScanState,
        usage: CodexTokenUsage,
        timestampMs: Int64,
        model: String,
        speed: UsageSpeed,
        dedupeKey: String?
    ) -> StatsRecord {
        StatsRecord(
            provider: .codex,
            timestampMs: timestampMs,
            model: model,
            sessionId: state.sessionId,
            tokens: usage.toTokenCounts(),
            reportedCostUsd: nil,
            speed: speed,
            dedupeKey: dedupeKey
        )
    }

    private static func bridgeUnreported(
        previous: CodexTokenUsage?,
        cumulative: CodexTokenUsage,
        last: CodexTokenUsage,
        pending: [PendingRequest]
    ) -> [PendingRequest]? {
        guard let previous, !pending.isEmpty, let delta = cumulative.subtracting(previous) else { return nil }
        let summed = pending.reduce(CodexTokenUsage(
            inputTokens: 0, cachedInputTokens: 0, cacheWriteInputTokens: 0,
            outputTokens: 0, reasoningOutputTokens: 0, totalTokens: 0
        )) { $0.adding($1.usage) }
        guard summed == delta, let finalReq = pending.last,
              let remainder = finalReq.usage.subtracting(last)
        else { return nil }
        var bridged = Array(pending.dropLast())
        if remainder.inputTokens + remainder.outputTokens > 0 {
            bridged.append(PendingRequest(
                timestampMs: finalReq.timestampMs,
                model: finalReq.model,
                speed: finalReq.speed,
                usage: remainder
            ))
        }
        return bridged
    }

    private static func dateBaseline(_ state: inout ScanState, timestampMs: Int64) {
        state.latestCumulativeAtMs = max(state.latestCumulativeAtMs ?? timestampMs, timestampMs)
    }

    private static func rebase(_ state: inout ScanState, cumulative: CodexTokenUsage, timestampMs: Int64) {
        state.lastCumulativeUsage = cumulative
        dateBaseline(&state, timestampMs: timestampMs)
        state.unreportedRequests = []
        if cumulative.inputTokens + cumulative.outputTokens == 0 {
            state.sequenceStartTimestamp = nil
            state.sequenceStartUsage = nil
        }
    }

    private static func isForkedSessionMeta(_ payload: [String: Any]) -> Bool {
        if payload["forked_from_id"] is String { return true }
        if let source = payload["source"] as? [String: Any],
           let subagent = source["subagent"] as? [String: Any],
           let spawn = subagent["thread_spawn"] as? [String: Any],
           spawn["parent_thread_id"] is String {
            return true
        }
        return false
    }

    private static func isForkCopy(state: inout ScanState, timestampMs: Int64) -> Bool {
        guard state.suppressingForkCopies else { return false }
        if timestampMs - state.forkCopyAnchorMs < forkCopyMaxGapMs {
            state.forkCopyAnchorMs = timestampMs
            return true
        }
        state.suppressingForkCopies = false
        state.lastUsageSignature = nil
        return false
    }

    private static func parseSpeed(_ value: Any?) -> UsageSpeed {
        switch value as? String {
        case "priority", "fast": .fast
        case "ultrafast": .ultrafast
        default: .standard
        }
    }
}
