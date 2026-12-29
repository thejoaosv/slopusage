import Foundation
import XCTest
#if canImport(SQLite3)
import SQLite3
#else
import SwiftToolchainCSQLite
#endif
#if canImport(SlopUsage)
@testable import SlopUsage
#else
@testable import SlopUsageTool
#endif

final class StatsScannersTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("slopusage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testForEachLineKeepsMarkedLinesWholeAcrossChunks() throws {
        // Longer than two read chunks, so its line end is in a later one than its start.
        let long = "\"usage\" é" + String(repeating: "x", count: 2_500_000)
        let file = tempDir.appendingPathComponent("lines.jsonl")
        try Data("skipped\r\n\(long)\n\n\"usage\" windows\r\nskipped\n\"usage\" last".utf8).write(to: file)

        var lines: [String] = []
        TranscriptParseSupport.forEachLine(in: file, containingAny: ["\"usage\""]) { lines.append($0) }
        XCTAssertEqual(lines, [long, "\"usage\" windows", "\"usage\" last"])
    }

    func testClaudeScannerParsesAssistantAdvisorAndSkipsSynthetic() throws {
        let jsonl = """
        {"type":"assistant","timestamp":"2026-04-10T14:00:00.000Z","requestId":"req-1","sessionId":"sess-1","message":{"id":"msg-1","model":"claude-opus-4-6","usage":{"input_tokens":100,"cache_read_input_tokens":500,"cache_creation_input_tokens":200,"cache_creation":{"ephemeral_1h_input_tokens":50},"output_tokens":40,"output_tokens_details":{"thinking_tokens":15},"speed":"fast","iterations":[{"type":"advisor_message","model":"claude-haiku-4-5","input_tokens":20,"output_tokens":10}]}}}
        {"type":"assistant","timestamp":"2026-04-10T14:00:01.000Z","requestId":"req-1","sessionId":"sess-1","message":{"id":"msg-1","model":"claude-opus-4-6","usage":{"input_tokens":100,"cache_read_input_tokens":500,"cache_creation_input_tokens":200,"output_tokens":80}}}
        {"type":"assistant","timestamp":"2026-04-10T14:00:02.000Z","requestId":"req-2","sessionId":"sess-1","message":{"id":"msg-2","model":"<synthetic>","usage":{"input_tokens":999,"output_tokens":999}}}
        """
        let file = tempDir.appendingPathComponent("claude.jsonl")
        try jsonl.write(to: file, atomically: true, encoding: .utf8)

        var cache = StatsScanCache()
        let output = ClaudeTranscriptScanner.scan(directories: [tempDir], cache: &cache)
        XCTAssertEqual(output.scannedFiles, 1)
        // Two raw copies of msg-1 + 1 advisor iteration; synthetic skipped.
        XCTAssertEqual(output.records.count, 3)

        let deduped = StatsAggregator.deduplicate(output.records)
        XCTAssertEqual(deduped.count, 2)
        let main = try XCTUnwrap(deduped.first { $0.model == "claude-opus-4-6" })
        XCTAssertEqual(main.tokens.output, 80) // Max across streaming chunks.
        XCTAssertEqual(main.tokens.reasoning, 15)
        XCTAssertEqual(main.cacheCreation1hTokens, 50)
        XCTAssertEqual(main.speed, .fast)

        let advisor = try XCTUnwrap(deduped.first { $0.model == "claude-haiku-4-5" })
        XCTAssertEqual(advisor.tokens.uncachedInput, 20)
        XCTAssertEqual(advisor.tokens.output, 10)
    }

    func testCodexScannerHandlesRequestLedgerCumulativeDeltasAndForkSuppression() throws {
        let jsonl = """
        {"type":"session_meta","timestamp":"2026-04-11T10:00:00.000Z","payload":{"id":"codex-sess-1","model_provider":"openai"}}
        {"type":"turn_context","timestamp":"2026-04-11T10:00:01.000Z","payload":{"model":"gpt-5.3-codex"}}
        {"type":"event_msg","timestamp":"2026-04-11T10:00:01.500Z","payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"priority"}}}
        {"type":"event_msg","timestamp":"2026-04-11T10:00:05.000Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":1200},"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":1200}}}}
        {"type":"event_msg","timestamp":"2026-04-11T10:00:06.000Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":1200},"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":1200}}}}
        {"type":"token_usage_record","timestamp":"2026-04-11T10:00:20.000Z","payload":{"response_id":"resp-99","usage":{"input_tokens":500,"cached_input_tokens":200,"output_tokens":100,"total_tokens":600}}}
        """
        let file = tempDir.appendingPathComponent("codex.jsonl")
        try jsonl.write(to: file, atomically: true, encoding: .utf8)

        let records = CodexTranscriptScanner.parseFile(file)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].model, "gpt-5.3-codex")
        XCTAssertEqual(records[0].speed, .fast)
        XCTAssertEqual(records[0].tokens.uncachedInput, 400)
        XCTAssertEqual(records[0].tokens.cachedInput, 600)
        XCTAssertEqual(records[0].tokens.output, 200)
        XCTAssertEqual(records[0].tokens.reasoning, 50)
        XCTAssertEqual(records[1].dedupeKey, "codex:codex-sess-1:resp-99")
        XCTAssertEqual(records[1].tokens.uncachedInput, 300)

        // Forked session bursts within 1s of session_meta are suppressed.
        let forked = """
        {"type":"session_meta","timestamp":"2026-04-11T11:00:00.000Z","payload":{"id":"codex-fork-1","forked_from_id":"codex-sess-1"}}
        {"type":"turn_context","timestamp":"2026-04-11T11:00:00.010Z","payload":{"model":"gpt-5.3-codex"}}
        {"type":"token_usage_record","timestamp":"2026-04-11T11:00:00.050Z","payload":{"response_id":"resp-copied","usage":{"input_tokens":500,"cached_input_tokens":200,"output_tokens":100,"total_tokens":600}}}
        {"type":"token_usage_record","timestamp":"2026-04-11T11:00:10.000Z","payload":{"response_id":"resp-new","usage":{"input_tokens":800,"cached_input_tokens":100,"output_tokens":50,"total_tokens":850}}}
        """
        let forkFile = tempDir.appendingPathComponent("codex-fork.jsonl")
        try forked.write(to: forkFile, atomically: true, encoding: .utf8)
        let forkRecords = CodexTranscriptScanner.parseFile(forkFile)
        XCTAssertEqual(forkRecords.count, 1)
        XCTAssertEqual(forkRecords[0].dedupeKey, "codex:codex-fork-1:resp-new")
    }

    func testCopilotPiMuseAndGrokScanners() throws {
        // Copilot
        let copilotLine = """
        {"type":"session.usage_record","id":"ev-1","timestamp":"2026-04-12T08:00:00Z","data":{"usage":{"accounting":{"sourceSessionId":"cp-1"},"model":"claude-sonnet-4.5","inputTokens":1000,"cacheReadTokens":400,"cacheWriteTokens":100,"outputTokens":200,"reasoningTokens":40}}}
        """
        let copilot = try XCTUnwrap(CopilotTranscriptScanner.parseLine(copilotLine))
        XCTAssertEqual(copilot.provider, .copilot)
        XCTAssertEqual(copilot.rateModel, "claude-sonnet-4-5")
        XCTAssertEqual(copilot.tokens.uncachedInput, 500)
        XCTAssertEqual(copilot.tokens.cachedInput, 400)
        XCTAssertEqual(copilot.tokens.cacheCreation, 100)

        // Pi (skips faux provider)
        var piSession = ""
        XCTAssertNil(PiTranscriptScanner.parseLine(#"{"type":"session","id":"pi-sess-1"}"#, sessionId: &piSession))
        XCTAssertEqual(piSession, "pi-sess-1")
        XCTAssertNil(PiTranscriptScanner.parseLine(
            #"{"type":"message","id":"m0","timestamp":"2026-04-12T08:00:00Z","message":{"role":"assistant","provider":"faux","model":"fake","usage":{"input":10,"output":10}}}"#,
            sessionId: &piSession
        ))
        let pi = try XCTUnwrap(PiTranscriptScanner.parseLine(
            #"{"type":"message","id":"m1","timestamp":"2026-04-12T08:01:00Z","message":{"role":"assistant","provider":"anthropic","model":"claude-sonnet-4-6","usage":{"input":300,"output":50,"cacheRead":100,"cost":{"total":0.02}}}}"#,
            sessionId: &piSession
        ))
        XCTAssertEqual(pi.provider, .pi)
        XCTAssertEqual(pi.model, "anthropic/claude-sonnet-4-6")
        XCTAssertEqual(pi.rateModel, "claude-sonnet-4-6")
        XCTAssertEqual(pi.reportedCostUsd, 0.02)

        // Muse (microsecond recorded_at)
        let muse = try XCTUnwrap(MuseTranscriptScanner.parseLine(
            #"{"schema_version":1,"record_type":"event","payload_type":"runtime.session","payload_schema_version":1,"id":"ev-m1","recorded_at":1775980800000000,"stream":{"kind":"session","id":"ms-1"},"payload":{"event":{"kind":"model_completed","model":"muse-1","usage":{"input_tokens":500,"cache_read_tokens":200,"output_tokens":80}}}}"#
        ))
        XCTAssertEqual(muse.provider, .muse)
        XCTAssertEqual(muse.timestampMs, 1_775_980_800_000)
        XCTAssertEqual(muse.tokens.uncachedInput, 300)

        // Grok
        let grok = GrokTranscriptScanner.parseLine(
            #"{"timestamp":1775980800000,"params":{"sessionId":"g-1","update":{"sessionUpdate":"turn_completed","prompt_id":"p1","usage":{"inputTokens":600,"cachedReadTokens":200,"outputTokens":100,"costUsdTicks":50000000,"modelUsage":{"grok-4":{"inputTokens":600,"cachedReadTokens":200,"outputTokens":100,"costUsdTicks":50000000}}}}}}"#
        )
        XCTAssertEqual(grok.count, 1)
        XCTAssertEqual(grok[0].provider, .grok)
        XCTAssertEqual(grok[0].model, "grok-4")
        XCTAssertEqual(grok[0].reportedCostUsd ?? 0, 0.005, accuracy: 0.00001)
    }

    func testOpenCodeSQLiteAndLegacyJSONScanner() throws {
        let dbURL = tempDir.appendingPathComponent("opencode.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let createSQL = "CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT);"
        XCTAssertEqual(sqlite3_exec(db, createSQL, nil, nil, nil), SQLITE_OK)
        let msgJSON = #"{"role":"assistant","modelID":"kimi-k2.5","providerID":"moonshot","tokens":{"input":400,"output":90,"reasoning":30,"cache":{"read":200,"write":50}},"cost":0}"#
        let insertSQL = "INSERT INTO message VALUES ('oc-1', 'oc-sess-1', 1775980800000, '\(msgJSON)');"
        XCTAssertEqual(sqlite3_exec(db, insertSQL, nil, nil, nil), SQLITE_OK)

        var cache = StatsScanCache()
        let output = OpenCodeDatabaseScanner.scan(dataDirectories: [tempDir], cache: &cache)
        XCTAssertEqual(output.scannedFiles, 1)
        XCTAssertEqual(output.records.count, 1)
        XCTAssertEqual(output.records[0].provider, .opencode)
        XCTAssertEqual(output.records[0].model, "kimi-k2.5")
        XCTAssertEqual(output.records[0].tokens.output, 120) // output + reasoning
        XCTAssertEqual(output.records[0].tokens.reasoning, 30)
        XCTAssertNil(output.records[0].reportedCostUsd) // Paid/unknown zero defers to API pricing
    }

    func testAntigravitySQLiteProtobufScannerAndScanCache() throws {
        // Hand-encode a minimal gen_metadata protobuf blob:
        // root { field 1 (gen): { field 3 (modelId=1026 = claude-opus-4-6), field 4 (usage): {
        //   field 2 (input=120), field 3 (output=40), field 5 (cached=300), field 11 (key="req-ag-1")
        // }, field 9 (timeWrapper): { field 4 (ts): { field 1 (seconds=1775980800) } } } }
        let usageBlob = protoVarint(2, 120)
            + protoVarint(3, 40)
            + protoVarint(5, 300)
            + protoBytes(11, Data("req-ag-1".utf8))
        let tsBlob = protoVarint(1, 1_775_980_800)
        let timeWrapper = protoBytes(4, tsBlob)
        let genBlob = protoVarint(3, 1026)
            + protoBytes(4, usageBlob)
            + protoBytes(9, timeWrapper)
        let rootBlob = protoBytes(1, genBlob)

        let dbURL = tempDir.appendingPathComponent("conv-1.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE gen_metadata (idx INTEGER, data BLOB);", nil, nil, nil), SQLITE_OK)
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO gen_metadata (idx, data) VALUES (0, ?);", -1, &stmt, nil), SQLITE_OK)
        _ = rootBlob.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, 1, ptr.baseAddress, Int32(rootBlob.count), nil)
        }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        sqlite3_finalize(stmt)

        var cache = StatsScanCache()
        let output = AntigravityDatabaseScanner.scan(directories: [tempDir], cache: &cache)
        XCTAssertEqual(output.scannedFiles, 1)
        XCTAssertEqual(output.records.count, 1)
        XCTAssertEqual(output.records[0].provider, .antigravity)
        XCTAssertEqual(output.records[0].model, "claude-opus-4-6")
        XCTAssertEqual(output.records[0].tokens.uncachedInput, 120)
        XCTAssertEqual(output.records[0].tokens.cachedInput, 300)
        XCTAssertEqual(output.records[0].tokens.output, 40)
        XCTAssertEqual(output.records[0].timestampMs, 1_775_980_800_000)

        // Verify scan cache round-trips cleanly to disk.
        let cacheURL = tempDir.appendingPathComponent("cache.json")
        cache.save(to: cacheURL)
        let reloaded = StatsScanCache.load(from: cacheURL)
        XCTAssertEqual(reloaded.files.count, 1)
    }

    func testAntigravityScansCLIAndT3CodeAccountConversations() throws {
        let t3Account = tempDir.appendingPathComponent(".t3/userdata/providers/antigravity/account-1")
        try FileManager.default.createDirectory(at: t3Account, withIntermediateDirectories: true)

        let paths = AntigravityDatabaseScanner.defaultDirectories(home: tempDir, environment: [:])
            .map(\.path)
        XCTAssertTrue(paths.contains { $0.hasSuffix("/.gemini/antigravity-cli/conversations") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("/.t3/userdata/providers/antigravity/account-1/antigravity-acp/conversations") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("account-1") }, "The account folder also holds its sign-in")
    }

    func testAntigravityReadsCleanlyClosedWALDatabase() throws {
        let usage = protoVarint(2, 120) + protoVarint(3, 40)
        let blob = protoBytes(1, protoVarint(3, 1026) + protoBytes(4, usage))
        let hex = blob.map { String(format: "%02x", $0) }.joined()
        let dbURL = tempDir.appendingPathComponent("closed #1.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
        PRAGMA journal_mode = WAL;
        CREATE TABLE gen_metadata (idx INTEGER, data BLOB);
        INSERT INTO gen_metadata VALUES (0, x'\(hex)');
        PRAGMA wal_checkpoint(TRUNCATE);
        """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbURL.path + suffix) }

        XCTAssertEqual(AntigravityDatabaseScanner.readDatabase(dbURL).map(\.tokens.total), [160])
    }

    // MARK: - Protobuf Test Encoding Helpers

    private func encodeVarint(_ value: UInt64) -> Data {
        var data = Data()
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
        return data
    }

    private func protoVarint(_ field: UInt64, _ value: UInt64) -> Data {
        encodeVarint((field << 3) | 0) + encodeVarint(value)
    }

    private func protoBytes(_ field: UInt64, _ payload: Data) -> Data {
        encodeVarint((field << 3) | 2) + encodeVarint(UInt64(payload.count)) + payload
    }
}
