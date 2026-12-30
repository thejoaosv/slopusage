import Foundation

/// Metric displayed by the daily activity heatmap.
enum StatsHeatmapMetric: String, CaseIterable, Codable, Hashable, Sendable {
    case tokens
    case spend

    static let defaultsKey = "statsHeatmapMetric"

    var label: String {
        switch self {
        case .tokens: String(localized: "Tokens")
        case .spend: String(localized: "Cost")
        }
    }
}

struct StatsHeatmapProviderShare: Hashable, Sendable, Identifiable {
    let provider: StatsProvider
    let tokens: Int
    let costUsd: Double

    var id: StatsProvider { provider }
}

struct StatsHeatmapCell: Hashable, Sendable, Identifiable {
    /// `YYYY-MM-DD`, or nil for future days in the trailing column after `today`.
    let day: String?
    let weekday: Int
    let tokens: Int
    let costUsd: Double
    /// 0 (no activity) through 4 (highest intensity).
    let intensity: Int
    let providers: [StatsHeatmapProviderShare]

    var id: String { day ?? "empty-\(weekday)" }
    var hasActivity: Bool { tokens > 0 || costUsd > 0 }
}

struct StatsHeatmapWeek: Hashable, Sendable, Identifiable {
    let index: Int
    let monthLabel: String?
    let cells: [StatsHeatmapCell]

    var id: Int { index }
}

/// Pure, testable data model for the multi-week daily usage heatmap.
struct StatsHeatmapGrid: Hashable, Sendable {
    let weeks: [StatsHeatmapWeek]
    let metric: StatsHeatmapMetric
    let activeDays: Int
    let totalDays: Int
    let totalTokens: Int
    let totalCostUsd: Double
    let averageTokensPerActiveDay: Int
    let averageCostPerActiveDay: Double
    let peakDay: StatsPeakDay?

    static let defaultWeeksCount = 16

