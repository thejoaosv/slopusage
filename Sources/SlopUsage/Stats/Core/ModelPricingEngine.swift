import Foundation

/// Per-token API pricing rates (in USD per single token).
struct TokenRates: Hashable, Sendable {
    let inputCostPerToken: Double
    let outputCostPerToken: Double
    /// Nil when unpublished; cost estimation falls back to input pricing while cache savings stay unknown.
    let cacheReadCostPerToken: Double?
    let cacheCreationCostPerToken: Double
    let cacheCreation1hCostPerToken: Double

    init(
        inputPerMillion: Double,
        outputPerMillion: Double,
        cacheReadPerMillion: Double? = nil,
        cacheWritePerMillion: Double? = nil,
        cacheWrite1hPerMillion: Double? = nil
    ) {
        self.inputCostPerToken = inputPerMillion / 1_000_000
        self.outputCostPerToken = outputPerMillion / 1_000_000
        self.cacheReadCostPerToken = cacheReadPerMillion.map { $0 / 1_000_000 }
        let write5m = (cacheWritePerMillion ?? inputPerMillion) / 1_000_000
        self.cacheCreationCostPerToken = write5m
        self.cacheCreation1hCostPerToken = cacheWrite1hPerMillion.map { $0 / 1_000_000 } ?? write5m
    }

    init(
        inputCostPerToken: Double,
        outputCostPerToken: Double,
        cacheReadCostPerToken: Double?,
        cacheCreationCostPerToken: Double,
        cacheCreation1hCostPerToken: Double
    ) {
        self.inputCostPerToken = inputCostPerToken
        self.outputCostPerToken = outputCostPerToken
        self.cacheReadCostPerToken = cacheReadCostPerToken
        self.cacheCreationCostPerToken = cacheCreationCostPerToken
        self.cacheCreation1hCostPerToken = cacheCreation1hCostPerToken
    }

    func scaled(by factor: Double) -> TokenRates {
        TokenRates(
            inputCostPerToken: inputCostPerToken * factor,
            outputCostPerToken: outputCostPerToken * factor,
            cacheReadCostPerToken: cacheReadCostPerToken.map { $0 * factor },
            cacheCreationCostPerToken: cacheCreationCostPerToken * factor,
            cacheCreation1hCostPerToken: cacheCreation1hCostPerToken * factor
        )
    }
}

struct SpeedRates: Hashable, Sendable {
    let standard: TokenRates
    let fast: TokenRates?
    let ultrafast: TokenRates?
}

struct ContextTier: Hashable, Sendable {
    let thresholdTokens: Int
    let rates: SpeedRates
}

struct ModelRate: Hashable, Sendable {
    let speeds: SpeedRates
    /// Sorted by descending threshold.
    let contextTiers: [ContextTier]

    init(standard: TokenRates, fast: TokenRates? = nil, ultrafast: TokenRates? = nil, contextTiers: [ContextTier] = []) {
        self.speeds = SpeedRates(standard: standard, fast: fast, ultrafast: ultrafast)
        self.contextTiers = contextTiers.sorted { $0.thresholdTokens > $1.thresholdTokens }
    }

    init(speeds: SpeedRates, contextTiers: [ContextTier] = []) {
        self.speeds = speeds
        self.contextTiers = contextTiers.sorted { $0.thresholdTokens > $1.thresholdTokens }
    }

    func effectiveRates(speed: UsageSpeed, tokens: TokenCounts, modelCalls: Int) -> TokenRates {
        let averagePrompt = Double(tokens.totalInput) / Double(max(1, modelCalls))
        let tier = contextTiers.first { averagePrompt > Double($0.thresholdTokens) }?.rates
        switch speed {
        case .standard:
            return tier?.standard ?? speeds.standard
        case .fast:
            return tier?.fast ?? speeds.fast ?? tier?.standard ?? speeds.standard
        case .ultrafast:
            return tier?.ultrafast ?? speeds.ultrafast ?? tier?.standard ?? speeds.standard
        }
    }
}

struct PricedUsage: Hashable, Sendable {
    let costUsd: Double
    let costSource: StatsCostSource
    let cacheSavingsUsd: Double?
}

/// Prices token usage at API list rates using LiteLLM's rate catalog (inspired by t3code's `usagePricing.ts`),
/// with bundled fallback rates for offline and first-launch pricing.
struct ModelRateTable: Sendable {
    private let rates: [String: ModelRate]
    let source: PricingTableSource

    static let liteLLMURL = URL(
        string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
    )!

