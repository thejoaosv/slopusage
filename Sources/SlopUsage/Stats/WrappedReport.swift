import Foundation

/// A calendar year of usage over all the user's machines, as Wrapped tells it. A part is nil or empty
/// when the year has too little for its slide.
struct WrappedReport: Sendable {
    struct Usage: Sendable {
        let name: String
        let os: String
        let records: [StatsRecord]
    }

    /// The providers' tokens in one month, week or day.
    struct Bar: Sendable, Identifiable {
        let start: String
        var tokens: [StatsProvider: Int] = [:]

        var id: String { start }
        var total: Int { tokens.values.reduce(0, +) }
    }

    enum Unit: Sendable { case month, week, day }

    /// A model and the days it did more than any other.
    struct ModelDays: Sendable, Identifiable {
        let name: String
        let provider: StatsProvider
        let days: Set<String>

        var id: String { name }
    }

    struct MachineShare: Sendable, Identifiable {
        let name: String
        let os: String
        let share: Double
        var id: String { name }
    }

    enum Title: CaseIterable, Sendable {
        case nightShift, earlyBird, weekendWarrior, streakKeeper, sprinter, freeAgent, regular
    }

    let year: Int
    let stats: StatsSnapshot
    let unit: Unit
    let bars: [Bar]
    /// Most days first.
    let models: [ModelDays]
    /// Each hour's share of the year's requests. Empty when no log says when they happened.
    let hours: [Double]
    /// Largest first. Empty with a single machine.
    let machines: [MachineShare]
    let title: Title

    /// The year to look back on: this one in December, the last one in January. Nil the rest of the time.
    static func year(at now: Date, calendar: Calendar = .current) -> Int? {
        let parts = calendar.dateComponents([.year, .month], from: now)
        guard let year = parts.year else { return nil }
        return switch parts.month {
        case 12: year
        case 1: year - 1
        default: nil
        }
    }

    static func hasEnough(_ daily: [StatsDailyPoint], in year: Int) -> Bool {
        daily.count { $0.day.hasPrefix("\(year)-") && $0.tokens > 0 } >= 3
    }

    var firstDay: String { stats.allTimeDaily.first?.day ?? "\(year)-01-01" }
    var lastDay: String { stats.allTimeDaily.last?.day ?? "\(year)-12-31" }
    /// A single day in front doesn't make a main model.
    var mainModel: ModelDays? { models.first { $0.days.count > 1 } }
    var busiestHour: Int? { hours.indices.max { hours[$0] < hours[$1] } }

    /// The longest stretch of hours that hardly see any work, as its first hour and the hour it ends.
    var quietHours: (start: Int, end: Int)? {
        guard hours.count == 24, hours.contains(where: { $0 < 0.01 }) else { return nil }
        var best = (start: 0, length: 0)
        for start in 0..<24 {
            let length = (0..<24).prefix { hours[(start + $0) % 24] < 0.01 }.count
            if length > best.length { best = (start, length) }
        }
        return best.length >= 3 ? (best.start, (best.start + best.length) % 24) : nil
    }

    /// Nil when the year has nothing to tell. `usages` starts with this Mac.
    static func make(
        year: Int, usages: [Usage], apiHistory: [PersistedAPIDay], rates: ModelRateTable, now: Date, calendar: Calendar = .current
    ) -> WrappedReport? {
        guard let start = calendar.date(from: DateComponents(year: year)),
              let end = calendar.date(from: DateComponents(year: year + 1)) else { return nil }
        let span = Int64(start.timeIntervalSince1970 * 1_000)..<Int64(end.timeIntervalSince1970 * 1_000)
        let history = apiHistory.filter { $0.day.hasPrefix("\(year)-") }

        // A chat that is on two machines counts for the first.
        var seen = Set<String>()
        let own = usages.map { usage in
            StatsAggregator.deduplicate(usage.records.filter { span.contains($0.timestampMs) })
                .filter { $0.dedupeKey.map { seen.insert($0).inserted } ?? true }
        }
        let records = own.flatMap(\.self)
        let stats = StatsAggregator.aggregate(
            localRecords: records, apiHistory: history, sources: [], rates: rates, range: .allTime,
            now: min(now, end.addingTimeInterval(-1)), calendar: calendar
        )
        guard hasEnough(stats.allTimeDaily, in: year) else { return nil }

        let (unit, bars) = bars(of: stats.allTimeDaily)
        let hours = hours(of: records, calendar: calendar)
        let byMachine = zip(usages, own).map { ($0, $1.reduce(0) { $0 + $1.tokens.total }) }.filter { $0.1 > 0 }
        let machineTotal = Double(byMachine.reduce(0) { $0 + $1.1 })
        return WrappedReport(
            year: year, stats: stats, unit: unit, bars: bars,
            models: modelDays(records: records, history: history, calendar: calendar),
            hours: hours,
            machines: byMachine.count < 2 ? [] : byMachine
                .map { MachineShare(name: $0.0.name, os: $0.0.os, share: Double($0.1) / machineTotal) }
                .sorted { $0.share > $1.share },
            title: title(stats: stats, hours: hours)
        )
    }

