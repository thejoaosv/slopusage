import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import SwiftToolchainCSQLite
#endif

/// Scans Antigravity local conversation SQLite databases (`gen_metadata` / `steps` protobuf blobs).
/// Ported from t3code's `antigravityUsageReader.ts`, using macOS's `libsqlite3` in read-only mode
/// and a minimal pure-Swift protobuf wire decoder.
enum AntigravityDatabaseScanner {
    /// Offline fallback mapping for numeric model IDs when a DB row omits concrete model names.
    private static let modelIDs: [Int: String] = [
        246: "gemini-2.5-pro",
        312: "gemini-2.5-flash",
        313: "gemini-2.5-flash-thinking",
        329: "gemini-2.5-flash-thinking",
        330: "gemini-2.5-flash-lite",
        281: "claude-sonnet-4",
        282: "claude-sonnet-4",
        290: "claude-opus-4",
        291: "claude-opus-4",
        333: "claude-sonnet-4-5",
        334: "claude-sonnet-4-5",
        340: "claude-haiku-4-5",
        341: "claude-haiku-4-5",
        342: "gpt-oss-120b-medium",
        1026: "claude-opus-4-6",
        1035: "claude-sonnet-4-6",
        1016: "gemini-3.1-pro",
        1036: "gemini-3.1-pro",
        1037: "gemini-3.1-pro",
        1018: "gemini-3-flash-preview",
        1084: "gemini-3-flash-preview",
        1047: "gemini-3-flash-preview",
        1020: "gemini-3.5-flash-medium",
        1021: "gemini-3.1-flash-image",
        1050: "gemini-3.1-flash-lite",
        1071: "gemini-3.6-flash-high",
        1072: "gemini-3.6-flash-medium",
        1073: "gemini-3.6-flash-low",
        1132: "gemini-3.5-flash-high",
        1133: "gemini-3.5-flash-high",
        1187: "gemini-3.5-flash-extra-low",
        1196: "gemini-3.6-flash",
        1266: "gemini-3.6-flash",
        1298: "gemini-3.7-flash-high",
        1299: "gemini-3.7-flash-medium",
        1300: "gemini-3.7-flash-low",
        1301: "gemini-3.7-flash-tiered",
        1318: "gemini-3.8-flash-high",
        1319: "gemini-3.8-flash-medium",
        1320: "gemini-3.8-flash-low",
        1322: "gemini-3.8-flash-tiered",
        1402: "claude-opus-5-5",
        1417: "gemini-4-argon",
        1418: "gemini-4-argon",
        1419: "gemini-4-argon",
        1427: "gemini-4-carbon",
        1437: "gemini-4-carbon",
        1525: "gemini-4-hydrogen",
        1526: "gemini-4-hydrogen",
        1527: "gemini-4-hydrogen",
        1532: "gemini-4-neon",
        1533: "gemini-4-neon",
        1537: "gemini-pro-orchestrator-neon",
        1667: "gemini-pro-orchestrator",
        1669: "gemini-4-hydrogen-orchestrator",
        1681: "gemini-pro-orchestrator-argon"
    ]