    private static let firstPartyProviders: Set<String> = [
        "anthropic", "deepseek", "gemini", "meta", "minimax",
        "mistral", "moonshot", "openai", "xai", "zai"
    ]

    private static let unpriceableModels: Set<String> = [
        "<synthetic>", "synthetic", "opus", "sonnet", "haiku", "fable"
    ]

    init(rates: [String: ModelRate], source: PricingTableSource) {
        self.rates = rates
        self.source = source
    }

    var count: Int { rates.count }

    /// Looks up a rate for `model`, checking exact normalized match, stripped bracket variants (`[1m]`),
    /// Copilot dotted Claude names, Antigravity effort suffixes, and trailing date suffixes.
    func lookup(_ model: String) -> ModelRate? {
        let normalized = Self.stripVariantSuffix(Self.normalizeKey(model))
        let bare = Self.bareModelName(normalized)
        guard !bare.isEmpty, !Self.unpriceableModels.contains(bare) else { return nil }

        if let exact = rates[normalized] { return exact }
        if let bareRate = rates[bare] { return bareRate }

        // Copilot uses dotted Claude versions (`claude-sonnet-4.5`) where LiteLLM uses dashes (`claude-sonnet-4-5`).
        let dashedClaude = Self.normalizeDottedClaude(bare)
        if dashedClaude != bare, let rate = rates[dashedClaude] { return rate }

        // Effort/routing variants (e.g. `gemini-3.5-flash-high`, `gpt-5.2-codex-high`).
        let strippedEffort = Self.stripEffortSuffix(dashedClaude)
        if strippedEffort != dashedClaude, let rate = rates[strippedEffort] { return rate }

        // Strip trailing YYYYMMDD / YYYY-MM-DD snapshot date if the dated model isn't listed yet.
        let undated = Self.stripDateSuffix(strippedEffort)
        if undated != strippedEffort, let rate = rates[undated] { return rate }

        return nil
    }

    func price(_ record: StatsRecord) -> PricedUsage {
        let reported: Double? = if let usd = record.reportedCostUsd, usd.isFinite, usd >= 0 {
            usd
        } else {
            nil
        }

        let rate = record.rateModel.flatMap(lookup) ?? lookup(record.model)
        guard let rate else {
            if let reported {
                return PricedUsage(costUsd: reported, costSource: .providerReported, cacheSavingsUsd: nil)
            }
            return PricedUsage(costUsd: 0, costSource: .unpriced, cacheSavingsUsd: nil)
        }

        let effective = rate.effectiveRates(speed: record.speed, tokens: record.tokens, modelCalls: record.modelCalls)
        let oneHour = min(record.cacheCreation1hTokens, record.tokens.cacheCreation)
        let fiveMinute = record.tokens.cacheCreation - oneHour

        let inputCost = Double(record.tokens.uncachedInput) * effective.inputCostPerToken
        let cacheReadRate = effective.cacheReadCostPerToken ?? effective.inputCostPerToken
        let cacheReadCost = Double(record.tokens.cachedInput) * cacheReadRate
        let cacheWriteCost =
            Double(fiveMinute) * effective.cacheCreationCostPerToken +
            Double(oneHour) * effective.cacheCreation1hCostPerToken
        let outputCost = Double(record.tokens.output) * effective.outputCostPerToken
        let listCost = inputCost + cacheReadCost + cacheWriteCost + outputCost

        let savings: Double? = effective.cacheReadCostPerToken.map { readRate in
            max(0, Double(record.tokens.cachedInput) * (effective.inputCostPerToken - readRate))
        }

        if let reported {
            return PricedUsage(costUsd: reported, costSource: .providerReported, cacheSavingsUsd: savings)
        }
        return PricedUsage(costUsd: listCost, costSource: .modelPriced, cacheSavingsUsd: savings)
    }

    // MARK: - LiteLLM JSON Parsing

    static func parseLiteLLM(data: Data, source: PricingTableSource) -> ModelRateTable {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .bundled
        }

        var table: [String: ModelRate] = [:]
        var aliasTargets: [String: String] = [:]

        for (rawName, rawValue) in rawObject {
            guard let entry = rawValue as? [String: Any] else { continue }
            let key = normalizeKey(rawName)
            guard !key.isEmpty else { continue }
            if let standard = readTokenRates(entry: entry, suffix: "") {
                let speeds = readSpeedRates(entry: entry, standard: standard, suffix: "")
                let tiers = readContextTiers(entry: entry, base: standard)
                table[key] = ModelRate(speeds: speeds, contextTiers: tiers)
            } else if let target = entry["alias_of"] as? String {
                let normalizedTarget = normalizeKey(target)
                if !normalizedTarget.isEmpty { aliasTargets[key] = normalizedTarget }
            }
        }

