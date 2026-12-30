import Foundation

enum StatsCalendar {
    /// Formats `(year, month, day)` as `YYYY-MM-DD` without `String(format:)` / NSString overhead.
    @inline(__always)
    static func formatDay(year: Int, month: Int, day: Int) -> String {
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (
            UInt8(48 + (year / 1000) % 10),
            UInt8(48 + (year / 100) % 10),
            UInt8(48 + (year / 10) % 10),
            UInt8(48 + year % 10),
            0x2D,
            UInt8(48 + (month / 10) % 10),
            UInt8(48 + month % 10),
            0x2D,
            UInt8(48 + (day / 10) % 10),
            UInt8(48 + day % 10)
        )
        return withUnsafeBytes(of: &bytes) { raw in
            String(decoding: raw, as: UTF8.self)
        }
    }

    /// Formats a `Date` as `YYYY-MM-DD` in the given calendar's time zone.
    static func dayString(from date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return formatDay(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
    }

    static func dayString(fromTimestampMs timestampMs: Int64, calendar: Calendar = .current) -> String {
        if calendar.identifier == .gregorian, calendar.timeZone.secondsFromGMT() == 0,
           calendar.timeZone.nextDaylightSavingTimeTransition == nil {
            let days = floorDiv(timestampMs, 86_400_000)
            let (y, m, d) = SlopUsageISO8601.civilFromDays(days)
            return formatDay(year: y, month: m, day: d)
        }
        return dayString(from: Date(timeIntervalSince1970: Double(timestampMs) / 1000.0), calendar: calendar)
    }

    /// Parses a `YYYY-MM-DD` string directly into `(year, month, day)` with zero heap allocations.
    @inline(__always)
    static func parseDayComponents(_ day: String) -> (year: Int, month: Int, day: Int)? {
        let utf8 = day.utf8
        guard utf8.count == 10 else { return nil }
        var i = utf8.startIndex
        @inline(__always)
        func digit(_ idx: String.UTF8View.Index) -> Int? {
            let b = utf8[idx]
            guard b >= 0x30, b <= 0x39 else { return nil }
            return Int(b - 0x30)
        }
        @inline(__always)
        func read2(_ idx: inout String.UTF8View.Index) -> Int? {
            guard let a = digit(idx) else { return nil }
            utf8.formIndex(after: &idx)
            guard let b = digit(idx) else { return nil }
            utf8.formIndex(after: &idx)
            return a * 10 + b
        }
        guard let yHi = read2(&i), let yLo = read2(&i),
              utf8[i] == 0x2D else { return nil }
        utf8.formIndex(after: &i)
        guard let month = read2(&i), month >= 1, month <= 12,
              utf8[i] == 0x2D else { return nil }
        utf8.formIndex(after: &i)
        guard let dayNum = read2(&i), dayNum >= 1, dayNum <= SlopUsageISO8601.daysInMonth(year: yHi * 100 + yLo, month: month) else {
            return nil
        }
        return (yHi * 100 + yLo, month, dayNum)
    }

    @inline(__always)
    static func dayIndex(for day: String) -> Int64? {
        guard let (y, m, d) = parseDayComponents(day) else { return nil }
        return SlopUsageISO8601.daysFromCivil(year: y, month: m, day: d)
    }

    @inline(__always)
    static func dayString(forDayIndex index: Int64) -> String {
        let (y, m, d) = SlopUsageISO8601.civilFromDays(index)
        return formatDay(year: y, month: m, day: d)
    }

    /// Parses a `YYYY-MM-DD` string into a UTC noon Date for DST-free day arithmetic.
    static func parseDay(_ day: String) -> Date? {
        if let idx = dayIndex(for: day) {
            return Date(timeIntervalSince1970: Double(idx * 86_400 + 43_200))
        }
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let dayNum = Int(parts[2])
        else { return nil }
        var comps = DateComponents()
        comps.calendar = utcCalendar
        comps.timeZone = utcTimeZone
        comps.year = year
        comps.month = month
        comps.day = dayNum
        comps.hour = 12
        return comps.date
    }

    static func addDays(_ offset: Int, to day: String) -> String? {
        if let idx = dayIndex(for: day) {
            return dayString(forDayIndex: idx + Int64(offset))
        }
        guard let date = parseDay(day),
              let shifted = utcCalendar.date(byAdding: .day, value: offset, to: date)
        else { return nil }
        return dayString(from: shifted, calendar: utcCalendar)
    }

    static func daysBetween(_ startDay: String, and endDay: String) -> Int? {
        if let s = dayIndex(for: startDay), let e = dayIndex(for: endDay) {
            return Int(e - s)
        }
        guard let start = parseDay(startDay), let end = parseDay(endDay) else { return nil }
        return Int((end.timeIntervalSince(start) / 86_400.0).rounded())
    }

    static func shortDateLabel(_ day: String) -> String {
        guard let date = parseDay(day) else { return day }
        return date.formatted(shortDateStyle)
    }

    static func compactDateLabel(_ day: String, includeYear: Bool = false) -> String {
        guard let date = parseDay(day) else { return day }
        return date.formatted(includeYear ? compactWithYearStyle : compactNoYearStyle)
    }

    /// Returns weekday index where Monday = 0, Sunday = 6.
    static func mondayBasedWeekday(for day: String) -> Int? {
        if let idx = dayIndex(for: day) {
            // 1970-01-01 (idx 0) was Thursday -> Monday-based index 3.
            return Int(((idx + 3) % 7 + 7) % 7)
        }
        guard let date = parseDay(day) else { return nil }
        let weekday = utcCalendar.component(.weekday, from: date)
        return (weekday + 5) % 7
    }

    @inline(__always)
    fileprivate static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        let r = a % b
        return (r != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
    }

    private static let utcTimeZone = TimeZone(secondsFromGMT: 0)!
    private static let shortDateStyle = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: utcTimeZone)
    private static let compactNoYearStyle = Date.FormatStyle(timeZone: utcTimeZone).month(.abbreviated).day()
    private static let compactWithYearStyle = Date.FormatStyle(timeZone: utcTimeZone).month(.abbreviated).day().year()