    /// Short histories use weeks or days, so there is always more than a bar or two.
    private static func bars(of daily: [StatsDailyPoint]) -> (Unit, [Bar]) {
        guard let first = daily.first?.day, let last = daily.last?.day,
              let length = StatsCalendar.daysBetween(first, and: last) else { return (.month, []) }
        let unit: Unit = length >= 100 ? .month : length >= 21 ? .week : .day
        func start(of day: String) -> String {
            switch unit {
            case .month: return day.prefix(7) + "-01"
            case .week: return StatsCalendar.mondayBasedWeekday(for: day).flatMap { StatsCalendar.addDays(-$0, to: day) } ?? day
            case .day: return day
            }
        }
        // Every period in between gets a bar, also one without usage.
        var bars: [Bar] = []
        for offset in 0...length {
            let period = start(of: StatsCalendar.addDays(offset, to: first) ?? first)
            if bars.last?.start != period { bars.append(Bar(start: period)) }
        }
        let index = Dictionary(uniqueKeysWithValues: bars.enumerated().map { ($1.start, $0) })
        for point in daily {
            guard let bar = index[start(of: point.day)] else { continue }
            for (provider, part) in point.byProvider { bars[bar].tokens[provider, default: 0] += part.tokens }
        }
        return (unit, bars)
    }

    private static func modelDays(records: [StatsRecord], history: [PersistedAPIDay], calendar: Calendar) -> [ModelDays] {
        var byDay: [String: [String: Int]] = [:]
        var providers: [String: [StatsProvider: Int]] = [:]
        func add(_ model: String, _ provider: StatsProvider, _ tokens: Int, on day: String) {
            let name = modelName(model)
            byDay[day, default: [:]][name, default: 0] += tokens
            providers[name, default: [:]][provider, default: 0] += tokens
        }
        var logged = Set<String>()
        for record in records {
            let day = StatsCalendar.dayString(fromTimestampMs: record.timestampMs, calendar: calendar)
            logged.insert(record.provider.rawValue + day)
            add(record.model, record.provider, record.tokens.total, on: day)
        }
        // As in the aggregator, the logs win where both have the day.
        for entry in history where !logged.contains(entry.provider.rawValue + entry.day) {
            for (model, metric) in entry.byModel { add(model, entry.provider, metric.tokens.total, on: entry.day) }
        }
        var days: [String: Set<String>] = [:]
        for (day, models) in byDay {
            guard let top = models.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), top.value > 0 else { continue }
            days[top.key, default: []].insert(day)
        }
        return days.map { name, days in
            ModelDays(name: name, provider: providers[name]!.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }!.key, days: days)
        }
        .sorted { ($1.days.count, $0.name) < ($0.days.count, $1.name) }
    }

    private static func hours(of records: [StatsRecord], calendar: Calendar) -> [Double] {
        var calls = [Int](repeating: 0, count: 24)
        for record in records {
            calls[calendar.component(.hour, from: Date(timeIntervalSince1970: Double(record.timestampMs) / 1_000))] += record.modelCalls
        }
        let total = calls.reduce(0, +)
        return total > 0 ? calls.map { Double($0) / Double(total) } : []
    }

    /// The first habit that stands out, most telling first.
    private static func title(stats: StatsSnapshot, hours: [Double]) -> Title {
        if !hours.isEmpty {
            if nightShare(hours) >= 0.3 { return .nightShift }
            if hours[5..<9].reduce(0, +) >= 0.25 { return .earlyBird }
        }
        // Weekends are 29% of the days.
        if weekendShare(stats) >= 0.35 { return .weekendWarrior }
        if stats.streak.longest >= 30 { return .streakKeeper }
        if peakShare(stats) >= 0.1 { return .sprinter }
        if stats.providersByTokens.count(where: { $0.tokenShare >= 0.05 }) >= 3 { return .freeAgent }
        return .regular
    }

    /// From 22:00 to 4:00, a quarter of the day.
    static func nightShare(_ hours: [Double]) -> Double { (hours[22...] + hours[..<4]).reduce(0, +) }

    static func weekendShare(_ stats: StatsSnapshot) -> Double {
        let weekend = stats.allTimeDaily.filter { (StatsCalendar.mondayBasedWeekday(for: $0.day) ?? 0) >= 5 }.reduce(0) { $0 + $1.tokens }
        return stats.tokens.total > 0 ? Double(weekend) / Double(stats.tokens.total) : 0
    }

    static func peakShare(_ stats: StatsSnapshot) -> Double {
        stats.tokens.total > 0 ? Double(stats.peakTokenDay?.tokens ?? 0) / Double(stats.tokens.total) : 0
    }

    /// "claude-opus-5-6" as "Opus 5.6", "gpt-6.2-sol" as "GPT-6.2 Sol".
    static func modelName(_ raw: String) -> String {
        var words: [String] = []
        for part in StatsFormat.shortModelName(raw).split(whereSeparator: { "-_ ".contains($0) }).map(String.init) {
            if let last = words.last, part.allSatisfy(\.isNumber), last.last?.isNumber == true, part.count < 3, !last.contains(".") {
                words[words.count - 1] = last + "." + part
            } else {
                words.append(part.prefix(1).uppercased() + part.dropFirst())
            }
        }
        if words.count > 1, words[0] == "Claude" { words.removeFirst() }
        if words.count > 1, words[0] == "Gpt" { words.replaceSubrange(0...1, with: ["GPT-" + words[1]]) }
        return words.joined(separator: " ")
    }
}
