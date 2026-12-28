import Foundation

/// A coding agent or AI provider represented in aggregated usage statistics.
enum StatsProvider: String, CaseIterable, Codable, Hashable, Sendable {
    case claude
    case codex
    case cursor
    case copilot
    case opencode
    case antigravity
    case pi
    case muse
    case grok
    case openrouter
    case capy
    case ollama

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .copilot: "Copilot"
        case .opencode: "OpenCode"
        case .antigravity: "Antigravity"
        case .pi: "Pi"
        case .muse: "Muse Code"
        case .grok: "Grok"
        case .openrouter: "OpenRouter"
        case .capy: "Capy"
        case .ollama: "Ollama"
        }
    }

    /// The bundled SVG icon name in `Resources/ProviderIcons`, or nil to fall back to an SF Symbol.
    var bundledIconID: String? {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .cursor: "cursor"
        case .copilot: "copilot"
        case .opencode: "opencode"
        case .antigravity: "antigravity"
        case .pi: nil
        case .muse: "muse"
        case .grok: "grok"
        case .openrouter: "openrouter"
        case .capy: "capy"
        case .ollama: "ollama"
        }
    }

    /// Maps an OpenUsage account's `ProviderKind` to its `StatsProvider`, when applicable.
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

/// Token counts for one request, day, or aggregated window.
/// `reasoning` is reported inside `output` (matching t3code and provider APIs) so it is never added twice.
struct TokenCounts: Codable, Hashable, Sendable {
    var uncachedInput: Int
    var cachedInput: Int
    var cacheCreation: Int
    var output: Int
    var reasoning: Int

    static let zero = TokenCounts(uncachedInput: 0, cachedInput: 0, cacheCreation: 0, output: 0, reasoning: 0)

    init(
        uncachedInput: Int = 0,
        cachedInput: Int = 0,
        cacheCreation: Int = 0,
        output: Int = 0,
        reasoning: Int = 0
    ) {
        self.uncachedInput = max(0, uncachedInput)
        self.cachedInput = max(0, cachedInput)
        self.cacheCreation = max(0, cacheCreation)
        self.output = max(0, output)
        self.reasoning = min(max(0, output), max(0, reasoning))
    }

    var totalInput: Int { uncachedInput + cachedInput + cacheCreation }

    /// Total billed tokens. Reasoning is a subset of output and is not counted twice.
    var total: Int { uncachedInput + cachedInput + cacheCreation + output }

    var nonReasoningOutput: Int { max(0, output - reasoning) }

    /// Fraction of input tokens served from prompt cache, or nil when there was no input.
    var cacheHitRate: Double? {
        guard totalInput > 0 else { return nil }
        return Double(cachedInput) / Double(totalInput)
    }

    func adding(_ other: TokenCounts) -> TokenCounts {
        TokenCounts(
            uncachedInput: uncachedInput + other.uncachedInput,
            cachedInput: cachedInput + other.cachedInput,
            cacheCreation: cacheCreation + other.cacheCreation,
            output: output + other.output,
            reasoning: reasoning + other.reasoning
        )
    }

    func elementwiseMax(_ other: TokenCounts) -> TokenCounts {
        TokenCounts(
            uncachedInput: max(uncachedInput, other.uncachedInput),
            cachedInput: max(cachedInput, other.cachedInput),
            cacheCreation: max(cacheCreation, other.cacheCreation),
            output: max(output, other.output),
            reasoning: max(reasoning, other.reasoning)
        )
    }
}

enum UsageSpeed: String, Codable, Hashable, Sendable {
    case standard
    case fast
    case ultrafast
}

enum StatsCostSource: String, Codable, Hashable, Sendable {
    case providerReported
    case modelPriced
    case unpriced
}

/// One normalized model usage record scanned from a local transcript or database.
struct StatsRecord: Codable, Hashable, Sendable {
    let provider: StatsProvider
    let timestampMs: Int64
    let model: String
    let rateModel: String?
    let sessionId: String
    let tokens: TokenCounts
    let cacheCreation1hTokens: Int
    let reportedCostUsd: Double?
    let speed: UsageSpeed
    let modelCalls: Int
    let dedupeKey: String?