        // First-party bare aliases take precedence over reseller entries.
        addBareAliases(to: &table)

        // Resolve alias_of chains bounded against cycles.
        for key in aliasTargets.keys where table[key] == nil {
            if let end = resolveAliasChain(key: key, targets: aliasTargets, table: table),
               let rate = table[end] {
                table[key] = rate
            }
        }
        addBareAliases(to: &table)

        // Merge bundled fallback rates only for keys absent from the fetched catalog.
        for (key, rate) in Self.bundledRates where table[key] == nil {
            table[key] = rate
        }

        return ModelRateTable(rates: table, source: source)
    }

    private static func addBareAliases(to table: inout [String: ModelRate]) {
        var candidates: [String: (rate: ModelRate, firstParty: Bool)] = [:]
        // In order, so a model only resellers list costs the same after every launch.
        for (key, rate) in table.sorted(by: { $0.key < $1.key }) {
            let alias: String
            if key.contains("/") {
                alias = bareModelName(key)
            } else if key.hasPrefix("anthropic.") {
                alias = String(key.dropFirst("anthropic.".count))
            } else {
                continue
            }
            guard !alias.isEmpty, alias != key, table[alias] == nil else { continue }
            let firstParty = isFirstParty(key)
            // The bundled rate is the maker's own, so it beats a reseller's.
            guard firstParty || bundledRates[alias] == nil else { continue }
            if let existing = candidates[alias] {
                if firstParty && !existing.firstParty {
                    candidates[alias] = (rate, true)
                }
            } else {
                candidates[alias] = (rate, firstParty)
            }
        }
        for (alias, entry) in candidates {
            table[alias] = entry.rate
        }
    }

    private static func isFirstParty(_ key: String) -> Bool {
        guard let slash = key.firstIndex(of: "/") else { return false }
        return firstPartyProviders.contains(String(key[..<slash]))
    }

    private static func resolveAliasChain(
        key: String,
        targets: [String: String],
        table: [String: ModelRate]
    ) -> String? {
        var next = targets[key]
        var hops = 0
        let maxHops = min(targets.count, 16)
        while let current = next, hops <= maxHops {
            if table[current] != nil { return current }
            next = targets[current]
            hops += 1
        }
        return nil
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, !TranscriptParseSupport.isBoolean(number) {
            let d = number.doubleValue
            return d.isFinite ? d : nil
        }
        if let d = value as? Double, d.isFinite { return d }
        return nil
    }

    private static func readTokenRates(
        entry: [String: Any],
        suffix: String,
        standard: TokenRates? = nil,
        outputFallback: Double? = nil
    ) -> TokenRates? {
        guard let input = finiteDouble(entry["input_cost_per_token\(suffix)"]),
              let output = finiteDouble(entry["output_cost_per_token\(suffix)"]) ?? outputFallback
        else { return nil }

        let cacheRead: Double? = finiteDouble(entry["cache_read_input_token_cost\(suffix)"]) ?? {
            guard let standard, let baseRead = standard.cacheReadCostPerToken, standard.inputCostPerToken > 0 else {
                return nil
            }
            return (baseRead / standard.inputCostPerToken) * input
        }()

        let cacheWrite5m: Double = finiteDouble(entry["cache_creation_input_token_cost\(suffix)"]) ?? {
            if let standard, standard.inputCostPerToken > 0 {
                return (standard.cacheCreationCostPerToken / standard.inputCostPerToken) * input
            }
            return input
        }()

        let cacheWrite1h: Double = finiteDouble(entry["cache_creation_input_token_cost_above_1hr\(suffix)"]) ?? {
            if let standard, standard.inputCostPerToken > 0 {
                return (standard.cacheCreation1hCostPerToken / standard.inputCostPerToken) * input
            }
            return cacheWrite5m
        }()

        return TokenRates(
            inputCostPerToken: input,
            outputCostPerToken: output,
            cacheReadCostPerToken: cacheRead,
            cacheCreationCostPerToken: cacheWrite5m,
            cacheCreation1hCostPerToken: cacheWrite1h
        )
    }

    private static func readSpeedRates(entry: [String: Any], standard: TokenRates, suffix: String) -> SpeedRates {
        let fastMultiplier: Double? = {
            guard let specific = entry["provider_specific_entry"] as? [String: Any],
                  let fast = finiteDouble(specific["fast"]), fast > 0
            else { return nil }
            return fast
        }()
        let fast: TokenRates? = if let fastMultiplier {
            standard.scaled(by: fastMultiplier)
        } else {
            readTokenRates(entry: entry, suffix: "\(suffix)_priority", standard: standard)
        }
        let ultrafast = readTokenRates(entry: entry, suffix: "\(suffix)_ultrafast", standard: standard)
        return SpeedRates(standard: standard, fast: fast, ultrafast: ultrafast)
    }

    private static func readContextTiers(entry: [String: Any], base: TokenRates) -> [ContextTier] {
        var thresholds = Set<Int>()
        for key in entry.keys where key.hasPrefix("input_cost_per_token_above_") {
            let tail = key.dropFirst("input_cost_per_token_above_".count)
            guard let kIndex = tail.firstIndex(of: "k") else { continue }
            let rest = tail[kIndex...]
            guard rest == "k_tokens" || rest == "k_tokens_priority" || rest == "k_tokens_ultrafast" else { continue }
            if let thousands = Int(tail[..<kIndex]), thousands > 0 {
                thresholds.insert(thousands)
            }
        }
        return thresholds.sorted(by: >).map { thousands in
            let suffix = "_above_\(thousands)k_tokens"
            let standard = readTokenRates(
                entry: entry, suffix: suffix, standard: base, outputFallback: base.outputCostPerToken
            ) ?? base
            return ContextTier(
                thresholdTokens: thousands * 1_000,
                rates: readSpeedRates(entry: entry, standard: standard, suffix: suffix)
            )
        }
    }

    // MARK: - Model Name Normalization

    static func normalizeKey(_ model: String) -> String {
        model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func bareModelName(_ key: String) -> String {
        guard let slash = key.lastIndex(of: "/") else { return key }
        return String(key[key.index(after: slash)...])
    }

    static func stripVariantSuffix(_ key: String) -> String {
        guard let bracket = key.firstIndex(of: "[") else { return key }
        return String(key[..<bracket])
    }

    static func normalizeDottedClaude(_ bare: String) -> String {
        guard bare.hasPrefix("claude-") else { return bare }
        return bare.replacingOccurrences(
            of: #"^(claude-[a-z]+-\d+)\.(\d+)(?=-|$)"#,
            with: "$1-$2",
            options: .regularExpression
        )
    }

    static func stripEffortSuffix(_ bare: String) -> String {
        bare.replacingOccurrences(
            of: #"-(?:extra-low|low|medium|high|max|tiered|thinking|agent|orchestrator|preview)$"#,
            with: "",
            options: .regularExpression
        )
    }

    static func stripDateSuffix(_ bare: String) -> String {
        bare.replacingOccurrences(
            of: #"-(?:20\d{6}|20\d{2}-\d{2}-\d{2})$"#,
            with: "",
            options: .regularExpression
        )
    }

    // MARK: - Bundled Fallback Rates

    /// Offline fallback rates (USD per 1M tokens) for popular coding models so pricing works immediately
    /// before LiteLLM's catalog is fetched or while offline.
    static let bundled: ModelRateTable = ModelRateTable(rates: bundledRates, source: .bundled)

    private static let bundledRates: [String: ModelRate] = {
        func claude(_ input: Double, _ output: Double) -> ModelRate {
            ModelRate(standard: TokenRates(
                inputPerMillion: input,
                outputPerMillion: output,
                cacheReadPerMillion: input * 0.10,
                cacheWritePerMillion: input * 1.25,
                cacheWrite1hPerMillion: input * 2.0
            ))
        }
        func openai(_ input: Double, _ output: Double, cacheReadRatio: Double = 0.10) -> ModelRate {
            ModelRate(standard: TokenRates(
                inputPerMillion: input,
                outputPerMillion: output,
                cacheReadPerMillion: input * cacheReadRatio,
                cacheWritePerMillion: input
            ))
        }
        func gemini(_ input: Double, _ output: Double, cacheReadRatio: Double = 0.25) -> ModelRate {
            ModelRate(standard: TokenRates(
                inputPerMillion: input,
                outputPerMillion: output,
                cacheReadPerMillion: input * cacheReadRatio,
                cacheWritePerMillion: input
            ))
        }

        let opus5 = claude(5.0, 25.0)
        let opusLegacy = claude(15.0, 75.0)
        let sonnet = claude(3.0, 15.0)
        let haiku45 = claude(1.0, 5.0)
        let haiku35 = claude(0.80, 4.0)

        let gpt5 = openai(1.25, 10.0)
        let gpt52 = openai(1.75, 14.0)
        let gpt5Mini = openai(0.25, 2.0)
        let gpt5Nano = openai(0.05, 0.40)
        let gpt41 = openai(2.0, 8.0, cacheReadRatio: 0.25)
        let gpt41Mini = openai(0.40, 1.60, cacheReadRatio: 0.25)
        let gpt4o = openai(2.50, 10.0, cacheReadRatio: 0.50)
        let o3 = openai(2.0, 8.0, cacheReadRatio: 0.25)
        let o4Mini = openai(1.10, 4.40, cacheReadRatio: 0.25)

        let gemini25Pro = gemini(1.25, 10.0, cacheReadRatio: 0.10)
        let gemini25Flash = gemini(0.30, 2.50, cacheReadRatio: 0.10)
        let gemini3Pro = gemini(2.0, 12.0, cacheReadRatio: 0.10)
        let gemini3Flash = gemini(0.50, 3.0, cacheReadRatio: 0.10)

        let grok4 = openai(3.0, 15.0, cacheReadRatio: 0.25)
        let grokCode = openai(0.20, 1.50, cacheReadRatio: 0.10)
        let deepseek = openai(0.27, 1.10, cacheReadRatio: 0.25)
        let kimi = openai(0.60, 2.50, cacheReadRatio: 0.25)
        let glm = openai(0.60, 2.20, cacheReadRatio: 0.20)

        return [
            // Anthropic Claude
            "claude-opus-4-6": opus5,
            "claude-opus-4-5": opus5,
            "claude-opus-4-5-20251101": opus5,
            "claude-opus-4-1": opusLegacy,
            "claude-opus-4-1-20250805": opusLegacy,
            "claude-opus-4": opusLegacy,
            "claude-opus-4-20250514": opusLegacy,
            "claude-sonnet-4-6": sonnet,
            "claude-sonnet-4-5": sonnet,
            "claude-sonnet-4-5-20250929": sonnet,
            "claude-sonnet-4": sonnet,
            "claude-sonnet-4-20250514": sonnet,
            "claude-3-7-sonnet": sonnet,
            "claude-3-7-sonnet-20250219": sonnet,
            "claude-3-5-sonnet": sonnet,
            "claude-3-5-sonnet-20241022": sonnet,
            "claude-haiku-4-5": haiku45,
            "claude-haiku-4-5-20251001": haiku45,
            "claude-3-5-haiku": haiku35,
            "claude-3-5-haiku-20241022": haiku35,

            // OpenAI & Codex
            "gpt-5.4": gpt52,
            "gpt-5.4-codex": gpt52,
            "gpt-5.3-codex": gpt52,
            "gpt-5.2": gpt52,
            "gpt-5.2-codex": gpt52,
            "gpt-5.1": gpt5,
            "gpt-5.1-codex": gpt5,
            "gpt-5.1-codex-max": gpt5,
            "gpt-5.1-codex-mini": gpt5Mini,
            "gpt-5": gpt5,
            "gpt-5-codex": gpt5,
            "gpt-5-mini": gpt5Mini,
            "gpt-5-nano": gpt5Nano,
            "codex-mini-latest": openai(1.50, 6.0, cacheReadRatio: 0.25),
            "gpt-4.1": gpt41,
            "gpt-4.1-mini": gpt41Mini,
            "gpt-4o": gpt4o,
            "o3": o3,
            "o4-mini": o4Mini,

            // Google Gemini
            "gemini-2.5-pro": gemini25Pro,
            "gemini-2.5-flash": gemini25Flash,
            "gemini-2.5-flash-lite": gemini(0.10, 0.40, cacheReadRatio: 0.10),
            "gemini-3-pro": gemini3Pro,
            "gemini-3.1-pro": gemini3Pro,
            "gemini-3-flash": gemini3Flash,
            "gemini-3-flash-preview": gemini3Flash,
            "gemini-3.5-flash": gemini3Flash,

            // xAI Grok
            "grok-4": grok4,
            "grok-4-0709": grok4,
            "grok-code-fast-1": grokCode,

            // DeepSeek, Moonshot, Z.ai
            "deepseek-chat": deepseek,
            "deepseek-reasoner": openai(0.55, 2.19, cacheReadRatio: 0.25),
            "kimi-k2": kimi,
            "kimi-k2.5": kimi,
            "glm-4.7": glm,
            "glm-4.5": glm,
        ]
    }()
}

