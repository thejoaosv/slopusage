import Foundation

enum StatsCalendar {
    /// Formats a `Date` as `YYYY-MM-DD` in the given calendar's time zone.
    static func dayString(from date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func dayString(fromTimestampMs timestampMs: Int64, calendar: Calendar = .current) -> String {
        dayString(from: Date(timeIntervalSince1970: Double(timestampMs) / 1000.0), calendar: calendar)
    }

    /// Parses a `YYYY-MM-DD` string into a UTC noon Date for DST-free day arithmetic.
    static func parseDay(_ day: String) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let dayNum = Int(parts[2])
        else { return nil }
        var comps = DateComponents()
        comps.calendar = utcCalendar
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = year
        comps.month = month
        comps.day = dayNum
        comps.hour = 12
        return comps.date
    }

    static func addDays(_ offset: Int, to day: String) -> String? {
        guard let date = parseDay(day),
              let shifted = utcCalendar.date(byAdding: .day, value: offset, to: date)
        else { return nil }
        return dayString(from: shifted, calendar: utcCalendar)
    }

    static func daysBetween(_ startDay: String, and endDay: String) -> Int? {
        guard let start = parseDay(startDay), let end = parseDay(endDay) else { return nil }
        return Int((end.timeIntervalSince(start) / 86_400.0).rounded())
    }

    static func shortDateLabel(_ day: String) -> String {
        guard let date = parseDay(day) else { return day }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(secondsFromGMT: 0)!))
    }

    static func compactDateLabel(_ day: String, includeYear: Bool = false) -> String {
        guard let date = parseDay(day) else { return day }
        var format = Date.FormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!).month(.abbreviated).day()
        if includeYear { format = format.year() }
        return date.formatted(format)
    }

    /// Returns weekday index where Monday = 0, Sunday = 6.
    static func mondayBasedWeekday(for day: String) -> Int? {
        guard let date = parseDay(day) else { return nil }
        // Calendar weekday: Sunday = 1, Monday = 2 ... Saturday = 7.
        let weekday = utcCalendar.component(.weekday, from: date)
        return (weekday + 5) % 7
    }

    private static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()
}

/// Pure, deterministic aggregation engine inspired by t3code's `usageAggregation.ts` & `usageMerge.ts`.
enum StatsAggregator {
    /// Merges duplicate keyed records (e.g. Claude streaming chunks / forked transcripts) by taking
    /// the maximum of each token channel and reported cost; for Grok keeps the smallest copy.
    static func deduplicate(_ records: [StatsRecord]) -> [StatsRecord] {
        var unkeyed: [StatsRecord] = []
        var keyedOrder: [String] = []
        var keyedMap: [String: StatsRecord] = [:]

        for record in records {
            guard let key = record.dedupeKey else {
                unkeyed.append(record)
                continue
            }
            if let existing = keyedMap[key] {
                keyedMap[key] = record.provider == .grok
                    ? mergeSmallest(existing, record)
                    : mergeLargest(existing, record)
            } else {
                keyedOrder.append(key)
                keyedMap[key] = record
            }
        }

        var result = unkeyed
        result.reserveCapacity(unkeyed.count + keyedOrder.count)
        for key in keyedOrder {
            if let merged = keyedMap[key] { result.append(merged) }
        }
        return result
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

        var longest = 1
        var longestStart = unique[0]
        var longestEnd = unique[0]

        var runLength = 1
        var runStart = unique[0]

        for index in 1..<unique.count {
            let prev = unique[index - 1]
            let curr = unique[index]
            if StatsCalendar.daysBetween(prev, and: curr) == 1 {
                runLength += 1
            } else {
                if runLength > longest {
                    longest = runLength
                    longestStart = runStart
                    longestEnd = prev
                }
                runLength = 1
                runStart = curr
            }
        }
        if runLength > longest {
            longest = runLength
            longestStart = runStart
            longestEnd = unique[unique.count - 1]
        }

        // Current streak: walk backwards from today (or yesterday if today has no activity yet).
        let daySet = Set(unique)
        let activeToday = daySet.contains(today)
        let yesterday = StatsCalendar.addDays(-1, to: today)
        var current = 0
        var cursor: String? = activeToday ? today : (yesterday.flatMap { daySet.contains($0) ? $0 : nil })
        while let day = cursor, daySet.contains(day) {
            current += 1
            cursor = StatsCalendar.addDays(-1, to: day)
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
        let today = StatsCalendar.dayString(from: now, calendar: calendar)
        let sinceDay: String? = range.dayCount.flatMap { count in
            StatsCalendar.addDays(-(count - 1), to: today)
        }

        let dedupedLocal = deduplicate(localRecords)

        // Track `(provider, day)` pairs covered by local logs so API history for the same provider & day
        // (e.g. Codex web counts vs local `~/.codex` transcripts) is never double-counted.
        var localProviderDays = Set<String>()
        var allBuckets: [StatsDayBucket] = []

        struct BucketKey: Hashable {
            let day: String
            let provider: StatsProvider
            let model: String
        }
        struct MutableBucket {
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

        var bucketMap: [BucketKey: MutableBucket] = [:]
        var distinctSessionsByProvider: [StatsProvider: Set<String>] = [:]
        var allRangeSessions = Set<String>()

        func inSelectedRange(_ day: String) -> Bool {
            guard let sinceDay else { return true }
            return day >= sinceDay && day <= today
        }

        for record in dedupedLocal {
            let day = StatsCalendar.dayString(fromTimestampMs: record.timestampMs, calendar: calendar)
            localProviderDays.insert("\(record.provider.rawValue)|\(day)")

            let priced = rates.price(record)
            let key = BucketKey(day: day, provider: record.provider, model: record.model)
            var bucket = bucketMap[key] ?? MutableBucket()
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
                if inSelectedRange(day) {
                    distinctSessionsByProvider[record.provider, default: []].insert(record.sessionId)
                    allRangeSessions.insert("\(record.provider.rawValue):\(record.sessionId)")
                }
            }
            bucketMap[key] = bucket
        }

        // Supplement with persisted provider API histories for any `(provider, day)` absent from local logs.
        var apiSourceRecordCounts: [StatsProvider: Int] = [:]
        for entry in apiHistory {
            guard !localProviderDays.contains("\(entry.provider.rawValue)|\(entry.day)") else { continue }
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
                    let priced = rates.price(fakeRecord)
                    let key = BucketKey(day: entry.day, provider: entry.provider, model: model)
                    var bucket = bucketMap[key] ?? MutableBucket()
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
                    bucketMap[key] = bucket
                    apiSourceRecordCounts[entry.provider, default: 0] += 1
                }
            } else if !entry.totals.isEmpty {
                let modelName = entry.provider.displayName
                let spend = entry.totals.spendUsd ?? 0
                let hasCost = entry.totals.spendUsd != nil
                let key = BucketKey(day: entry.day, provider: entry.provider, model: modelName)
                var bucket = bucketMap[key] ?? MutableBucket()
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
                bucketMap[key] = bucket
                apiSourceRecordCounts[entry.provider, default: 0] += 1
            }
        }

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

