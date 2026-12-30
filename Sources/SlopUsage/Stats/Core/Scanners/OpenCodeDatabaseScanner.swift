import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import SwiftToolchainCSQLite
#endif

/// Scans OpenCode local SQLite database (`~/.local/share/opencode/opencode.db`) and legacy JSON message files.
/// Uses macOS's built-in `libsqlite3` in read-only mode so it never locks or writes to OpenCode's storage.
enum OpenCodeDatabaseScanner {
    private static let gateways: Set<String> = ["opencode", "opencode-go"]
    private static let freeGatewayModels: Set<String> = ["opencode/big-pickle", "opencode-go/beam-contributor"]
    private static let nvidiaMakerPrefixes: [String: String] = [
        "minimaxai": "minimax",
        "moonshotai": "moonshot",
        "z-ai": "zai"
    ]

    static func defaultDataDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        var dirs: [URL] = []
        if let xdg = environment["XDG_DATA_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !xdg.isEmpty {
            dirs.append(TranscriptParseSupport.expandHome(xdg, home: home).appendingPathComponent("opencode", isDirectory: true))
        }
        let defaultDir = home.appendingPathComponent(".local/share/opencode", isDirectory: true)
        if !dirs.contains(defaultDir) { dirs.append(defaultDir) }
        return dirs
    }

    static func scan(
        dataDirectories: [URL]? = nil,
        cache: inout StatsScanCache
    ) -> LocalProviderScanOutput {
        let roots = dataDirectories ?? defaultDataDirectories()
        var allRecords: [StatsRecord] = []
        var visited = Set<String>()
        var fileCount = 0
        var jsonFiles: [TranscriptParseSupport.DiscoveredFile] = []

        for root in roots {
            let dbURL = root.appendingPathComponent("opencode.db")
            if FileManager.default.fileExists(atPath: dbURL.path) {
                let canonical = dbURL.resolvingSymlinksInPath().path
                if visited.insert(canonical).inserted {
                    fileCount += 1
                    allRecords.append(contentsOf: cache.records(for: dbURL, includingWAL: true, parse: readDatabase))
                }
            }

            let messageStorage = root.appendingPathComponent("storage/message", isDirectory: true)
            jsonFiles.append(contentsOf: TranscriptParseSupport.findFilesWithMetadata(under: messageStorage, matchingExtensions: ["json"]))
        }

        if !jsonFiles.isEmpty {
            let jsonOut = TranscriptParseSupport.scanFiles(provider: .opencode, files: jsonFiles, cache: &cache, parse: readMessageFile)
            visited.formUnion(jsonOut.visitedPaths)
            fileCount += jsonOut.scannedFiles
            allRecords.append(contentsOf: jsonOut.records)
        }

        return LocalProviderScanOutput(
            provider: .opencode,
            scannedFiles: fileCount,
            records: allRecords,
            visitedPaths: visited
        )
    }

    static func readDatabase(_ dbURL: URL) -> [StatsRecord] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db
        else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 100)

        let query = "SELECT id, session_id, time_created, data FROM message"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var records: [StatsRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnString(stmt, 0)
            let sessionId = columnString(stmt, 1)
            let createdMs = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 2)
            guard let jsonText = columnString(stmt, 3),
                  let record = parseMessageJSON(jsonText, fallbackId: id, fallbackSessionId: sessionId, fallbackTimestampMs: createdMs)
            else { continue }
            records.append(record)
        }
        return records
    }

    static func readMessageFile(_ fileURL: URL) -> [StatsRecord] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8),
              let record = parseMessageJSON(text)
        else { return [] }
        return [record]
    }

    static func parseMessageJSON(
        _ jsonText: String,
        fallbackId: String? = nil,
        fallbackSessionId: String? = nil,
        fallbackTimestampMs: Int64? = nil
    ) -> StatsRecord? {
        guard let data = jsonText.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        if let role = msg["role"] as? String, role != "assistant" { return nil }
        guard let usage = msg["tokens"] as? [String: Any] else { return nil }
        let cache = usage["cache"] as? [String: Any]
        let modelRef = msg["model"] as? [String: Any]

        let model = TranscriptParseSupport.nonEmptyString(modelRef?["id"])
            ?? TranscriptParseSupport.nonEmptyString(modelRef?["modelID"])
            ?? TranscriptParseSupport.nonEmptyString(msg["modelID"])
        guard let model else { return nil }

        let timeObj = msg["time"] as? [String: Any]
        guard let timestampMs = TranscriptParseSupport.parseTimestampMs(timeObj?["created"]) ?? fallbackTimestampMs else {
            return nil
        }

        let providerId = TranscriptParseSupport.nonEmptyString(modelRef?["providerID"])
            ?? TranscriptParseSupport.nonEmptyString(msg["providerID"])
            ?? ""

        let reasoning = TranscriptParseSupport.tokenCount(usage["reasoning"])
        let output = TranscriptParseSupport.tokenCount(usage["output"]) + reasoning
        let tokens = TokenCounts(
            uncachedInput: TranscriptParseSupport.tokenCount(usage["input"]),
            cachedInput: TranscriptParseSupport.tokenCount(cache?["read"]),
            cacheCreation: TranscriptParseSupport.tokenCount(cache?["write"]),
            output: output,
            reasoning: reasoning
        )

        let rawCost = TranscriptParseSupport.finiteDouble(msg["cost"])
        let isPaid = (rawCost ?? 0) > 0
        guard tokens.total > 0 || isPaid else { return nil }

        let isFree = gateways.contains(providerId) &&
            (model.hasSuffix("-free") || freeGatewayModels.contains("\(providerId)/\(model)"))
        let reportedCost: Double? = isPaid || (isFree && rawCost == 0) ? rawCost : nil

        let rateModel: String?
        if providerId == "opencode-go", !model.contains("/") {
            rateModel = "opencode_go/\(model)"
        } else if providerId == "nvidia", let slash = model.firstIndex(of: "/") {
            let vendor = String(model[..<slash])
            if let maker = nvidiaMakerPrefixes[vendor] {
                rateModel = maker + String(model[slash...])
            } else {
                rateModel = nil
            }
        } else {
            rateModel = nil
        }

        let id = fallbackId ?? TranscriptParseSupport.nonEmptyString(msg["id"])
        let sessionId = fallbackSessionId ?? TranscriptParseSupport.nonEmptyString(msg["sessionID"]) ?? ""

        return StatsRecord(
            provider: .opencode,
            timestampMs: timestampMs,
            model: model,
            rateModel: rateModel,
            sessionId: sessionId,
            tokens: tokens,
            reportedCostUsd: reportedCost,
            speed: .standard,
            dedupeKey: id.map { "opencode:\($0)" }
        )
    }

    private static func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }
}
