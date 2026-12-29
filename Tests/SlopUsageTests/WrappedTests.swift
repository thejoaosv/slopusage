import SwiftUI
import XCTest
@testable import SlopUsage

final class WrappedTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func record(
        _ day: String, hour: Int = 14, model: String = "claude-opus-4-6", provider: StatsProvider = .claude, tokens: Int = 1_000, key: String? = nil
    ) -> StatsRecord {
        // A parsed day is its noon.
        let date = StatsCalendar.parseDay(day)!.addingTimeInterval(Double(hour - 12) * 3_600)
        return StatsRecord(
            provider: provider, timestampMs: Int64(date.timeIntervalSince1970 * 1_000), model: model, sessionId: day,
            tokens: TokenCounts(uncachedInput: tokens), dedupeKey: key
        )
    }

    private func report(_ machines: [StatsRecord]...) -> WrappedReport? {
        WrappedReport.make(
            year: 2026,
            usages: machines.enumerated().map { WrappedReport.Usage(name: "Machine \($0)", os: "linux", records: $1) },
            apiHistory: [], rates: .bundled, now: StatsCalendar.parseDay("2027-01-10")!, calendar: calendar
        )
    }

    func testTheYearIsThisOneInDecemberAndTheLastOneInJanuary() {
        func year(_ day: String) -> Int? { WrappedReport.year(at: StatsCalendar.parseDay(day)!, calendar: calendar) }
        XCTAssertEqual(year("2026-12-01"), 2026)
        XCTAssertEqual(year("2027-01-31"), 2026)
        XCTAssertNil(year("2027-02-01"))
        XCTAssertNil(year("2026-11-30"))
    }

    func testOnlyTheYearCountsAndAChatOnTwoMachinesCountsOnce() throws {
        let shared = record("2026-03-02", tokens: 5_000, key: "same")
        let report = try XCTUnwrap(report(
            [shared, record("2025-12-31", tokens: 9_000), record("2027-01-01", tokens: 9_000)],
            [shared, record("2026-03-03", tokens: 2_000), record("2026-03-04", tokens: 3_000)]
        ))
        XCTAssertEqual(report.stats.tokens.total, 10_000)
        XCTAssertEqual(report.machines.map(\.share), [0.5, 0.5])
        XCTAssertEqual(report.stats.streak.longest, 3)
        XCTAssertNil(self.report([record("2026-03-02"), record("2026-03-03")]), "two days are no year")
    }

    func testTheMainModelLedTheMostDaysNotTheMostTokens() throws {
        let report = try XCTUnwrap(report([
            record("2026-01-05", model: "gpt-6.2-sol", provider: .codex, tokens: 90_000),
            record("2026-01-06"), record("2026-01-06", model: "gpt-6.2-sol", provider: .codex, tokens: 10),
            record("2026-06-07"),
        ]))
        XCTAssertEqual(report.models.map(\.name), ["Opus 4.6", "GPT-6.2 Sol"])
        XCTAssertEqual(report.models.map(\.days.count), [2, 1])
        XCTAssertEqual(report.unit, .month)
        XCTAssertEqual(report.bars.map(\.start), (1...6).map { "2026-0\($0)-01" }, "months without usage keep their bar")
        XCTAssertEqual(report.bars[0].tokens, [.codex: 90_010, .claude: 1_000])
    }

    func testAShortHistoryIsToldInDays() throws {
        let report = try XCTUnwrap(report([record("2026-12-01"), record("2026-12-02"), record("2026-12-04")]))
        XCTAssertEqual(report.unit, .day)
        XCTAssertEqual(report.bars.map(\.total), [1_000, 1_000, 0, 1_000])
    }

    func testTheTitleComesFromTheHoursThenTheDays() throws {
        let weekdays = ["2026-03-02", "2026-03-04", "2026-03-10"]
        let night = try XCTUnwrap(report(weekdays.map { record($0, hour: 2) }))
        XCTAssertEqual(night.title, .nightShift)
        XCTAssertEqual(night.busiestHour, 2)
        XCTAssertEqual(night.quietHours?.start, 3)
        XCTAssertEqual(night.quietHours?.end, 2)
        XCTAssertEqual(try XCTUnwrap(report(weekdays.map { record($0, hour: 6) })).title, .earlyBird)
        XCTAssertEqual(try XCTUnwrap(report(["2026-03-07", "2026-03-08", "2026-03-10"].map { record($0) })).title, .weekendWarrior)
        XCTAssertEqual(try XCTUnwrap(report(weekdays.map { record($0) })).title, .sprinter)
    }

    func testModelNamesReadLikeNames() {
        XCTAssertEqual(WrappedReport.modelName("claude-opus-5-6"), "Opus 5.6")
        XCTAssertEqual(WrappedReport.modelName("claude-sonnet-4.5"), "Sonnet 4.5")
        XCTAssertEqual(WrappedReport.modelName("gpt-5.3-codex"), "GPT-5.3 Codex")
        XCTAssertEqual(WrappedReport.modelName("gemini-3.1-pro"), "Gemini 3.1 Pro")
        XCTAssertEqual(WrappedReport.modelName("claude"), "Claude")
    }

    func testSlidesWithoutDataAreLeftOut() throws {
        let one = try XCTUnwrap(report([record("2026-03-02"), record("2026-03-04"), record("2026-03-10")]))
        let slides = WrappedSlide.slides(for: one)
        XCTAssertEqual(slides, [.cover, .tokens, .models, .hours, .peak, .title, .card])
    }

    @MainActor
    func testTheCardRendersAtItsSize() throws {
        let report = try XCTUnwrap(report([record("2026-03-02"), record("2026-03-04"), record("2026-03-10")]))
        let png = try XCTUnwrap(ShareCardRenderer.png(for: WrappedCard(report: report)))
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(CGSize(width: image.pixelsWide, height: image.pixelsHigh), WrappedCard.size.applying(CGAffineTransform(scaleX: 4, y: 4)))
    }

    func testTheBannerTopsEveryTabUntilThatYearIsOpenedThenOnlyStats() {
        for tab in DashboardTab.allCases {
            XCTAssertTrue(WrappedBanner.shows(2026, on: tab, openedYear: 2025))
            XCTAssertEqual(WrappedBanner.shows(2026, on: tab, openedYear: 2026), tab == .stats)
        }
    }
}