    private static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utcTimeZone
        return cal
    }()
}

/// Pure, deterministic aggregation engine inspired by t3code's `usageAggregation.ts` & `usageMerge.ts`.
enum StatsAggregator {
    /// Pre-bucketed intermediate aggregation that is range-independent, allowing instantaneous
    /// switching between `All Time`, `30d`, `7d`, and `Today` without re-scanning or re-pricing records.
    struct Prepared: Sendable {
        let allBuckets: [StatsDayBucket]
        let allTimeDaily: [StatsDailyPoint]
        let streak: StatsStreak
        let combinedSources: [StatsSourceReport]
        let pricingSource: PricingTableSource
        let today: String
        let computedAt: Date
        /// Distinct `(provider, sessionId)` pairs per day for accurate range-filtered session counts.
        fileprivate let sessionsByDay: [String: [ProviderSessionKey]]
    }

    fileprivate struct ProviderDayKey: Hashable, Sendable {
        let provider: StatsProvider
        let day: String
    }

    fileprivate struct ProviderSessionKey: Hashable, Sendable {
        let provider: StatsProvider
        let sessionId: String
    }

    /// Merges duplicate keyed records (e.g. Claude streaming chunks / forked transcripts) by taking
    /// the maximum of each token channel and reported cost; for Grok keeps the smallest copy.
    static func deduplicate(_ records: [StatsRecord]) -> [StatsRecord] {
        var unkeyed: [StatsRecord] = []
        var keyed: [StatsRecord] = []
        var keyedIndex: [String: Int] = [:]
        keyed.reserveCapacity(records.count / 2)
        keyedIndex.reserveCapacity(records.count / 2)

        for record in records {
            guard let key = record.dedupeKey else {
                unkeyed.append(record)
                continue
            }
            if let idx = keyedIndex[key] {
                keyed[idx] = record.provider == .grok
                    ? mergeSmallest(keyed[idx], record)
                    : mergeLargest(keyed[idx], record)
            } else {
                keyedIndex[key] = keyed.count
                keyed.append(record)
            }
        }

        if unkeyed.isEmpty { return keyed }
        unkeyed.reserveCapacity(unkeyed.count + keyed.count)
        unkeyed.append(contentsOf: keyed)
        return unkeyed
    }

