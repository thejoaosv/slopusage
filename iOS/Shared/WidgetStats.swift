import Foundation

/// What the app leaves for its stats widget, which has no time to add up every machine's usage itself.
struct WidgetStats: Codable {
    var daily: [StatsDailyPoint]

    private static let fileURL = PhoneStorage.folder.appending(path: "widget-stats.json")

    static func load() -> WidgetStats? {
        (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(WidgetStats.self, from: $0) }
    }

    func save() {
        do {
            try JSONEncoder().encode(self).write(to: Self.fileURL, options: .atomic)
        } catch {
            AppLog.warn(.cache, "saving the widget's stats failed: \(error.logDescription)")
        }
    }

    /// Counted at `date`, since a widget outlives the day it was made on.
    func streak(at date: Date) -> StatsStreak {
        StatsAggregator.computeStreaks(
            activeDays: daily.filter { $0.tokens > 0 || $0.costUsd > 0 }.map(\.day).sorted(), today: StatsCalendar.dayString(from: date)
        )
    }

    func total(_ range: StatsTimeRange, at date: Date) -> (tokens: Int, costUsd: Double) {
        let today = StatsCalendar.dayString(from: date)
        let first = range.dayCount.flatMap { StatsCalendar.addDays(1 - $0, to: today) } ?? ""
        return daily.filter { $0.day >= first && $0.day <= today }.reduce(into: (0, 0)) { $0.0 += $1.tokens; $0.1 += $1.costUsd }
    }
}