    static func build(
        daily: [StatsDailyPoint],
        metric: StatsHeatmapMetric,
        weeksCount: Int = defaultWeeksCount,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> StatsHeatmapGrid {
        let clampedWeeks = max(1, weeksCount)
        let today = StatsCalendar.dayString(from: referenceDate, calendar: calendar)
        let todayWeekday = StatsCalendar.mondayBasedWeekday(for: today) ?? 6
        let totalSlots = clampedWeeks * 7
        let trailingBlank = 6 - todayWeekday
        let activeSlots = totalSlots - trailingBlank

        let lookup = Dictionary(daily.map { ($0.day, $0) }, uniquingKeysWith: { _, latest in latest })

        var slotDays: [String?] = []
        slotDays.reserveCapacity(totalSlots)
        if let todayIdx = StatsCalendar.dayIndex(for: today) {
            let startIdx = todayIdx - Int64(activeSlots - 1)
            for index in 0..<activeSlots {
                slotDays.append(StatsCalendar.dayString(forDayIndex: startIdx + Int64(index)))
            }
        } else {
            for index in 0..<activeSlots {
                let offset = -(activeSlots - 1 - index)
                slotDays.append(StatsCalendar.addDays(offset, to: today))
            }
        }
        for _ in 0..<trailingBlank { slotDays.append(nil) }

        func rawValue(for point: StatsDailyPoint) -> Double {
            switch metric {
            case .tokens: Double(point.tokens)
            case .spend: point.costUsd
            }
        }

        // Gather positive daily values inside the visible window to compute resilient quartile thresholds.
        let positiveValues: [Double] = slotDays
            .compactMap { $0.flatMap { lookup[$0] } }
            .map(rawValue)
            .filter { $0 > 0 }
            .sorted()

        let thresholds = quartileThresholds(for: positiveValues)

        var activeDays = 0
        var totalTokens = 0
        var totalCostUsd = 0.0
        var peakPoint: StatsDailyPoint?

        for day in slotDays.compactMap({ $0 }) {
            guard let point = lookup[day], point.tokens > 0 || point.costUsd > 0 else { continue }
            activeDays += 1
            totalTokens += point.tokens
            totalCostUsd += point.costUsd
            if let currentPeak = peakPoint {
                if rawValue(for: point) > rawValue(for: currentPeak) { peakPoint = point }
            } else {
                peakPoint = point
            }
        }

        // Compute month labels for the week column where each month begins.
        var lastMonthKey: String?
        var rawMonthLabels: [String?] = Array(repeating: nil, count: clampedWeeks)
        for weekIndex in 0..<clampedWeeks {
            let start = weekIndex * 7
            let weekDays = slotDays[start..<(start + 7)].compactMap { $0 }
            guard let firstDay = weekDays.first else { continue }
            // Prefer the day in this week that is the 1st of a month, else the week's first day for col 0.
            let anchor = weekDays.first { $0.hasSuffix("-01") } ?? (weekIndex == 0 ? firstDay : nil)
            if let anchor {
                let monthKey = String(anchor.prefix(7))
                if monthKey != lastMonthKey {
                    rawMonthLabels[weekIndex] = monthAbbreviation(for: anchor)
                    lastMonthKey = monthKey
                }
            }
        }
        // Avoid overlapping labels on columns 0 and 1 if a new month starts in week 1.
        if rawMonthLabels.count > 1, rawMonthLabels[0] != nil, rawMonthLabels[1] != nil {
            rawMonthLabels[0] = nil
        }

        var weeks: [StatsHeatmapWeek] = []
        weeks.reserveCapacity(clampedWeeks)
        for weekIndex in 0..<clampedWeeks {
            let start = weekIndex * 7
            var cells: [StatsHeatmapCell] = []
            cells.reserveCapacity(7)
            for row in 0..<7 {
                let day = slotDays[start + row]
                if let day, let point = lookup[day] {
                    let value = rawValue(for: point)
                    let intensity = intensityLevel(for: value, thresholds: thresholds)
                    let providers = point.byProvider
                        .map { StatsHeatmapProviderShare(provider: $0.key, tokens: $0.value.tokens, costUsd: $0.value.costUsd) }
                        .sorted { lhs, rhs in
                            let lv = metric == .tokens ? Double(lhs.tokens) : lhs.costUsd
                            let rv = metric == .tokens ? Double(rhs.tokens) : rhs.costUsd
                            if lv != rv { return lv > rv }
                            return lhs.provider.displayName < rhs.provider.displayName
                        }
                    cells.append(StatsHeatmapCell(
                        day: day,
                        weekday: row,
                        tokens: point.tokens,
                        costUsd: point.costUsd,
                        intensity: intensity,
                        providers: providers
                    ))
                } else {
                    cells.append(StatsHeatmapCell(
                        day: day,
                        weekday: row,
                        tokens: 0,
                        costUsd: 0,
                        intensity: 0,
                        providers: []
                    ))
                }
            }
            weeks.append(StatsHeatmapWeek(index: weekIndex, monthLabel: rawMonthLabels[weekIndex], cells: cells))
        }

        let avgTokens = activeDays > 0 ? Int((Double(totalTokens) / Double(activeDays)).rounded()) : 0
        let avgCost = activeDays > 0 ? totalCostUsd / Double(activeDays) : 0
        let peakDay = peakPoint.map { StatsPeakDay(day: $0.day, tokens: $0.tokens, costUsd: $0.costUsd) }

        return StatsHeatmapGrid(
            weeks: weeks,
            metric: metric,
            activeDays: activeDays,
            totalDays: activeSlots,
            totalTokens: totalTokens,
            totalCostUsd: totalCostUsd,
            averageTokensPerActiveDay: avgTokens,
            averageCostPerActiveDay: avgCost,
            peakDay: peakDay
        )
    }

    /// Computes three quantile cutoffs (25%, 55%, 82%) so one extreme spike day does not flatten
    /// every normal active day down to level 1.
    private static func quartileThresholds(for sortedPositive: [Double]) -> (Double, Double, Double) {
        guard !sortedPositive.isEmpty else { return (0, 0, 0) }
        func quantile(_ p: Double) -> Double {
            let idx = min(sortedPositive.count - 1, max(0, Int((Double(sortedPositive.count - 1) * p).rounded())))
            return sortedPositive[idx]
        }
        return (quantile(0.25), quantile(0.55), quantile(0.82))
    }

    private static func intensityLevel(for value: Double, thresholds: (Double, Double, Double)) -> Int {
        guard value > 0 else { return 0 }
        if value >= thresholds.2 && thresholds.2 > 0 { return 4 }
        if value >= thresholds.1 && thresholds.1 > 0 { return 3 }
        if value >= thresholds.0 && thresholds.0 > 0 { return 2 }
        return 1
    }

    private static let monthAbbreviations: [String] = {
        let style = Date.FormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!).month(.abbreviated)
        return (1...12).map { month in
            let dayIdx = SlopUsageISO8601.daysFromCivil(year: 2026, month: month, day: 1)
            return Date(timeIntervalSince1970: Double(dayIdx * 86_400 + 43_200)).formatted(style)
        }
    }()

    private static func monthAbbreviation(for day: String) -> String? {
        if let (_, month, _) = StatsCalendar.parseDayComponents(day), (1...12).contains(month) {
            return monthAbbreviations[month - 1]
        }
        guard let date = StatsCalendar.parseDay(day) else { return nil }
        return date.formatted(Date.FormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!).month(.abbreviated))
    }
}