    private static func mergeLargest(_ a: StatsRecord, _ b: StatsRecord) -> StatsRecord {
        let reportedCost: Double? = switch (a.reportedCostUsd, b.reportedCostUsd) {
        case (let x?, let y?): max(x, y)
        case (let x?, nil): x
        case (nil, let y?): y
        case (nil, nil): nil
        }
        return StatsRecord(
            provider: a.provider,
            timestampMs: a.timestampMs,
            model: a.model,
            rateModel: a.rateModel ?? b.rateModel,
            sessionId: a.sessionId.isEmpty ? b.sessionId : a.sessionId,
            tokens: a.tokens.elementwiseMax(b.tokens),
            cacheCreation1hTokens: max(a.cacheCreation1hTokens, b.cacheCreation1hTokens),
            reportedCostUsd: reportedCost,
            speed: a.speed,
            modelCalls: max(a.modelCalls, b.modelCalls),
            dedupeKey: a.dedupeKey,
            recordCount: a.recordCount.map { max($0, b.recordCount ?? 1) }
        )
    }

    private static func mergeSmallest(_ a: StatsRecord, _ b: StatsRecord) -> StatsRecord {
        let reportedCost: Double? = switch (a.reportedCostUsd, b.reportedCostUsd) {
        case (let x?, let y?): min(x, y)
        case (let x?, nil): x
        case (nil, let y?): y
        case (nil, nil): nil
        }
        return StatsRecord(
            provider: a.provider,
            timestampMs: a.timestampMs,
            model: a.model,
            rateModel: a.rateModel ?? b.rateModel,
            sessionId: a.sessionId.isEmpty ? b.sessionId : a.sessionId,
            tokens: TokenCounts(
                uncachedInput: min(a.tokens.uncachedInput, b.tokens.uncachedInput),
                cachedInput: min(a.tokens.cachedInput, b.tokens.cachedInput),
                cacheCreation: min(a.tokens.cacheCreation, b.tokens.cacheCreation),
                output: min(a.tokens.output, b.tokens.output),
                reasoning: min(a.tokens.reasoning, b.tokens.reasoning)
            ),
            cacheCreation1hTokens: min(a.cacheCreation1hTokens, b.cacheCreation1hTokens),
            reportedCostUsd: reportedCost,
            speed: a.speed,
            modelCalls: min(a.modelCalls, b.modelCalls),
            dedupeKey: a.dedupeKey
        )
    }