    init(
        provider: StatsProvider,
        timestampMs: Int64,
        model: String,
        rateModel: String? = nil,
        sessionId: String = "",
        tokens: TokenCounts,
        cacheCreation1hTokens: Int = 0,
        reportedCostUsd: Double? = nil,
        speed: UsageSpeed = .standard,
        modelCalls: Int = 1,
        dedupeKey: String? = nil
    ) {
        self.provider = provider
        self.timestampMs = timestampMs
        self.model = model
        self.rateModel = rateModel
        self.sessionId = sessionId
        self.tokens = tokens
        self.cacheCreation1hTokens = max(0, min(cacheCreation1hTokens, tokens.cacheCreation))
        self.reportedCostUsd = reportedCostUsd
        self.speed = speed
        self.modelCalls = max(1, modelCalls)
        self.dedupeKey = dedupeKey
    }
}

/// Pre-aggregated daily usage bucket for one `(day, provider, model)`.
struct StatsDayBucket: Codable, Hashable, Sendable {
    let day: String
    let provider: StatsProvider
    let model: String
    var tokens: TokenCounts
    var costUsd: Double
    var cacheSavingsUsd: Double
    var pricedTokens: Int
    var unpricedTokens: Int
    var records: Int
    var unpricedRecords: Int
    var providerReportedRecords: Int
    var sessions: Int
}

/// Time range filter for the Stats tab. Streaks always reflect all-time activity.
enum StatsTimeRange: String, CaseIterable, Codable, Hashable, Sendable {
    case allTime
    case days30
    case days7
    case today

    var label: String {
        switch self {
        case .allTime: String(localized: "All Time")
        case .days30: String(localized: "30d")
        case .days7: String(localized: "7d")
        case .today: String(localized: "Today")
        }
    }

    /// Number of calendar days included, or nil for all time.
    var dayCount: Int? {
        switch self {
        case .allTime: nil
        case .days30: 30
        case .days7: 7
        case .today: 1
        }
    }
}

/// What rankings and charts in the Stats tab order by.
enum StatsMetricFocus: String, CaseIterable, Codable, Hashable, Sendable {
    case spend
    case tokens

    static let defaultsKey = "statsMetricFocus"

    var label: String {
        switch self {
        case .spend: String(localized: "Cost")
        case .tokens: String(localized: "Tokens")
        }
    }
}

struct StatsStreak: Codable, Hashable, Sendable {
    let current: Int
    /// True when today already has usage; false when the active streak's latest day was yesterday.
    let currentActiveToday: Bool
    let longest: Int
    let longestStartDay: String?
    let longestEndDay: String?
    let activeDays: Int
    let firstActiveDay: String?

    static let empty = StatsStreak(
        current: 0,
        currentActiveToday: false,
        longest: 0,
        longestStartDay: nil,
        longestEndDay: nil,
        activeDays: 0,
        firstActiveDay: nil
    )
}

struct StatsPeakDay: Codable, Hashable, Sendable {
    let day: String
    let tokens: Int
    let costUsd: Double
}

struct StatsModelSummary: Codable, Hashable, Sendable, Identifiable {
    let model: String
    let provider: StatsProvider
    let tokens: TokenCounts
    let costUsd: Double
    let costShare: Double
    let tokenShare: Double
    let records: Int
    let unpricedRecords: Int
    let unpricedTokens: Int

    var id: String { "\(provider.rawValue):\(model)" }

    /// True when every record for this model lacked pricing rates.
    var isCostUnknown: Bool {
        records > 0 && unpricedRecords >= records
    }

    var costPerMillionTokens: Double? {
        let priced = tokens.total - unpricedTokens
        guard priced > 0, !isCostUnknown else { return nil }
        return (costUsd / Double(priced)) * 1_000_000
    }
}

struct StatsProviderSummary: Codable, Hashable, Sendable, Identifiable {
    let provider: StatsProvider
    let tokens: TokenCounts
    let costUsd: Double
    let costShare: Double
    let tokenShare: Double
    let records: Int
    let sessions: Int

    var id: StatsProvider { provider }
}

struct StatsProviderDayContribution: Codable, Hashable, Sendable {
    let tokens: Int
    let costUsd: Double
}

