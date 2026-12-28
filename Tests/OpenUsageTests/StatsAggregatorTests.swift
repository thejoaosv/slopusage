import SwiftUI
import XCTest
@testable import OpenUsage

final class StatsAggregatorTests: XCTestCase {
    private let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private func date(_ day: String) -> Date {
        StatsCalendar.parseDay(day)!
    }

    private func ms(_ day: String) -> Int64 {
        Int64((date(day).timeIntervalSince1970 * 1000.0).rounded())
    }

    func testStreaksActiveTodayYesterdayAndBroken() {
        let days = [
            "2026-03-01", "2026-03-02", "2026-03-03", "2026-03-04", // 4-day longest streak
            "2026-03-10", "2026-03-11", "2026-03-12"                // 3-day recent streak
        ]

        // Today is 2026-03-12 -> active today, current = 3, longest = 4.
        let activeToday = StatsAggregator.computeStreaks(activeDays: days, today: "2026-03-12")
        XCTAssertEqual(activeToday.current, 3)
        XCTAssertTrue(activeToday.currentActiveToday)
        XCTAssertEqual(activeToday.longest, 4)
        XCTAssertEqual(activeToday.longestStartDay, "2026-03-01")
        XCTAssertEqual(activeToday.longestEndDay, "2026-03-04")
        XCTAssertEqual(activeToday.activeDays, 7)

        // Today is 2026-03-13 -> yesterday was active, streak still alive at 3 (not yet active today).
        let activeYesterday = StatsAggregator.computeStreaks(activeDays: days, today: "2026-03-13")
        XCTAssertEqual(activeYesterday.current, 3)
        XCTAssertFalse(activeYesterday.currentActiveToday)
        XCTAssertEqual(activeYesterday.longest, 4)

        // Today is 2026-03-14 -> gap of 2 days, current streak resets to 0 while longest stays 4.
        let broken = StatsAggregator.computeStreaks(activeDays: days, today: "2026-03-14")
        XCTAssertEqual(broken.current, 0)
        XCTAssertFalse(broken.currentActiveToday)
        XCTAssertEqual(broken.longest, 4)
    }

    func testAllTimeTotalsPeakDaysTopModelTopProviderAndRangeFiltering() {
        let records: [StatsRecord] = [
            // Day 1 (older than 7d): massive cheap tokens on Gemini Flash -> highest token day!
            StatsRecord(
                provider: .antigravity,
                timestampMs: ms("2026-04-01"),
                model: "gemini-2.5-flash",
                sessionId: "ag-1",
                tokens: TokenCounts(uncachedInput: 4_000_000, cachedInput: 6_000_000, output: 1_000_000)
            ),
            // Day 2: expensive Opus usage -> highest spend day!
            StatsRecord(
                provider: .claude,
                timestampMs: ms("2026-04-14"),
                model: "claude-opus-4-6",
                sessionId: "cl-1",
                tokens: TokenCounts(uncachedInput: 2_000_000, cachedInput: 1_000_000, output: 1_000_000)
            ),
            // Day 3 (today): Codex usage
            StatsRecord(
                provider: .codex,
                timestampMs: ms("2026-04-15"),
                model: "gpt-5.3-codex",
                sessionId: "cx-1",
                tokens: TokenCounts(uncachedInput: 500_000, cachedInput: 500_000, output: 100_000)
            )
        ]

        let allTime = StatsAggregator.aggregate(
            localRecords: records,
            apiHistory: [],
            sources: [],
            rates: .bundled,
            range: .allTime,
            now: date("2026-04-15"),
            calendar: utcCalendar
        )

        XCTAssertEqual(allTime.streak.current, 2) // Apr 14 + Apr 15
        XCTAssertTrue(allTime.streak.currentActiveToday)
        XCTAssertEqual(allTime.streak.longest, 2)
        XCTAssertEqual(allTime.tokens.total, 11_000_000 + 4_000_000 + 1_100_000)
        XCTAssertEqual(allTime.peakTokenDay?.day, "2026-04-01")
        XCTAssertEqual(allTime.peakTokenDay?.tokens, 11_000_000)
        XCTAssertEqual(allTime.peakSpendDay?.day, "2026-04-14")
        XCTAssertEqual(allTime.mostUsedProviderByCost?.provider, .claude)
        XCTAssertEqual(allTime.mostUsedProviderByTokens?.provider, .antigravity)
        XCTAssertEqual(allTime.mostUsedModelByCost?.model, "claude-opus-4-6")
        XCTAssertEqual(allTime.mostUsedModelByTokens?.model, "gemini-2.5-flash")
        XCTAssertEqual(allTime.totalSessions, 3)

        // 7-day range excludes 2026-04-01 from range totals, while keeping all-time streak intact!
        let sevenDays = StatsAggregator.aggregate(
            localRecords: records,
            apiHistory: [],
            sources: [],
            rates: .bundled,
            range: .days7,
            now: date("2026-04-15"),
            calendar: utcCalendar
        )
        XCTAssertEqual(sevenDays.tokens.total, 4_000_000 + 1_100_000)
        XCTAssertEqual(sevenDays.peakTokenDay?.day, "2026-04-14")
        XCTAssertEqual(sevenDays.streak.activeDays, 3) // All-time active days still 3.
    }

