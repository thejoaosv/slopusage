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
            "\(slot)|\(provider)|\(chat)|\(model)|\(rateModel ?? "")|\(speed.rawValue)|\(promptBand)|\(costUsd == nil ? "" : "reported")"
        }
    }

    // shortcut: these are the prompt sizes LiteLLM prices change at today, add new ones as they appear.
    private static let promptBounds = [32_000, 100_000, 128_000, 200_000, 256_000, 272_000, 512_000, 1_000_000]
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
        let deduped = StatsAggregator.deduplicate(records)
        var rowIndex: [Key: Int] = [:]
        var rowList: [Row] = []
        rowIndex.reserveCapacity(min(deduped.count, 4096))
        rowList.reserveCapacity(min(deduped.count, 4096))
        var chatHashCache: [String: String] = [:]
        chatHashCache.reserveCapacity(256)

        for record in deduped {
            let tokens = record.tokens
            let averagePrompt = tokens.totalInput / record.modelCalls
            let cost = record.reportedCostUsd.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            let chat: String
            if record.sessionId.isEmpty {
                chat = ""
            } else if let cached = chatHashCache[record.sessionId] {
                chat = cached
            } else {
                let h = Self.hashUTF8(record.sessionId)
                chatHashCache[record.sessionId] = h
                chat = h
            }
            var band = 0
            for bound in Self.promptBounds {
                if averagePrompt >= bound { band += 1 } else { break }
            }
            let key = Key(
                provider: record.provider, slot: record.timestampMs / Self.slotMs,
                chat: chat, model: record.model, rateModel: record.rateModel, speed: record.speed,
                promptBand: band, isCostReported: cost != nil
            )
            let idx: Int
            if let existing = rowIndex[key] {
                idx = existing
            } else {
                idx = rowList.count
                rowIndex[key] = idx
                rowList.append(Row(
                    provider: key.provider.rawValue, slot: key.slot, chat: key.chat, model: key.model,
                    rateModel: key.rateModel, speed: key.speed, promptBand: key.promptBand
                ))
            }
            rowList[idx].input += tokens.uncachedInput
            rowList[idx].cacheRead += tokens.cachedInput
            rowList[idx].cacheWrite += tokens.cacheCreation
            rowList[idx].cacheWrite1h += record.cacheCreation1hTokens
            rowList[idx].output += tokens.output
            rowList[idx].reasoning += tokens.reasoning
            if let cost { rowList[idx].costUsd = (rowList[idx].costUsd ?? 0) + cost }
            rowList[idx].calls += record.modelCalls
            rowList[idx].records += record.recordCount ?? 1
        }
        // In a fixed order, so unchanged usage encodes to the same bytes.
        var keyed: [(String, Row)] = []
        keyed.reserveCapacity(rowList.count)
        for row in rowList {
            keyed.append((row.key, row))
        }
        keyed.sort { $0.0 < $1.0 }
        self.rows = keyed.map(\.1)
    }

    /// The rows as records the aggregator can price. The same chat found on two machines, as when a home
    /// folder is synced, gets the same key on both, so it counts once.
    var statsRecords: [StatsRecord] {
        var result: [StatsRecord] = []
        result.reserveCapacity(rows.count)
        let maxCount = Self.largestCount
        let maxSlot = Self.largestSlot
        for row in rows {
            guard let provider = StatsProvider(rawValue: row.provider),
                  row.slot >= 0, row.slot <= maxSlot,
                  row.input >= 0, row.input <= maxCount,
                  row.cacheRead >= 0, row.cacheRead <= maxCount,
                  row.cacheWrite >= 0, row.cacheWrite <= maxCount,
                  row.cacheWrite1h >= 0, row.cacheWrite1h <= maxCount,
                  row.output >= 0, row.output <= maxCount,
                  row.reasoning >= 0, row.reasoning <= maxCount,
                  row.calls >= 0, row.calls <= maxCount,
                  row.records >= 0, row.records <= maxCount
            else { continue }
            result.append(StatsRecord(
                provider: provider, timestampMs: row.slot * Self.slotMs, model: row.model, rateModel: row.rateModel,
                sessionId: row.chat,
                tokens: TokenCounts(
                    uncachedInput: row.input, cachedInput: row.cacheRead, cacheCreation: row.cacheWrite,
                    output: row.output, reasoning: row.reasoning
                ),
                cacheCreation1hTokens: row.cacheWrite1h, reportedCostUsd: row.costUsd, speed: row.speed,
                modelCalls: row.calls, dedupeKey: row.chat.isEmpty ? nil : row.key, recordCount: row.records
            ))
        }
        return result
    }

    /// FNV-1a, which gives the same text on every system and run. Not a security measure.
    static func hash(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { buf in
            for byte in buf { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        }
        return String(hash, radix: 16)
    }

    private static func hashUTF8(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16)
    }
}