    /// Computes current streak, longest streak (with start/end dates), and total active days.
    /// A streak stays alive if the user was active today OR yesterday.
    static func computeStreaks(activeDays sortedDays: [String], today: String) -> StatsStreak {
        let unique = Array(Set(sortedDays)).sorted()
        guard !unique.isEmpty else { return .empty }

        let dayIndices: [Int64?] = unique.map { StatsCalendar.dayIndex(for: $0) }
        var longest = 1
        var longestStart = unique[0]
        var longestEnd = unique[0]

        var runLength = 1
        var runStart = unique[0]

        for index in 1..<unique.count {
            let isNextDay: Bool
            if let prevIdx = dayIndices[index - 1], let currIdx = dayIndices[index] {
                isNextDay = (currIdx - prevIdx) == 1
            } else {
                isNextDay = StatsCalendar.daysBetween(unique[index - 1], and: unique[index]) == 1
            }
            if isNextDay {
                runLength += 1
            } else {
                if runLength > longest {
                    longest = runLength
                    longestStart = runStart
                    longestEnd = unique[index - 1]
                }
                runLength = 1
                runStart = unique[index]
            }
        }
        if runLength > longest {
            longest = runLength
            longestStart = runStart
            longestEnd = unique[unique.count - 1]
        }

        // Current streak: walk backwards from today (or yesterday if today has no activity yet).
        var current = 0
        var activeToday = false
        if let todayIdx = StatsCalendar.dayIndex(for: today) {
            var indexSet = Set<Int64>()
            indexSet.reserveCapacity(unique.count)
            for idx in dayIndices {
                if let idx { indexSet.insert(idx) }
            }
            activeToday = indexSet.contains(todayIdx)
            var cursor: Int64? = activeToday ? todayIdx : (indexSet.contains(todayIdx - 1) ? (todayIdx - 1) : nil)
            while let dayIdx = cursor, indexSet.contains(dayIdx) {
                current += 1
                cursor = dayIdx - 1
            }
        } else {
            let daySet = Set(unique)
            activeToday = daySet.contains(today)
            let yesterday = StatsCalendar.addDays(-1, to: today)
            var cursor: String? = activeToday ? today : (yesterday.flatMap { daySet.contains($0) ? $0 : nil })
            while let day = cursor, daySet.contains(day) {
                current += 1
                cursor = StatsCalendar.addDays(-1, to: day)
            }
        }

        return StatsStreak(
            current: current,
            currentActiveToday: activeToday,
            longest: longest,
            longestStartDay: longestStart,
            longestEndDay: longestEnd,
            activeDays: unique.count,
            firstActiveDay: unique.first
        )
    }