/// Fetches and disk-caches LiteLLM's pricing table with a 24-hour TTL.
actor ModelPricingLoader {
    private static let ttlSeconds: TimeInterval = 24 * 60 * 60
    private let cacheURL: URL
    /// Downloads a URL, or returns nil when that fails.
    private let fetch: @Sendable (URL) async -> Data?
    private let now: @Sendable () -> Date
    private var cachedTable: ModelRateTable?
    private var cachedFetchedAt: Date?

    init(
        cacheURL: URL = StatsStoragePaths.pricingCacheURL(),
        fetch: @escaping @Sendable (URL) async -> Data?,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.cacheURL = cacheURL
        self.fetch = fetch
        self.now = now
    }

    func load(forceRefresh: Bool = false) async -> ModelRateTable {
        let current = now()
        if !forceRefresh, let cachedTable, let cachedFetchedAt,
           current.timeIntervalSince(cachedFetchedAt) < Self.ttlSeconds {
            return cachedTable
        }

        if !forceRefresh, let disk = loadFromDisk() {
            cachedTable = disk.table
            cachedFetchedAt = disk.fetchedAt
            if current.timeIntervalSince(disk.fetchedAt) < Self.ttlSeconds {
                return disk.table
            }
        }

        if let fetched = await fetchRemote(at: current) {
            cachedTable = fetched
            cachedFetchedAt = current
            return fetched
        }

        return cachedTable ?? .bundled
    }

    private func loadFromDisk() -> (table: ModelRateTable, fetchedAt: Date)? {
        guard let data = try? Data(contentsOf: cacheURL),
              let attrs = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
              let modified = attrs[.modificationDate] as? Date
        else { return nil }
        let table = ModelRateTable.parseLiteLLM(data: data, source: .cached)
        guard table.count > ModelRateTable.bundled.count else { return nil }
        return (table, modified)
    }

    private func fetchRemote(at date: Date) async -> ModelRateTable? {
        guard let data = await fetch(ModelRateTable.liteLLMURL) else { return nil }
        let table = ModelRateTable.parseLiteLLM(data: data, source: .live)
        guard table.count > 10 else { return nil }
        try? StatsStoragePaths.ensureParentDirectory(for: cacheURL)
        try? data.write(to: cacheURL, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: cacheURL.path)
        return table
    }
}