    func testMergesPersistedAPIHistoryWithoutDoubleCountingLocalLogs() async throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("api-hist-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let store = PersistedProviderHistoryStore(fileURL: tempFile)
        let dayDate = utcCalendar.startOfDay(for: date("2026-04-15"))

        // Cursor API history (no local scanner -> MUST be included).
        var cursorHistory = UsageHistory(calendar: utcCalendar, asOf: dayDate)
        cursorHistory.days[dayDate] = UsageDay(
            totals: UsageTotals(values: [.spend: 12.50, .tokens: 2_000_000]),
            byModel: ["claude-sonnet-4-6": UsageTotals(values: [.spend: 12.50, .tokens: 2_000_000])]
        )
        await store.record(providerKind: .cursor, accountID: "cursor@1", history: cursorHistory)

        // Codex API history on the SAME day as local Codex logs -> MUST NOT double count!
        var codexHistory = UsageHistory(calendar: utcCalendar, asOf: dayDate)
        codexHistory.days[dayDate] = UsageDay(
            totals: UsageTotals(values: [.tokens: 999_999]),
            byModel: nil
        )
        await store.record(providerKind: .codex, accountID: "codex@1", history: codexHistory)

        let persisted = await store.allEntries()
        let localCodex = [
            StatsRecord(
                provider: .codex,
                timestampMs: ms("2026-04-15"),
                model: "gpt-5.3-codex",
                tokens: TokenCounts(uncachedInput: 100_000, output: 50_000)
            )
        ]

        let merged = StatsAggregator.aggregate(
            localRecords: localCodex,
            apiHistory: persisted,
            sources: [],
            rates: .bundled,
            range: .allTime,
            now: date("2026-04-15"),
            calendar: utcCalendar
        )

        // Total tokens = 2,000,000 (Cursor API) + 150,000 (local Codex), NOT +999,999.
        XCTAssertEqual(merged.tokens.total, 2_150_000)
        XCTAssertEqual(merged.providersByCost.map(\.provider), [.cursor, .codex])
    }

    @MainActor
    func testStatsShareCardRendersPNG() {
        let records = [
            StatsRecord(
                provider: .claude,
                timestampMs: ms("2026-04-15"),
                model: "claude-opus-4-6",
                sessionId: "s1",
                tokens: TokenCounts(uncachedInput: 500_000, cachedInput: 2_000_000, output: 100_000)
            ),
            StatsRecord(
                provider: .pi,
                timestampMs: ms("2026-04-14"),
                model: "anthropic/claude-sonnet-4-6",
                sessionId: "s2",
                tokens: TokenCounts(uncachedInput: 200_000, output: 50_000)
            )
        ]
        let snapshot = StatsAggregator.aggregate(
            localRecords: records,
            apiHistory: [],
            sources: [
                StatsSourceReport(provider: .claude, origin: .localLogs, scannedFiles: 1, records: 1),
                StatsSourceReport(provider: .pi, origin: .localLogs, scannedFiles: 1, records: 1)
            ],
            rates: .bundled,
            range: .allTime,
            now: date("2026-04-15"),
            calendar: utcCalendar
        )
        let png = ShareCardRenderer.png(for: StatsShareCard(snapshot: snapshot, appearance: .dark))
        XCTAssertNotNil(png)
        XCTAssertGreaterThan(png?.count ?? 0, 1_000)
    }
}
