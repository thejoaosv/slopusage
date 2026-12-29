import Foundation

/// What a machine shares with the user's others: usage summed per half hour, chat and model.
/// It carries no prompts, file names or project names, and the chat id is hashed.
struct MachineUsage: Codable, Hashable, Sendable {
    static let currentVersion = 1

    var version = Self.currentVersion
    let rows: [Row]

    struct Row: Codable, Hashable, Sendable {
        let provider: String
        /// Half hours since 1970, so each viewer can put the usage on their own calendar day.
        let slot: Int64
        let chat: String
        let model: String
        let rateModel: String?
        let speed: UsageSpeed
        /// Which `promptBounds` the average prompt exceeds: some models charge more for long prompts.
        let promptBand: Int
        var input = 0
        var cacheRead = 0
        var cacheWrite = 0
        var cacheWrite1h = 0
        var output = 0
        var reasoning = 0
        var costUsd: Double?
        var calls = 0
        var records = 0

        /// Tells rows apart, and matches the same row on another machine.
        fileprivate var key: String {
            [
                "\(slot)", provider, chat, model, rateModel ?? "", speed.rawValue, "\(promptBand)", costUsd == nil ? "" : "reported"
            ].joined(separator: "|")
        }
    }

    // shortcut: these are the prompt sizes LiteLLM prices change at today, add new ones as they appear.
    private static let promptBounds = [32, 100, 128, 200, 256, 272, 512, 1_000].map { $0 * 1_000 }
    // shortcut: zones offset by 45 minutes (Nepal) can put up to 15 minutes of usage on the next day.
    private static let slotMs: Int64 = 30 * 60 * 1_000
    /// Well above any real count, and low enough that sums can't overflow.
    private static let largestCount = 1_000_000_000_000
    /// The year 2255.
    private static let largestSlot: Int64 = 5_000_000

    init(records: [StatsRecord]) {
        struct Key: Hashable {
            let provider: StatsProvider, slot: Int64, chat: String, model: String, rateModel: String?
            let speed: UsageSpeed, promptBand: Int, isCostReported: Bool
        }
        var rows: [Key: Row] = [:]
        for record in StatsAggregator.deduplicate(records) {
            let tokens = record.tokens
            let averagePrompt = tokens.totalInput / record.modelCalls
            let cost = record.reportedCostUsd.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            let key = Key(
                provider: record.provider, slot: record.timestampMs / Self.slotMs,
                chat: record.sessionId.isEmpty ? "" : Self.hash(Data(record.sessionId.utf8)),
                model: record.model, rateModel: record.rateModel, speed: record.speed,
                promptBand: Self.promptBounds.count { averagePrompt >= $0 }, isCostReported: cost != nil
            )
            var row = rows[key] ?? Row(
                provider: key.provider.rawValue, slot: key.slot, chat: key.chat, model: key.model,
                rateModel: key.rateModel, speed: key.speed, promptBand: key.promptBand
            )
            row.input += tokens.uncachedInput
            row.cacheRead += tokens.cachedInput
            row.cacheWrite += tokens.cacheCreation
            row.cacheWrite1h += record.cacheCreation1hTokens
            row.output += tokens.output
            row.reasoning += tokens.reasoning
            if let cost { row.costUsd = (row.costUsd ?? 0) + cost }
            row.calls += record.modelCalls
            row.records += record.recordCount ?? 1
            rows[key] = row
        }
        // In a fixed order, so unchanged usage encodes to the same bytes.
        self.rows = rows.values.map { ($0.key, $0) }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The rows as records the aggregator can price. The same chat found on two machines, as when a home
    /// folder is synced, gets the same key on both, so it counts once.
    var statsRecords: [StatsRecord] {
        rows.compactMap { row in
            // A provider this version doesn't know, or a count no machine could reach.
            let counts = [row.input, row.cacheRead, row.cacheWrite, row.cacheWrite1h, row.output, row.reasoning, row.calls, row.records]
            guard let provider = StatsProvider(rawValue: row.provider),
                  counts.allSatisfy({ (0...Self.largestCount).contains($0) }),
                  (0...Self.largestSlot).contains(row.slot)
            else { return nil }
            return StatsRecord(
                provider: provider, timestampMs: row.slot * Self.slotMs, model: row.model, rateModel: row.rateModel,
                sessionId: row.chat,
                tokens: TokenCounts(
                    uncachedInput: row.input, cachedInput: row.cacheRead, cacheCreation: row.cacheWrite,
                    output: row.output, reasoning: row.reasoning
                ),
                cacheCreation1hTokens: row.cacheWrite1h, reportedCostUsd: row.costUsd, speed: row.speed,
                modelCalls: row.calls, dedupeKey: row.chat.isEmpty ? nil : row.key, recordCount: row.records
            )
        }
    }

    /// FNV-1a, which gives the same text on every system and run. Not a security measure.
    static func hash(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16)
    }
}