    /// Pre-aggregates local records and API history once across all time so switching ranges is O(buckets).
    static func prepare(
        localRecords: [StatsRecord],
        apiHistory: [PersistedAPIDay],
        sources: [StatsSourceReport],
        rates: ModelRateTable,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Prepared {
        let today = StatsCalendar.dayString(from: now, calendar: calendar)
        let dedupedLocal = deduplicate(localRecords)

        struct BucketKey: Hashable {
            let day: String
            let provider: StatsProvider
            let model: String
        }
        final class MutableBucket {
            var tokens: TokenCounts = .zero
            var costUsd: Double = 0
            var cacheSavingsUsd: Double = 0
            var pricedTokens: Int = 0
            var unpricedTokens: Int = 0
            var records: Int = 0
            var unpricedRecords: Int = 0
            var providerReportedRecords: Int = 0
            var sessions = Set<String>()
        }

        var localProviderDays = Set<ProviderDayKey>()
        var bucketMap: [BucketKey: MutableBucket] = [:]
        bucketMap.reserveCapacity(min(dedupedLocal.count, 4096))
        var sessionsByDaySet: [String: Set<ProviderSessionKey>] = [:]

        // Memoize `dayString` lookups per timestamp bucket (UTC day or 15-min local slot).
        let isPureUTC = calendar.identifier == .gregorian
            && calendar.timeZone.secondsFromGMT() == 0
            && calendar.timeZone.nextDaylightSavingTimeTransition == nil
        let canUseQuarterHourCache = !isPureUTC && (calendar.timeZone.secondsFromGMT(for: now) % 900 == 0)
        var daySlotCache: [Int64: String] = [:]
        daySlotCache.reserveCapacity(512)

        @inline(__always)
        func resolveDay(for timestampMs: Int64) -> String {
            if isPureUTC {
                let dayIdx = StatsCalendar.floorDiv(timestampMs, 86_400_000)
                if let cached = daySlotCache[dayIdx] { return cached }
                let formatted = StatsCalendar.dayString(forDayIndex: dayIdx)
                daySlotCache[dayIdx] = formatted
                return formatted
            }
            if canUseQuarterHourCache {
                let slot15m = StatsCalendar.floorDiv(timestampMs, 900_000)
                if let cached = daySlotCache[slot15m] { return cached }
                let formatted = StatsCalendar.dayString(fromTimestampMs: timestampMs, calendar: calendar)
                daySlotCache[slot15m] = formatted
                return formatted
            }
            return StatsCalendar.dayString(fromTimestampMs: timestampMs, calendar: calendar)
        }

        // Memoize model rate lookups: tens of thousands of records typically share 10-30 distinct model names.
        var rateCache: [String: ModelRate?] = [:]
        rateCache.reserveCapacity(64)

        @inline(__always)
        func cachedLookup(_ model: String) -> ModelRate? {
            if let hit = rateCache[model] { return hit }
            let resolved = rates.lookup(model)
            rateCache[model] = resolved
            return resolved
        }

        @inline(__always)
        func priceRecord(_ record: StatsRecord) -> PricedUsage {
            let rate = record.rateModel.flatMap(cachedLookup) ?? cachedLookup(record.model)
            return rates.price(record, resolvedRate: rate)
        }

        for record in dedupedLocal {
            let day = resolveDay(for: record.timestampMs)
            localProviderDays.insert(ProviderDayKey(provider: record.provider, day: day))

            let priced = priceRecord(record)
            let key = BucketKey(day: day, provider: record.provider, model: record.model)
            let bucket: MutableBucket
            if let existing = bucketMap[key] {
                bucket = existing
            } else {
                let created = MutableBucket()
                bucketMap[key] = created
                bucket = created
            }
            bucket.tokens = bucket.tokens.adding(record.tokens)
            bucket.costUsd += priced.costUsd
            if let savings = priced.cacheSavingsUsd { bucket.cacheSavingsUsd += savings }
            let count = record.recordCount ?? 1
            if priced.costSource == .unpriced {
                bucket.unpricedRecords += count
                bucket.unpricedTokens += record.tokens.total
            } else {
                bucket.pricedTokens += record.tokens.total
            }
            if priced.costSource == .providerReported { bucket.providerReportedRecords += count }
            bucket.records += count
            if !record.sessionId.isEmpty {
                bucket.sessions.insert(record.sessionId)
                sessionsByDaySet[day, default: []].insert(
                    ProviderSessionKey(provider: record.provider, sessionId: record.sessionId)
                )
            }
        }

        // Supplement with persisted provider API histories for any `(provider, day)` absent from local logs.
        var apiSourceRecordCounts: [StatsProvider: Int] = [:]
        for entry in apiHistory {
            guard !localProviderDays.contains(ProviderDayKey(provider: entry.provider, day: entry.day)) else { continue }
            if !entry.byModel.isEmpty {
                for (model, metric) in entry.byModel {
                    guard !metric.isEmpty else { continue }
                    let fakeRecord = StatsRecord(
                        provider: entry.provider,
                        timestampMs: 0,
                        model: model,
                        tokens: metric.tokens,
                        reportedCostUsd: metric.spendUsd
                    )
                    let priced = priceRecord(fakeRecord)
                    let key = BucketKey(day: entry.day, provider: entry.provider, model: model)
                    let bucket: MutableBucket
                    if let existing = bucketMap[key] {
                        bucket = existing
                    } else {
                        let created = MutableBucket()
                        bucketMap[key] = created
                        bucket = created
                    }
                    bucket.tokens = bucket.tokens.adding(metric.tokens)
                    bucket.costUsd += priced.costUsd
                    if let savings = priced.cacheSavingsUsd { bucket.cacheSavingsUsd += savings }
                    if priced.costSource == .unpriced {
                        bucket.unpricedRecords += 1
                        bucket.unpricedTokens += metric.tokens.total
                    } else {
                        bucket.pricedTokens += metric.tokens.total
                    }
                    if priced.costSource == .providerReported { bucket.providerReportedRecords += 1 }
                    bucket.records += max(1, metric.requests)
                    apiSourceRecordCounts[entry.provider, default: 0] += 1
                }
            } else if !entry.totals.isEmpty {
                let modelName = entry.provider.displayName
                let spend = entry.totals.spendUsd ?? 0
                let hasCost = entry.totals.spendUsd != nil
                let key = BucketKey(day: entry.day, provider: entry.provider, model: modelName)
                let bucket: MutableBucket
                if let existing = bucketMap[key] {
                    bucket = existing
                } else {
                    let created = MutableBucket()
                    bucketMap[key] = created
                    bucket = created
                }
                bucket.tokens = bucket.tokens.adding(entry.totals.tokens)
                bucket.costUsd += spend
                if hasCost {
                    bucket.pricedTokens += entry.totals.tokens.total
                    bucket.providerReportedRecords += max(1, entry.totals.requests)
                } else {
                    bucket.unpricedRecords += max(1, entry.totals.requests)
                    bucket.unpricedTokens += entry.totals.tokens.total
                }
                bucket.records += max(1, entry.totals.requests)
                apiSourceRecordCounts[entry.provider, default: 0] += 1
            }
        }

        var allBuckets: [StatsDayBucket] = []
        allBuckets.reserveCapacity(bucketMap.count)
        for (key, value) in bucketMap {
            allBuckets.append(StatsDayBucket(
                day: key.day,
                provider: key.provider,
                model: key.model,
                tokens: value.tokens,
                costUsd: value.costUsd,
                cacheSavingsUsd: value.cacheSavingsUsd,
                pricedTokens: value.pricedTokens,
                unpricedTokens: value.unpricedTokens,
                records: value.records,
                unpricedRecords: value.unpricedRecords,
                providerReportedRecords: value.providerReportedRecords,
                sessions: value.sessions.count
            ))
        }

        let allTimeDaily = buildDailyPoints(from: allBuckets)
        let activeAllTimeDays = allTimeDaily.compactMap { ($0.tokens > 0 || $0.costUsd > 0) ? $0.day : nil }
        let streak = computeStreaks(activeDays: activeAllTimeDays, today: today)

        var combinedSources = sources.filter { $0.records > 0 }
        for (provider, count) in apiSourceRecordCounts where count > 0 {
            combinedSources.append(StatsSourceReport(provider: provider, origin: .apiHistory, scannedFiles: 0, records: count))
        }
        combinedSources.sort { lhs, rhs in
            lhs.records != rhs.records ? lhs.records > rhs.records : lhs.provider.displayName < rhs.provider.displayName
        }

        let sessionsByDay = sessionsByDaySet.mapValues { Array($0) }

        return Prepared(
            allBuckets: allBuckets,
            allTimeDaily: allTimeDaily,
            streak: streak,
            combinedSources: combinedSources,
            pricingSource: rates.source,
            today: today,
            computedAt: now,
            sessionsByDay: sessionsByDay
        )
    }

    /// Produces a `StatsSnapshot` for `range` from a `Prepared` aggregation in O(buckets) time.
    static func snapshot(from prepared: Prepared, range: StatsTimeRange) -> StatsSnapshot {
        let today = prepared.today
        let sinceDay: String? = range.dayCount.flatMap { count in
            StatsCalendar.addDays(-(count - 1), to: today)
        }
        @inline(__always)
        func inSelectedRange(_ day: String) -> Bool {
            guard let sinceDay else { return true }
            return day >= sinceDay && day <= today
        }

        let rangedBuckets = sinceDay == nil ? prepared.allBuckets : prepared.allBuckets.filter { inSelectedRange($0.day) }
        let rangedDaily = sinceDay == nil ? prepared.allTimeDaily : buildDailyPoints(from: rangedBuckets)

        var distinctSessionsByProvider: [StatsProvider: Set<String>] = [:]
        var allRangeSessions = Set<ProviderSessionKey>()
        for (day, keys) in prepared.sessionsByDay where inSelectedRange(day) {
            for key in keys {
                distinctSessionsByProvider[key.provider, default: []].insert(key.sessionId)
                allRangeSessions.insert(key)
            }
        }

        var totalTokens = TokenCounts.zero
        var totalCostUsd = 0.0
        var cacheSavingsUsd = 0.0
        var unpricedTokens = 0
        var totalRecords = 0

        struct ModelKey: Hashable {
            let provider: StatsProvider
            let model: String
        }
        struct ModelAccum {
            var tokens: TokenCounts = .zero
            var costUsd: Double = 0
            var records: Int = 0
            var unpricedRecords: Int = 0
            var unpricedTokens: Int = 0
        }
        struct ProviderAccum {
            var tokens: TokenCounts = .zero
            var costUsd: Double = 0
            var records: Int = 0
        }

        var modelMap: [ModelKey: ModelAccum] = [:]
        var providerMap: [StatsProvider: ProviderAccum] = [:]

        for bucket in rangedBuckets {
            totalTokens = totalTokens.adding(bucket.tokens)
            totalCostUsd += bucket.costUsd
            cacheSavingsUsd += bucket.cacheSavingsUsd
            unpricedTokens += bucket.unpricedTokens
            totalRecords += bucket.records

            let mKey = ModelKey(provider: bucket.provider, model: bucket.model)
            var m = modelMap[mKey] ?? ModelAccum()
            m.tokens = m.tokens.adding(bucket.tokens)
            m.costUsd += bucket.costUsd
            m.records += bucket.records
            m.unpricedRecords += bucket.unpricedRecords
            m.unpricedTokens += bucket.unpricedTokens
            modelMap[mKey] = m

            var p = providerMap[bucket.provider] ?? ProviderAccum()
            p.tokens = p.tokens.adding(bucket.tokens)
            p.costUsd += bucket.costUsd
            p.records += bucket.records
            providerMap[bucket.provider] = p
        }

        let models: [StatsModelSummary] = modelMap.map { key, acc in
            StatsModelSummary(
                model: key.model,
                provider: key.provider,
                tokens: acc.tokens,
                costUsd: acc.costUsd,
                costShare: totalCostUsd > 0 ? acc.costUsd / totalCostUsd : 0,
                tokenShare: totalTokens.total > 0 ? Double(acc.tokens.total) / Double(totalTokens.total) : 0,
                records: acc.records,
                unpricedRecords: acc.unpricedRecords,
                unpricedTokens: acc.unpricedTokens
            )
        }
        let modelsByCost = models.sorted { lhs, rhs in
            if lhs.costUsd != rhs.costUsd { return lhs.costUsd > rhs.costUsd }
            if lhs.tokens.total != rhs.tokens.total { return lhs.tokens.total > rhs.tokens.total }
            return lhs.model < rhs.model
        }
        let modelsByTokens = models.sorted { lhs, rhs in
            if lhs.tokens.total != rhs.tokens.total { return lhs.tokens.total > rhs.tokens.total }
            if lhs.costUsd != rhs.costUsd { return lhs.costUsd > rhs.costUsd }
            return lhs.model < rhs.model
        }

        let providers: [StatsProviderSummary] = providerMap.map { provider, acc in
            StatsProviderSummary(
                provider: provider,
                tokens: acc.tokens,
                costUsd: acc.costUsd,
                costShare: totalCostUsd > 0 ? acc.costUsd / totalCostUsd : 0,
                tokenShare: totalTokens.total > 0 ? Double(acc.tokens.total) / Double(totalTokens.total) : 0,
                records: acc.records,
                sessions: distinctSessionsByProvider[provider]?.count ?? 0
            )
        }
        let providersByCost = providers.sorted { lhs, rhs in
            if lhs.costUsd != rhs.costUsd { return lhs.costUsd > rhs.costUsd }
            if lhs.tokens.total != rhs.tokens.total { return lhs.tokens.total > rhs.tokens.total }
            return lhs.provider.displayName < rhs.provider.displayName
        }
        let providersByTokens = providers.sorted { lhs, rhs in
            if lhs.tokens.total != rhs.tokens.total { return lhs.tokens.total > rhs.tokens.total }
            if lhs.costUsd != rhs.costUsd { return lhs.costUsd > rhs.costUsd }
            return lhs.provider.displayName < rhs.provider.displayName
        }

        let peakTokenDay: StatsPeakDay? = rangedDaily
            .filter { $0.tokens > 0 }
            .max { lhs, rhs in
                lhs.tokens != rhs.tokens ? lhs.tokens < rhs.tokens : lhs.day < rhs.day
            }
            .map { StatsPeakDay(day: $0.day, tokens: $0.tokens, costUsd: $0.costUsd) }

        let peakSpendDay: StatsPeakDay? = rangedDaily
            .filter { $0.costUsd > 0 }
            .max { lhs, rhs in
                lhs.costUsd != rhs.costUsd ? lhs.costUsd < rhs.costUsd : lhs.day < rhs.day
            }
            .map { StatsPeakDay(day: $0.day, tokens: $0.tokens, costUsd: $0.costUsd) }

        return StatsSnapshot(
            computedAt: prepared.computedAt,
            range: range,
            streak: prepared.streak,
            tokens: totalTokens,
            totalCostUsd: totalCostUsd,
            cacheSavingsUsd: cacheSavingsUsd,
            unpricedTokens: unpricedTokens,
            totalRecords: totalRecords,
            totalSessions: allRangeSessions.count,
            activeDaysInRange: rangedDaily.count { $0.tokens > 0 || $0.costUsd > 0 },
            peakTokenDay: peakTokenDay,
            peakSpendDay: peakSpendDay,
            mostUsedModelByCost: modelsByCost.first,
            mostUsedModelByTokens: modelsByTokens.first,
            mostUsedProviderByCost: providersByCost.first,
            mostUsedProviderByTokens: providersByTokens.first,
            modelsByCost: modelsByCost,
            modelsByTokens: modelsByTokens,
            providersByCost: providersByCost,
            providersByTokens: providersByTokens,
            daily: rangedDaily,
            allTimeDaily: prepared.allTimeDaily,
            sources: prepared.combinedSources,
            pricingSource: prepared.pricingSource
        )
    }

    /// Aggregates local scanned records and persisted SlopUsage API histories into a full `StatsSnapshot`.
    static func aggregate(
        localRecords: [StatsRecord],
        apiHistory: [PersistedAPIDay],
        sources: [StatsSourceReport],
        rates: ModelRateTable,
        range: StatsTimeRange,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> StatsSnapshot {
        let prepared = prepare(
            localRecords: localRecords,
            apiHistory: apiHistory,
            sources: sources,
            rates: rates,
            now: now,
            calendar: calendar
        )
        return snapshot(from: prepared, range: range)
    }

    private static func buildDailyPoints(from buckets: [StatsDayBucket]) -> [StatsDailyPoint] {
        final class DayAccum {
            var tokens: Int = 0
            var costUsd: Double = 0
            var byProvider: [StatsProvider: (tokens: Int, costUsd: Double)] = [:]
        }
        var dayMap: [String: DayAccum] = [:]
        dayMap.reserveCapacity(min(buckets.count, 366))
        for bucket in buckets {
            let day: DayAccum
            if let existing = dayMap[bucket.day] {
                day = existing
            } else {
                let created = DayAccum()
                dayMap[bucket.day] = created
                day = created
            }
            day.tokens += bucket.tokens.total
            day.costUsd += bucket.costUsd
            let prev = day.byProvider[bucket.provider] ?? (0, 0)
            day.byProvider[bucket.provider] = (prev.tokens + bucket.tokens.total, prev.costUsd + bucket.costUsd)
        }
        return dayMap.keys.sorted().map { day in
            let acc = dayMap[day]!
            let contributions = acc.byProvider.mapValues {
                StatsProviderDayContribution(tokens: $0.tokens, costUsd: $0.costUsd)
            }
            return StatsDailyPoint(day: day, tokens: acc.tokens, costUsd: acc.costUsd, byProvider: contributions)
        }
    }
}