enum StatsStoragePaths {
    static func baseDirectory(fileManager: FileManager = .default) -> URL {
        // Test containers build a real StatsStore, which would otherwise save fixtures into the user's own Stats.
        if NSClassFromString("XCTestCase") != nil {
            return fileManager.temporaryDirectory.appendingPathComponent("SlopUsageTests/Stats", isDirectory: true)
        }
        #if os(iOS)
        let appSupport = PhoneStorage.folder
        #else
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        #endif
        return appSupport.appendingPathComponent("SlopUsage/Stats", isDirectory: true)
    }

    static func pricingCacheURL() -> URL {
        baseDirectory().appendingPathComponent("litellm-rates.json")
    }

    static func scanCacheURL() -> URL {
        baseDirectory().appendingPathComponent("scan-cache-v1.json")
    }

    static func machinesURL() -> URL {
        baseDirectory().appendingPathComponent("machines-v1.json")
    }

    static func limitsURL() -> URL {
        baseDirectory().appendingPathComponent("mac-limits-v1.json")
    }

    static func signInShelfURL() -> URL {
        baseDirectory().appendingPathComponent("sign-in-shelf-v1.json")
    }

    /// The key of a main machine that has no Keychain.
    static func mainKeyURL() -> URL {
        baseDirectory().appendingPathComponent("main-key")
    }

    /// Local Antigravity accounts kept by the Linux/Windows tool.
    static func antigravityAccountsURL() -> URL {
        baseDirectory().appendingPathComponent("antigravity-accounts-v1.json")
    }

    /// Remote Antigravity accounts discovered on the main machine or other signed-in machines.
    static func remoteAntigravityURL() -> URL {
        baseDirectory().appendingPathComponent("remote-antigravity-v1.json")
    }

    static func apiHistoryURL() -> URL {
        baseDirectory().appendingPathComponent("api-history-v1.json")
    }

    static func ensureParentDirectory(for fileURL: URL) throws {
        #if os(Windows)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        #else
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        #endif
    }
}