    static func defaultDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        var dirs: [URL] = []
        if let custom = environment["ANTIGRAVITY_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            dirs.append(TranscriptParseSupport.expandHome(custom, home: home))
        }
        dirs.append(home.appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true))
        dirs.append(home.appendingPathComponent(".gemini/antigravity/brain", isDirectory: true))
        dirs.append(home.appendingPathComponent(".gemini/antigravity-cli/conversations", isDirectory: true))
        dirs.append(home.appendingPathComponent("Library/Application Support/Antigravity/conversations", isDirectory: true))
        // T3 Code gives each Antigravity account a home of its own. Its sign-in sits beside `conversations`, so go no wider.
        let t3Accounts = home.appendingPathComponent(".t3/userdata/providers/antigravity", isDirectory: true)
        let accounts = (try? FileManager.default.contentsOfDirectory(at: t3Accounts, includingPropertiesForKeys: nil)) ?? []
        dirs += accounts.map { $0.appendingPathComponent("antigravity-acp/conversations", isDirectory: true) }
        return dirs
    }

    static func scan(
        directories: [URL]? = nil,
        cache: inout StatsScanCache
    ) -> LocalProviderScanOutput {
        let roots = directories ?? defaultDirectories()
        var files: [TranscriptParseSupport.DiscoveredFile] = []
        let dbExtensions: Set<String> = ["db", "sqlite", "sqlite3"]
        let excluded: Set<String> = ["conversation_summaries.db"]
        for root in roots {
            files.append(contentsOf: TranscriptParseSupport.findFilesWithMetadata(
                under: root,
                matchingExtensions: dbExtensions,
                excludingFileNames: excluded
            ))
        }
        return TranscriptParseSupport.scanFiles(
            provider: .antigravity,
            files: files,
            cache: &cache,
            includingWAL: true,
            parse: readDatabase
        )
    }

    private static let rateModelSuffixes = [
        "-extra-low", "-low", "-medium", "-high", "-tiered", "-control",
        "-thinking", "-agent", "-orchestrator", "-trial", "-n", "-r"
    ]

    static func rateModel(for model: String) -> String {
        let base: String
        if model.hasPrefix("gemini-"), model.hasSuffix("-b") || model.hasSuffix("-h") {
            base = String(model.dropLast(2))
        } else if let suffix = rateModelSuffixes.first(where: { model.hasSuffix($0) }) {
            base = String(model.dropLast(suffix.count))
        } else {
            base = model
        }
        switch model {
        case "gemini-3-flash-agent", "gemini-3-flash-agent-a", "gemini-3-flash-agent-b",
             "gemini-3-flash-a", "gemini-3-flash-b":
            return "gemini-3.5-flash"
        case "gemini-3.7-flash-safety-le":
            return "gemini-3.7-flash"
        case "gemini-pro-orchestrator-neon":
            return "gemini-4-neon"
        case "gemini-pro-orchestrator-argon", "gemini-pro-orchestrator-g1-pro":
            return "gemini-4-argon"
        case "gemini-pro-orchestrator":
            return "gemini-4-carbon"
        default:
            return base == "gemini-3-flash" ? "gemini-3-flash-preview" : base
        }
    }

    static func readDatabase(_ dbURL: URL) -> [StatsRecord] {
        guard let db = openReadOnly(dbURL) else { return [] }
        defer { sqlite3_close(db) }

        let tables = existingTables(in: db)
        guard tables.contains("gen_metadata") || tables.contains("steps") else { return [] }

        let sessionId = dbURL.deletingPathExtension().lastPathComponent
        let fallbackMs: Int64 = {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: dbURL.path),
               let mtime = attrs[.modificationDate] as? Date {
                return Int64((mtime.timeIntervalSince1970 * 1000.0).rounded())
            }
            return Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
        }()

        let generations = tables.contains("gen_metadata")
            ? readMetadataRows(db: db, table: "gen_metadata", column: "data", isStep: false)
            : []
        let steps = tables.contains("steps")
            ? readMetadataRows(db: db, table: "steps", column: "metadata", isStep: true)
            : []
        let trajectoryMs = tables.contains("trajectory_metadata_blob") ? readTrajectoryTimestamp(db: db) : nil

        var learnedModels: [Int: String] = [:]
        for entry in (generations + steps).map(\.metadata) where entry.modelId > 0 && isConcreteModel(entry.model) {
            learnedModels[entry.modelId] = entry.model
        }

        let genByIdx = Dictionary(generations.map { ($0.idx, $0.metadata) }, uniquingKeysWith: { first, _ in first })
        var records: [StatsRecord] = []

        func emit(entries: [(idx: Int, metadata: RowMetadata)], source: String) {
            for (rowIndex, item) in entries.enumerated() {
                for (usageIndex, usage) in item.metadata.usages.enumerated() {
                    let modelId = usage.number(1) != 0 ? usage.number(1) : item.metadata.modelId
                    let generation = source == "step" ? genByIdx[item.idx] : nil
                    let rawModel: String
                    if (modelId == 0 || item.metadata.modelId == modelId), !item.metadata.model.isEmpty {
                        rawModel = item.metadata.model
                    } else if let generation, (modelId == 0 || generation.modelId == modelId), !generation.model.isEmpty {
                        rawModel = generation.model
                    } else if let learned = learnedModels[modelId] {
                        rawModel = learned
                    } else if let known = modelIDs[modelId] {
                        rawModel = known
                    } else {
                        rawModel = modelId > 0 ? "antigravity-model-\(modelId)" : "antigravity"
                    }

                    let reasoning = usage.number(9)
                    let output = max(usage.number(3), reasoning + usage.number(10))
                    let tokens = TokenCounts(
                        uncachedInput: usage.number(2),
                        cachedInput: usage.number(5),
                        cacheCreation: usage.number(4),
                        output: output,
                        reasoning: min(output, reasoning)
                    )
                    guard tokens.total > 0 else { continue }

                    let dedupeKey: String = ([11, 12, 7] as [Int]).compactMap { field -> String? in
                        let id = usage.text(field)
                        return id.isEmpty ? nil : "antigravity:\(field):\(id)"
                    }.first ?? "antigravity:\(sessionId):\(source):\(rowIndex):\(usageIndex)"

                    let mappedRate = rateModel(for: rawModel)
                    records.append(StatsRecord(
                        provider: .antigravity,
                        timestampMs: item.metadata.timestampMs ?? trajectoryMs ?? fallbackMs,
                        model: rawModel,
                        rateModel: mappedRate == rawModel ? nil : mappedRate,
                        sessionId: sessionId,
                        tokens: tokens,
                        reportedCostUsd: nil,
                        speed: .standard,
                        dedupeKey: dedupeKey
                    ))
                }
            }
        }

        emit(entries: steps, source: "step")
        emit(entries: generations, source: "generation")
        return records
    }

    // MARK: - SQLite Helpers

    /// A WAL database that Antigravity closed cleanly has no `-shm` file, and SQLite can't open it read-only
    /// without one. Nothing is writing to it then, so read it as immutable.
    private static func openReadOnly(_ url: URL) -> OpaquePointer? {
        for query in ["mode=ro", "immutable=1"] {
            var db: OpaquePointer?
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI
            var status = sqlite3_open_v2("\(url.absoluteString)?\(query)", &db, flags, nil)
            if status == SQLITE_OK {
                sqlite3_busy_timeout(db, 100)
                // Opening is lazy: a missing `-shm` only shows on the first read.
                status = sqlite3_exec(db, "SELECT 1 FROM sqlite_master LIMIT 1", nil, nil, nil)
                if status == SQLITE_OK { return db }
            }
            sqlite3_close(db)
            guard status == SQLITE_CANTOPEN else { return nil }
        }
        return nil
    }

    private static func existingTables(in db: OpaquePointer) -> Set<String> {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type = 'table'", -1, &stmt, nil) == SQLITE_OK,
              let stmt
        else { return [] }
        defer { sqlite3_finalize(stmt) }
        var names = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                names.insert(String(cString: cStr))
            }
        }
        return names
    }

    private struct RowMetadata {
        let model: String
        let modelId: Int
        let timestampMs: Int64?
        let usages: [ProtoFields]
    }

    private static func readMetadataRows(
        db: OpaquePointer,
        table: String,
        column: String,
        isStep: Bool
    ) -> [(idx: Int, metadata: RowMetadata)] {
        var stmt: OpaquePointer?
        let sql = "SELECT idx, \(column) FROM \(table) WHERE typeof(\(column)) = 'blob' ORDER BY rowid"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var rows: [(idx: Int, metadata: RowMetadata)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let idx = Int(sqlite3_column_int64(stmt, 0))
            guard let ptr = sqlite3_column_blob(stmt, 1) else { continue }
            let count = Int(sqlite3_column_bytes(stmt, 1))
            guard count > 0 else { continue }
            let bytes = Data(bytes: ptr, count: count)
            if let meta = decodeMetadata(bytes, isStep: isStep) {
                rows.append((idx: idx, metadata: meta))
            }
        }
        return rows.sorted { $0.idx < $1.idx }
    }

    private static func readTrajectoryTimestamp(db: OpaquePointer) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT data FROM trajectory_metadata_blob WHERE typeof(data) = 'blob' LIMIT 4", -1, &stmt, nil) == SQLITE_OK,
              let stmt
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let ptr = sqlite3_column_blob(stmt, 0) else { continue }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            guard count > 0, let parsed = ProtoFields.decode(Data(bytes: ptr, count: count), wanted: [2]) else { continue }
            if let ts = decodeTimestamp(parsed.nested(2, wanted: [1, 2])) {
                return ts
            }
        }
        return nil
    }

    private static func decodeMetadata(_ bytes: Data, isStep: Bool) -> RowMetadata? {
        let rootWanted: Set<Int> = isStep ? [1, 8, 9, 24, 28] : [1]
        guard let root = ProtoFields.decode(bytes, wanted: rootWanted) else { return nil }
        let data: ProtoFields
        if isStep {
            data = root
        } else {
            guard let nested = root.nested(1, wanted: [3, 4, 9, 17, 19, 21]) else { return nil }
            data = nested
        }

        let modelFields = isStep ? (data.nested(24, wanted: [1, 8, 12]) ?? ProtoFields()) : data
        let usageWanted: Set<Int> = [1, 2, 3, 4, 5, 7, 9, 10, 11, 12]
        var usages: [ProtoFields] = []
        if let primary = data.nested(isStep ? 9 : 4, wanted: usageWanted) {
            usages.append(primary)
        }
        for retryBytes in data.bytesList(isStep ? 28 : 17) {
            if let retry = ProtoFields.decode(retryBytes, wanted: [2]),
               let retryUsage = retry.nested(2, wanted: usageWanted) {
                usages.append(retryUsage)
            }
        }

        let names = [modelFields.text(isStep ? 12 : 19), modelFields.text(isStep ? 8 : 21)].map(normalizeModelName)
        let resolvedName = names.first(where: isConcreteModel)
            ?? names.first(where: { !$0.isEmpty && !$0.hasPrefix("model_") && !$0.hasPrefix("model-") })
            ?? ""
        let modelId = modelFields.number(isStep ? 1 : 3) != 0
            ? modelFields.number(isStep ? 1 : 3)
            : (usages.first?.number(1) ?? 0)

        let ts: Int64?
        if isStep {
            ts = decodeTimestamp(data.nested(8, wanted: [1, 2])) ?? decodeTimestamp(data.nested(1, wanted: [1, 2]))
        } else {
            ts = decodeTimestamp(data.nested(9, wanted: [4])?.nested(4, wanted: [1, 2]))
        }
        return RowMetadata(model: resolvedName, modelId: modelId, timestampMs: ts, usages: usages)
    }

    private static func decodeTimestamp(_ fields: ProtoFields?) -> Int64? {
        guard let fields else { return nil }
        let seconds = Int64(fields.number(1))
        guard seconds > 0 else { return nil }
        let nanos = Int64(fields.number(2))
        return seconds * 1_000 + nanos / 1_000_000
    }

    private static let nonConcreteFlashNames: Set<String> = [
        "gemini-3-flash-agent", "gemini-3-flash-agent-a", "gemini-3-flash-agent-b",
        "gemini-3-flash-a", "gemini-3-flash-b"
    ]

    private static func normalizeModelName(_ name: String) -> String {
        guard !name.isEmpty else { return "" }
        var lowered = name.lowercased()
        // Strip trailing parenthetical: `\s*\(([^)]*)\)\s*$` -> `-$1`
        let trimmedEnd = lowered.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedEnd.hasSuffix(")"), let openParen = trimmedEnd.lastIndex(of: "(") {
            let inner = trimmedEnd[trimmedEnd.index(after: openParen)..<trimmedEnd.index(before: trimmedEnd.endIndex)]
            if !inner.contains(")") {
                let prefix = trimmedEnd[..<openParen].trimmingCharacters(in: .whitespacesAndNewlines)
                lowered = "\(prefix)-\(inner)"
            }
        }
        // Collapse whitespace runs to "-"
        var normalized = ""
        normalized.reserveCapacity(lowered.count)
        var inSpace = false
        for ch in lowered {
            if ch.isWhitespace {
                if !inSpace {
                    normalized.append("-")
                    inSpace = true
                }
            } else {
                normalized.append(ch)
                inSpace = false
            }
        }
        if normalized.hasPrefix("claude-") {
            // Rewrite `claude-(\d+(?:\.\d+)?)-(sonnet|opus|haiku)` -> `claude-$2-$1`
            let rest = normalized.dropFirst("claude-".count)
            if let dashIdx = rest.firstIndex(of: "-") {
                let ver = rest[..<dashIdx]
                let afterDash = rest[rest.index(after: dashIdx)...]
                let isVersion = !ver.isEmpty && ver.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }
                if isVersion {
                    for family in ["sonnet", "opus", "haiku"] where afterDash.hasPrefix(family) {
                        let tail = afterDash.dropFirst(family.count)
                        normalized = "claude-\(family)-\(ver)\(tail)"
                        break
                    }
                }
            }
            return normalized.replacingOccurrences(of: ".", with: "-")
        }
        return normalized
    }

    private static func isConcreteModel(_ model: String) -> Bool {
        guard !nonConcreteFlashNames.contains(model) else { return false }
        if model.hasPrefix("gpt-") { return true }
        if model.hasPrefix("gemini-"), let c = model.dropFirst("gemini-".count).first, c.isASCII && c.isNumber {
            return true
        }
        for prefix in ["claude-sonnet-", "claude-opus-", "claude-haiku-"] {
            if model.hasPrefix(prefix), let c = model.dropFirst(prefix.count).first, c.isASCII && c.isNumber {
                return true
            }
        }
        return false
    }

    // MARK: - Minimal Protobuf Wire Decoder

    private struct ProtoFields {
        var varints: [Int: [UInt64]] = [:]
        var bytes: [Int: [Data]] = [:]

        static func decode(_ data: Data, wanted: Set<Int>? = nil) -> ProtoFields? {
            data.withUnsafeBytes { rawBuf -> ProtoFields? in
                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return ProtoFields() }
                let count = rawBuf.count
                var result = ProtoFields()
                var offset = 0

                @inline(__always)
                func readVarint() -> UInt64? {
                    var value: UInt64 = 0
                    var shift: UInt64 = 0
                    while offset < count {
                        let byte = base[offset]
                        offset += 1
                        if shift >= 64 || (shift == 63 && byte > 1) { return nil }
                        value |= UInt64(byte & 0x7F) << shift
                        if byte < 0x80 { return value }
                        shift += 7
                    }
                    return nil
                }

                while offset < count {
                    guard let tag = readVarint() else { return nil }
                    let fieldNumber = Int(tag >> 3)
                    let wireType = Int(tag & 0x7)
                    guard fieldNumber > 0 else { return nil }

                    switch wireType {
                    case 0:
                        guard let value = readVarint() else { return nil }
                        if wanted == nil || wanted!.contains(fieldNumber) {
                            result.varints[fieldNumber, default: []].append(value)
                        }
                    case 1:
                        guard count - offset >= 8 else { return nil }
                        offset += 8
                    case 5:
                        guard count - offset >= 4 else { return nil }
                        offset += 4
                    case 2:
                        guard let rawLen = readVarint(), rawLen <= UInt64(count - offset) else {
                            return nil
                        }
                        let len = Int(rawLen)
                        if wanted == nil || wanted!.contains(fieldNumber) {
                            result.bytes[fieldNumber, default: []].append(Data(bytes: base.advanced(by: offset), count: len))
                        }
                        offset += len
                    default:
                        return nil
                    }
                }
                return result
            }
        }

        func number(_ field: Int) -> Int {
            guard let first = varints[field]?.first, first <= UInt64(Int.max) else { return 0 }
            return Int(first)
        }

        func text(_ field: Int) -> String {
            guard let first = bytes[field]?.first,
                  let decoded = String(data: first, encoding: .utf8)
            else { return "" }
            return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func bytesList(_ field: Int) -> [Data] {
            bytes[field] ?? []
        }

        func nested(_ field: Int, wanted: Set<Int>? = nil) -> ProtoFields? {
            guard let first = bytes[field]?.first else { return nil }
            return ProtoFields.decode(first, wanted: wanted)
        }
    }
}