struct StatsDailyPoint: Codable, Hashable, Sendable, Identifiable {
    let day: String
    let tokens: Int
    let costUsd: Double
    let byProvider: [StatsProvider: StatsProviderDayContribution]

    var id: String { day }
}

struct StatsSourceReport: Codable, Hashable, Sendable, Identifiable {
    let provider: StatsProvider
    let origin: Origin
    let scannedFiles: Int
    let records: Int

    enum Origin: String, Codable, Hashable, Sendable {
        case localLogs
        case apiHistory
    }

    var id: String { "\(provider.rawValue):\(origin.rawValue)" }
}

enum PricingTableSource: String, Codable, Hashable, Sendable {
    case live
    case cached
    case bundled
}

/// Complete computed statistics for a time range, ready for display and sharing.
struct StatsSnapshot: Codable, Hashable, Sendable {
    let computedAt: Date
    let range: StatsTimeRange
    let streak: StatsStreak
    let tokens: TokenCounts
    let totalCostUsd: Double
    let cacheSavingsUsd: Double
    let unpricedTokens: Int
    let totalRecords: Int
    let totalSessions: Int
    let activeDaysInRange: Int
    let peakTokenDay: StatsPeakDay?
    let peakSpendDay: StatsPeakDay?
    let mostUsedModelByCost: StatsModelSummary?
    let mostUsedModelByTokens: StatsModelSummary?
    let mostUsedProviderByCost: StatsProviderSummary?
    let mostUsedProviderByTokens: StatsProviderSummary?
    let modelsByCost: [StatsModelSummary]
    let modelsByTokens: [StatsModelSummary]
    let providersByCost: [StatsProviderSummary]
    let providersByTokens: [StatsProviderSummary]
    let daily: [StatsDailyPoint]
    /// All-time daily totals (for the 12-week heatmap regardless of range selection).
    let allTimeDaily: [StatsDailyPoint]
    let sources: [StatsSourceReport]
    let pricingSource: PricingTableSource

    var isEmpty: Bool {
        tokens.total == 0 && totalCostUsd <= 0 && totalRecords == 0
    }

    var costPerMillionTokens: Double? {
        let priced = tokens.total - unpricedTokens
        guard priced > 0, totalCostUsd > 0 else { return nil }
        return (totalCostUsd / Double(priced)) * 1_000_000
    }

    func mostUsedModel(for focus: StatsMetricFocus) -> StatsModelSummary? {
        switch focus {
        case .spend: mostUsedModelByCost ?? mostUsedModelByTokens
        case .tokens: mostUsedModelByTokens ?? mostUsedModelByCost
        }
    }

    func mostUsedProvider(for focus: StatsMetricFocus) -> StatsProviderSummary? {
        switch focus {
        case .spend: mostUsedProviderByCost ?? mostUsedProviderByTokens
        case .tokens: mostUsedProviderByTokens ?? mostUsedProviderByCost
        }
    }

    func models(for focus: StatsMetricFocus) -> [StatsModelSummary] {
        switch focus {
        case .spend: modelsByCost
        case .tokens: modelsByTokens
        }
    }

    func providers(for focus: StatsMetricFocus) -> [StatsProviderSummary] {
        switch focus {
        case .spend: providersByCost
        case .tokens: providersByTokens
        }
    }

    static func empty(range: StatsTimeRange = .allTime, at now: Date = Date()) -> StatsSnapshot {
        StatsSnapshot(
            computedAt: now,
            range: range,
            streak: .empty,
            tokens: .zero,
            totalCostUsd: 0,
            cacheSavingsUsd: 0,
            unpricedTokens: 0,
            totalRecords: 0,
            totalSessions: 0,
            activeDaysInRange: 0,
            peakTokenDay: nil,
            peakSpendDay: nil,
            mostUsedModelByCost: nil,
            mostUsedModelByTokens: nil,
            mostUsedProviderByCost: nil,
            mostUsedProviderByTokens: nil,
            modelsByCost: [],
            modelsByTokens: [],
            providersByCost: [],
            providersByTokens: [],
            daily: [],
            allTimeDaily: [],
            sources: [],
            pricingSource: .bundled
        )
    }
}