        // Build all-time daily series and streaks (streaks are ALWAYS all-time).
        let allTimeDaily = buildDailyPoints(from: allBuckets)
        let activeAllTimeDays = allTimeDaily.filter { $0.tokens > 0 || $0.costUsd > 0 }.map(\.day)
        let streak = computeStreaks(activeDays: activeAllTimeDays, today: today)

        // Filter buckets to the chosen range for headline totals, peak day, top models, top providers.
        let rangedBuckets = allBuckets.filter { inSelectedRange($0.day) }
        let rangedDaily = buildDailyPoints(from: rangedBuckets)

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

        var combinedSources = sources.filter { $0.records > 0 }
        for (provider, count) in apiSourceRecordCounts where count > 0 {
            combinedSources.append(StatsSourceReport(provider: provider, origin: .apiHistory, scannedFiles: 0, records: count))
        }
        combinedSources.sort { lhs, rhs in
            lhs.records != rhs.records ? lhs.records > rhs.records : lhs.provider.displayName < rhs.provider.displayName
        }

        return StatsSnapshot(
            computedAt: now,
            range: range,
            streak: streak,
            tokens: totalTokens,
            totalCostUsd: totalCostUsd,
            cacheSavingsUsd: cacheSavingsUsd,
            unpricedTokens: unpricedTokens,
            totalRecords: totalRecords,
            totalSessions: allRangeSessions.count,
            activeDaysInRange: rangedDaily.filter { $0.tokens > 0 || $0.costUsd > 0 }.count,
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
            allTimeDaily: allTimeDaily,
            sources: combinedSources,
            pricingSource: rates.source
        )
    }

    private static func buildDailyPoints(from buckets: [StatsDayBucket]) -> [StatsDailyPoint] {
        struct DayAccum {
            var tokens: Int = 0
            var costUsd: Double = 0
            var byProvider: [StatsProvider: (tokens: Int, costUsd: Double)] = [:]
        }
        var dayMap: [String: DayAccum] = [:]
        for bucket in buckets {
            var day = dayMap[bucket.day] ?? DayAccum()
            day.tokens += bucket.tokens.total
            day.costUsd += bucket.costUsd
            let prev = day.byProvider[bucket.provider] ?? (0, 0)
            day.byProvider[bucket.provider] = (prev.tokens + bucket.tokens.total, prev.costUsd + bucket.costUsd)
            dayMap[bucket.day] = day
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
