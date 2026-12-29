import SwiftUI
import XCTest
@testable import SlopUsage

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

    func testTestsKeepTheirStatsOutOfTheUsersFolder() {
        XCTAssertTrue(StatsStoragePaths.baseDirectory().path.hasPrefix(FileManager.default.temporaryDirectory.path))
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

    func testHeatmapGridBuildsDailyTokensWithResilientQuartilesAndProviderBreakdown() throws {
        let daily: [StatsDailyPoint] = [
            StatsDailyPoint(
                day: "2026-04-10",
                tokens: 1_000_000,
                costUsd: 2.0,
                byProvider: [.claude: StatsProviderDayContribution(tokens: 1_000_000, costUsd: 2.0)]
            ),
            StatsDailyPoint(
                day: "2026-04-12",
                tokens: 5_000_000,
                costUsd: 8.0,
                byProvider: [
                    .claude: StatsProviderDayContribution(tokens: 3_000_000, costUsd: 5.0),
                    .codex: StatsProviderDayContribution(tokens: 2_000_000, costUsd: 3.0)
                ]
            ),
            StatsDailyPoint(
                day: "2026-04-14",
                tokens: 10_000_000,
                costUsd: 20.0,
                byProvider: [.claude: StatsProviderDayContribution(tokens: 10_000_000, costUsd: 20.0)]
            ),
            // Massive spike day shouldn't flatten other active days to 0.
            StatsDailyPoint(
                day: "2026-04-15",
                tokens: 80_000_000,
                costUsd: 120.0,
                byProvider: [.codex: StatsProviderDayContribution(tokens: 80_000_000, costUsd: 120.0)]
            )
        ]

        let grid = StatsHeatmapGrid.build(
            daily: daily,
            metric: .tokens,
            weeksCount: 16,
            referenceDate: date("2026-04-15"),
            calendar: utcCalendar
        )

        XCTAssertEqual(grid.weeks.count, 16)
        XCTAssertTrue(grid.weeks.allSatisfy { $0.cells.count == 7 })
        XCTAssertEqual(grid.activeDays, 4)
        XCTAssertEqual(grid.totalTokens, 96_000_000)
        XCTAssertEqual(grid.averageTokensPerActiveDay, 24_000_000)
        XCTAssertEqual(grid.peakDay?.day, "2026-04-15")
        XCTAssertEqual(grid.peakDay?.tokens, 80_000_000)

        let cellsByDay = Dictionary(
            grid.weeks.flatMap(\.cells).compactMap { cell in cell.day.map { ($0, cell) } },
            uniquingKeysWith: { first, _ in first }
        )
        let apr12 = try XCTUnwrap(cellsByDay["2026-04-12"])
        XCTAssertGreaterThanOrEqual(apr12.intensity, 2)
        XCTAssertEqual(apr12.providers.map(\.provider), [.claude, .codex])
        let apr15 = try XCTUnwrap(cellsByDay["2026-04-15"])
        XCTAssertEqual(apr15.intensity, 4)
        let emptyDay = try XCTUnwrap(cellsByDay["2026-04-11"])
        XCTAssertEqual(emptyDay.intensity, 0)
        XCTAssertFalse(emptyDay.hasActivity)
        // Month labels should exist for the 16-week span.
        XCTAssertGreaterThanOrEqual(grid.weeks.compactMap(\.monthLabel).count, 3)
    }

    @MainActor
    func testHeatmapDetailKeepsOneHeightAcrossDaysAndMetrics() throws {
        let daily = [
            StatsDailyPoint(
                day: "2026-04-15",
                tokens: 5_000_000,
                costUsd: 8.0,
                byProvider: [
                    .claude: StatsProviderDayContribution(tokens: 3_000_000, costUsd: 5.0),
                    .codex: StatsProviderDayContribution(tokens: 2_000_000, costUsd: 3.0)
                ]
            )
        ]
        var heights: Set<CGFloat> = []
        for metric in StatsHeatmapMetric.allCases {
            for points in [daily, []] {
                let grid = StatsHeatmapGrid.build(
                    daily: points, metric: metric, referenceDate: date("2026-04-15"), calendar: utcCalendar
                )
                let cells = grid.weeks.flatMap(\.cells)
                let used = cells.first { $0.day == "2026-04-15" }
                let unused = try XCTUnwrap(cells.first { $0.day == "2026-04-14" })
                for inspected in [nil, used, unused] {
                    let detail = StatsHeatmapDetail(grid: grid, inspected: inspected).frame(width: 300)
                    heights.insert(NSHostingView(rootView: detail).fittingSize.height)
                }
            }
        }
        XCTAssertEqual(heights.count, 1, "Hovering a day must not move the cards below: \(heights)")
    }

    @MainActor
    func testHeatmapHoverHasNoGapsBetweenDays() {
        let grid = StatsHeatmapGrid.build(daily: [], metric: .tokens, referenceDate: date("2026-04-15"), calendar: utcCalendar)
        let pitch: CGFloat = 20
        let width = pitch * CGFloat(grid.weeks.count) - 2.5
        func day(_ x: CGFloat, _ y: CGFloat) -> String? {
            StatsHeatmapCard.day(at: CGPoint(x: x, y: y), width: width, weeks: grid.weeks)
        }
        for x in stride(from: 0, to: width, by: 0.5) where Int((x + 1.25) / pitch) < grid.weeks.count - 1 {
            XCTAssertNotNil(day(x, 12.5), "no day at x \(x)")
        }
        XCTAssertEqual(day(pitch + 5, 14 + 5), grid.weeks[1].cells[1].day)
        XCTAssertNil(day(width - 1, 6 * 14 + 5), "days after today have nothing to show")
        XCTAssertNil(day(width + 30, 5))
    }
}
