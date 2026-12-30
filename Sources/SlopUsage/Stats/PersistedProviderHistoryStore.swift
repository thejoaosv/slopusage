import Foundation

/// Persists daily `UsageHistory` observations from SlopUsage's provider APIs (Cursor, OpenRouter,
/// Capy, Ollama, Codex) so historical days older than a provider's 30-day window accumulate over time.
struct PersistedAPIHistoryFile: Codable, Sendable {
    static let currentVersion = 1
    var version: Int = Self.currentVersion
    /// Keyed by `"\(accountID)|\(day)"`.
    var entries: [String: PersistedAPIDay] = [:]
}

actor PersistedProviderHistoryStore {
    private let fileURL: URL
    private var state: PersistedAPIHistoryFile
    private var loaded = false

    init(fileURL: URL = StatsStoragePaths.apiHistoryURL()) {
        self.fileURL = fileURL
        self.state = PersistedAPIHistoryFile()
    }

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(PersistedAPIHistoryFile.self, from: data),
           decoded.version == PersistedAPIHistoryFile.currentVersion {
            state = decoded
        }
    }

    /// Merges all non-empty days from `history` into disk storage.
    func record(providerKind: ProviderKind, accountID: String, history: UsageHistory) {
        guard let provider = StatsProvider(providerKind: providerKind) else { return }
        ensureLoaded()

        var changed = false
        for (date, usageDay) in history.days {
            let dayString = StatsCalendar.dayString(from: date, calendar: history.calendar)
            let totals = Self.convertMetric(usageDay.totals)
            var byModel: [String: PersistedAPIMetric] = [:]
            if let models = usageDay.byModel {
                for (name, modelTotals) in models {
                    let metric = Self.convertMetric(modelTotals)
                    if !metric.isEmpty { byModel[name] = metric }
                }
            }
            guard !totals.isEmpty || !byModel.isEmpty else { continue }
            let key = "\(accountID)|\(dayString)"
            let entry = PersistedAPIDay(
                day: dayString,
                provider: provider,
                accountID: accountID,
                totals: totals,
                byModel: byModel
            )
            if state.entries[key] != entry {
                state.entries[key] = entry
                changed = true
            }
        }

        if changed { save() }
    }

    /// Takes over what the main machine recorded.
    func record(_ days: [PersistedAPIDay]) {
        ensureLoaded()
        let new = days.filter { state.entries["\($0.accountID)|\($0.day)"] != $0 }
        for day in new { state.entries["\(day.accountID)|\(day.day)"] = day }
        if !new.isEmpty { save() }
    }

    func allEntries() -> [PersistedAPIDay] {
        ensureLoaded()
        return Array(state.entries.values)
    }

    func clear() {
        loaded = true
        state = PersistedAPIHistoryFile()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func save() {
        do {
            try StatsStoragePaths.ensureParentDirectory(for: fileURL)
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            AppLog.warn(.cache, "stats api history save failed: \(error.logDescription)")
        }
    }

    static func convertMetric(_ totals: UsageTotals) -> PersistedAPIMetric {
        let totalReported = Int((totals[.tokens] ?? 0).rounded())
        let input = Int((totals[.inputTokens] ?? 0).rounded())
        let cacheRead = Int((totals[.cacheReadTokens] ?? 0).rounded())
        let cacheWrite = Int((totals[.cacheWriteTokens] ?? 0).rounded())
        let output = Int((totals[.outputTokens] ?? 0).rounded())
        let reasoning = Int((totals[.reasoningTokens] ?? 0).rounded())

        let partsSum = input + cacheRead + cacheWrite + output
        let tokenCounts: TokenCounts
        if partsSum > 0 {
            let uncachedInput: Int
            if totalReported > 0 && partsSum > totalReported && input >= cacheRead + cacheWrite {
                // Some APIs include cached tokens inside inputTokens.
                uncachedInput = max(0, input - cacheRead - cacheWrite)
            } else {
                uncachedInput = input
            }
            tokenCounts = TokenCounts(
                uncachedInput: uncachedInput,
                cachedInput: cacheRead,
                cacheCreation: cacheWrite,
                output: output,
                reasoning: min(output, reasoning)
            )
        } else if totalReported > 0 {
            tokenCounts = TokenCounts(uncachedInput: totalReported, output: 0)
        } else {
            tokenCounts = .zero
        }

        let spend: Double? = {
            if let s = totals[.spend], s.isFinite, s >= 0 { return s }
            if let v = totals[.usageValue], v.isFinite, v >= 0 { return v }
            return nil
        }()
        let requests = Int((totals[.requests] ?? totals[.turns] ?? totals[.usageEvents] ?? 0).rounded())
        return PersistedAPIMetric(tokens: tokenCounts, spendUsd: spend, requests: max(0, requests))
    }
}

extension StatsProvider {
    /// Maps a SlopUsage account's `ProviderKind` to its `StatsProvider`, when applicable.
    init?(providerKind: ProviderKind) {
        switch providerKind {
        case .claude: self = .claude
        case .codex: self = .codex
        case .cursor: self = .cursor
        case .copilot: self = .copilot
        case .opencodeGo: self = .opencode
        case .antigravity: self = .antigravity
        case .muse: self = .muse
        case .grok: self = .grok
        case .openrouter: self = .openrouter
        case .capy: self = .capy
        case .ollama: self = .ollama
        case .amp, .devin, .vercel, .zai: return nil
        }
    }
}
