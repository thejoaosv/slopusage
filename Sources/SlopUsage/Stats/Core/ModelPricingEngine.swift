import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(ucrt)
import ucrt
#endif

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
    private let lookupCache = LookupCache()

    private final class LookupCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: ModelRate?] = [:]

        func get(_ key: String) -> ModelRate?? {
            lock.lock()
            let hit = entries[key]
            lock.unlock()
            return hit
        }

        func set(_ key: String, value: ModelRate?) {
            lock.lock()
            if entries.count >= 1024 { entries.removeAll(keepingCapacity: true) }
            entries[key] = value
            lock.unlock()
        }
    }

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
        if let exact = rates[model] { return exact }
        if let cached = lookupCache.get(model) { return cached }
        let resolved = resolveLookup(model)
        lookupCache.set(model, value: resolved)
        return resolved
    }

    private func resolveLookup(_ model: String) -> ModelRate? {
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
        let rate = record.rateModel.flatMap(lookup) ?? lookup(record.model)
        return price(record, resolvedRate: rate)
    }

    /// Fast path for callers that memoize `lookup(_:)` across records sharing the same model name.
    func price(_ record: StatsRecord, resolvedRate rate: ModelRate?) -> PricedUsage {
        let reported: Double? = if let usd = record.reportedCostUsd, usd.isFinite, usd >= 0 {
            usd
        } else {
            nil
        }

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

    /// Zero-ObjC-bridging UTF-8 scanner for LiteLLM's top-level `{ "<model>": { ... } }` catalog.
    /// Skips all non-pricing metadata fields at raw byte speed (~5-7x faster than JSONSerialization).
    private struct FastLiteLLMScanner {
        let base: UnsafePointer<UInt8>
        let count: Int
        var pos: Int = 0

        @inline(__always)
        mutating func skipWS() {
            while pos < count {
                let b = base[pos]
                if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 { pos += 1 } else { break }
            }
        }

        /// Reads a JSON string; fast-paths unescaped ASCII strings directly from the raw byte slice.
        mutating func readString() -> String? {
            skipWS()
            guard pos < count, base[pos] == 0x22 /* '"' */ else { return nil }
            pos += 1
            let start = pos
            var hasEscape = false
            while pos < count {
                let b = base[pos]
                if b == 0x22 {
                    let end = pos
                    pos += 1
                    if !hasEscape {
                        return String(decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: end - start), as: UTF8.self)
                    }
                    let slice = Data(bytes: base.advanced(by: start - 1), count: (end - start) + 2)
                    return try? JSONDecoder().decode(String.self, from: slice)
                }
                if b == 0x5C /* '\\' */ {
                    hasEscape = true
                    pos += 2
                    continue
                }
                pos += 1
            }
            return nil
        }

        /// Returns the raw unescaped byte range `(start, len)` of a JSON string without allocating a `String`.
        /// Returns `nil` if invalid, or `(-1, 0)` if it contained escapes (caller falls back to `readString`).
        @inline(__always)
        mutating func readUnescapedStringSlice() -> (start: Int, len: Int)? {
            skipWS()
            guard pos < count, base[pos] == 0x22 else { return nil }
            let saved = pos
            pos += 1
            let start = pos
            while pos < count {
                let b = base[pos]
                if b == 0x22 {
                    let len = pos - start
                    pos += 1
                    return (start, len)
                }
                if b == 0x5C {
                    pos = saved
                    return (-1, 0)
                }
                pos += 1
            }
            return nil
        }

        @inline(__always)
        func sliceEquals(_ start: Int, _ len: Int, _ literal: StaticString) -> Bool {
            guard len == literal.utf8CodeUnitCount else { return false }
            let litPtr = literal.utf8Start
            for i in 0..<len {
                if base[start + i] != litPtr[i] { return false }
            }
            return true
        }

        @inline(__always)
        func sliceStartsWith(_ start: Int, _ len: Int, _ prefix: StaticString) -> Bool {
            let pLen = prefix.utf8CodeUnitCount
            guard len >= pLen else { return false }
            let litPtr = prefix.utf8Start
            for i in 0..<pLen {
                if base[start + i] != litPtr[i] { return false }
            }
            return true
        }

        @inline(__always)
        func sliceContainsAbove(_ start: Int, _ len: Int) -> Bool {
            guard len >= 7 else { return false }
            // Look for "_above_"
            let end = start + len - 7
            var i = start
            while i <= end {
                if base[i] == 0x5F, base[i + 1] == 0x61, base[i + 2] == 0x62,
                   base[i + 3] == 0x6F, base[i + 4] == 0x76, base[i + 5] == 0x65,
                   base[i + 6] == 0x5F {
                    return true
                }
                i += 1
            }
            return false
        }

        /// Reads a JSON number into `Double` directly from ASCII bytes; returns `nil` and skips value if not a finite number.
        mutating func readNumberOrSkip() -> Double? {
            skipWS()
            guard pos < count else { return nil }
            let b = base[pos]
            guard b == 0x2D || (b >= 0x30 && b <= 0x39) else {
                _ = skipValue()
                return nil
            }
            let start = pos
            while pos < count {
                let c = base[pos]
                if (c >= 0x30 && c <= 0x39) || c == 0x2E || c == 0x2D || c == 0x2B || c == 0x65 || c == 0x45 {
                    pos += 1
                } else {
                    break
                }
            }
            let len = pos - start
            return withUnsafeTemporaryAllocation(of: CChar.self, capacity: len + 1) { buf in
                guard let ptr = buf.baseAddress else { return nil }
                for i in 0..<len { ptr[i] = CChar(bitPattern: base[start + i]) }
                ptr[len] = 0
                var endPtr: UnsafeMutablePointer<CChar>?
                let val = strtod(ptr, &endPtr)
                guard let endPtr, endPtr == ptr.advanced(by: len), val.isFinite else { return nil }
                return val
            }
        }

        /// Skips any valid JSON value (`{...}`, `[...]`, `"..."`, number, `true`, `false`, `null`) at raw byte speed.
        mutating func skipValue() -> Bool {
            skipWS()
            guard pos < count else { return false }
            let b = base[pos]
            switch b {
            case 0x22: // string
                pos += 1
                while pos < count {
                    let c = base[pos]
                    if c == 0x22 { pos += 1; return true }
                    if c == 0x5C { pos += 2; continue }
                    pos += 1
                }
                return false
            case 0x7B, 0x5B: // object or array
                var depth = 1
                pos += 1
                while pos < count && depth > 0 {
                    let c = base[pos]
                    if c == 0x22 {
                        pos += 1
                        while pos < count {
                            let s = base[pos]
                            if s == 0x22 { pos += 1; break }
                            if s == 0x5C { pos += 2; continue }
                            pos += 1
                        }
                        continue
                    }
                    if c == 0x7B || c == 0x5B { depth += 1 }
                    else if c == 0x7D || c == 0x5D { depth -= 1 }
                    pos += 1
                }
                return depth == 0
            default:
                while pos < count {
                    let c = base[pos]
                    if c == 0x2C || c == 0x7D || c == 0x5D || c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 {
                        return true
                    }
                    pos += 1
                }
                return true
            }
        }

        mutating func readProviderSpecificFast() -> Double? {
            skipWS()
            guard pos < count, base[pos] == 0x7B else {
                _ = skipValue()
                return nil
            }
            pos += 1
            var result: Double?
            while pos < count {
                skipWS()
                guard pos < count else { return nil }
                if base[pos] == 0x7D { pos += 1; return result }
                guard let slice = readUnescapedStringSlice() else { return nil }
                let isFast: Bool
                if slice.start == -1 {
                    guard let s = readString() else { return nil }
                    isFast = (s == "fast")
                } else {
                    isFast = sliceEquals(slice.start, slice.len, "fast")
                }
                skipWS()
                guard pos < count, base[pos] == 0x3A else { return nil }
                pos += 1
                if isFast {
                    if let d = readNumberOrSkip(), d > 0 { result = d }
                } else {
                    guard skipValue() else { return nil }
                }
                skipWS()
                if pos < count, base[pos] == 0x2C { pos += 1 }
            }
            return nil
        }

        mutating func parseEntry() -> LiteLLMRawEntry? {
            skipWS()
            guard pos < count else { return nil }
            if base[pos] != 0x7B {
                _ = skipValue()
                return nil
            }
            pos += 1
            var entry = LiteLLMRawEntry()
            var thresholds = Set<Int>()

            while pos < count {
                skipWS()
                guard pos < count else { return nil }
                if base[pos] == 0x7D {
                    pos += 1
                    if !thresholds.isEmpty { entry.tierThresholds = thresholds.sorted(by: >) }
                    return entry
                }
                guard let slice = readUnescapedStringSlice() else { return nil }
                let keyStart: Int
                let keyLen: Int
                var escapedKey: String? = nil
                if slice.start == -1 {
                    guard let s = readString() else { return nil }
                    escapedKey = s
                    keyStart = 0; keyLen = 0
                } else {
                    keyStart = slice.start; keyLen = slice.len
                }

                skipWS()
                guard pos < count, base[pos] == 0x3A else { return nil }
                pos += 1

                if escapedKey == nil {
                    // Ultra-fast prefix dispatch on first byte avoids checking irrelevant keys!
                    let first = keyLen > 0 ? base[keyStart] : 0
                    if first == 0x69 /* 'i' */ && sliceStartsWith(keyStart, keyLen, "input_cost_per_token") {
                        if keyLen == 20 {
                            if let d = readNumberOrSkip() { entry.inputCost = d }
                        } else if sliceEquals(keyStart, keyLen, "input_cost_per_token_priority") {
                            if let d = readNumberOrSkip() { entry.extraPrices["input_cost_per_token_priority"] = d }
                        } else if sliceEquals(keyStart, keyLen, "input_cost_per_token_ultrafast") {
                            if let d = readNumberOrSkip() { entry.extraPrices["input_cost_per_token_ultrafast"] = d }
                        } else if sliceStartsWith(keyStart, keyLen, "input_cost_per_token_above_") {
                            if let d = readNumberOrSkip() {
                                let name = String(decoding: UnsafeBufferPointer(start: base.advanced(by: keyStart), count: keyLen), as: UTF8.self)
                                entry.extraPrices[name] = d
                                let tail = name.dropFirst("input_cost_per_token_above_".count)
                                if let kIndex = tail.firstIndex(of: "k") {
                                    let rest = tail[kIndex...]
                                    if (rest == "k_tokens" || rest == "k_tokens_priority" || rest == "k_tokens_ultrafast"),
                                       let thousands = Int(tail[..<kIndex]), thousands > 0 {
                                        thresholds.insert(thousands)
                                    }
                                }
                            }
                        } else {
                            guard skipValue() else { return nil }
                        }
                    } else if first == 0x6F /* 'o' */ && sliceStartsWith(keyStart, keyLen, "output_cost_per_token") {
                        if keyLen == 21 {
                            if let d = readNumberOrSkip() { entry.outputCost = d }
                        } else if sliceEquals(keyStart, keyLen, "output_cost_per_token_priority") {
                            if let d = readNumberOrSkip() { entry.extraPrices["output_cost_per_token_priority"] = d }
                        } else if sliceEquals(keyStart, keyLen, "output_cost_per_token_ultrafast") {
                            if let d = readNumberOrSkip() { entry.extraPrices["output_cost_per_token_ultrafast"] = d }
                        } else if sliceContainsAbove(keyStart, keyLen) {
                            if let d = readNumberOrSkip() {
                                let name = String(decoding: UnsafeBufferPointer(start: base.advanced(by: keyStart), count: keyLen), as: UTF8.self)
                                entry.extraPrices[name] = d
                            }
                        } else {
                            guard skipValue() else { return nil }
                        }
                    } else if first == 0x63 /* 'c' */ && sliceStartsWith(keyStart, keyLen, "cache_") {
                        if sliceEquals(keyStart, keyLen, "cache_read_input_token_cost") {
                            if let d = readNumberOrSkip() { entry.cacheReadCost = d }
                        } else if sliceEquals(keyStart, keyLen, "cache_creation_input_token_cost") {
                            if let d = readNumberOrSkip() { entry.cacheWrite5mCost = d }
                        } else if sliceEquals(keyStart, keyLen, "cache_creation_input_token_cost_above_1hr") {
                            if let d = readNumberOrSkip() { entry.cacheWrite1hCost = d }
                        } else if sliceStartsWith(keyStart, keyLen, "cache_read_input_token_cost_")
                            || sliceStartsWith(keyStart, keyLen, "cache_creation_input_token_cost_") {
                            if let d = readNumberOrSkip() {
                                let name = String(decoding: UnsafeBufferPointer(start: base.advanced(by: keyStart), count: keyLen), as: UTF8.self)
                                entry.extraPrices[name] = d
                            }
                        } else {
                            guard skipValue() else { return nil }
                        }
                    } else if first == 0x61 /* 'a' */ && sliceEquals(keyStart, keyLen, "alias_of") {
                        skipWS()
                        if pos < count, base[pos] == 0x22 {
                            entry.aliasOf = readString()
                        } else {
                            guard skipValue() else { return nil }
                        }
                    } else if first == 0x70 /* 'p' */ && sliceEquals(keyStart, keyLen, "provider_specific_entry") {
                        entry.fastMultiplier = readProviderSpecificFast()
                    } else {
                        guard skipValue() else { return nil }
                    }
                } else {
                    guard skipValue() else { return nil }
                }

                skipWS()
                if pos < count, base[pos] == 0x2C { pos += 1 }
            }
            return nil
        }

        mutating func parseCatalog() -> [(String, LiteLLMRawEntry)]? {
            skipWS()
            guard pos < count, base[pos] == 0x7B else { return nil }
            pos += 1
            var entries: [(String, LiteLLMRawEntry)] = []
            entries.reserveCapacity(2048)

            while pos < count {
                skipWS()
                guard pos < count else { return nil }
                if base[pos] == 0x7D { pos += 1; return entries }
                guard let name = readString() else { return nil }
                skipWS()
                guard pos < count, base[pos] == 0x3A else { return nil }
                pos += 1
                skipWS()
                if pos < count, base[pos] == 0x7B {
                    guard let entry = parseEntry() else { return nil }
                    if entry.inputCost != nil || entry.aliasOf != nil {
                        entries.append((name, entry))
                    }
                } else {
                    guard skipValue() else { return nil }
                }
                skipWS()
                if pos < count, base[pos] == 0x2C { pos += 1 }
            }
            return nil
        }
    }

    private struct LiteLLMRawEntry {
        var aliasOf: String?
        var fastMultiplier: Double?
        var inputCost: Double?
        var outputCost: Double?
        var cacheReadCost: Double?
        var cacheWrite5mCost: Double?
        var cacheWrite1hCost: Double?
        var extraPrices: [String: Double] = [:]
        var tierThresholds: [Int] = []
    }

    static func parseLiteLLM(data: Data, source: PricingTableSource) -> ModelRateTable {
        let parsedEntries: [(String, LiteLLMRawEntry)]? = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            var scanner = FastLiteLLMScanner(base: base, count: rawBuf.count)
            return scanner.parseCatalog()
        }
        guard let entries = parsedEntries else {
            return .bundled
        }

        var table: [String: ModelRate] = [:]
        table.reserveCapacity(entries.count + Self.bundledRates.count)
        var aliasTargets: [String: String] = [:]

        for (rawName, entry) in entries {
            let key = normalizeKey(rawName)
            guard !key.isEmpty else { continue }
            if let standard = readBaseTokenRates(entry: entry) {
                let speeds = readSpeedRates(entry: entry, standard: standard, suffix: "")
                let tiers = readContextTiers(entry: entry, base: standard)
                table[key] = ModelRate(speeds: speeds, contextTiers: tiers)
            } else if let target = entry.aliasOf {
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

    private static func readBaseTokenRates(entry: LiteLLMRawEntry) -> TokenRates? {
        guard let input = entry.inputCost, let output = entry.outputCost else { return nil }
        let cacheWrite5m = entry.cacheWrite5mCost ?? input
        let cacheWrite1h = entry.cacheWrite1hCost ?? cacheWrite5m
        return TokenRates(
            inputCostPerToken: input,
            outputCostPerToken: output,
            cacheReadCostPerToken: entry.cacheReadCost,
            cacheCreationCostPerToken: cacheWrite5m,
            cacheCreation1hCostPerToken: cacheWrite1h
        )
    }

    private static func readTokenRates(
        prices: [String: Double],
        suffix: String,
        standard: TokenRates? = nil,
        outputFallback: Double? = nil
    ) -> TokenRates? {
        guard !prices.isEmpty else { return nil }
        let input = prices["input_cost_per_token\(suffix)"]
        let output = prices["output_cost_per_token\(suffix)"] ?? outputFallback
        guard let input, let output else { return nil }

        let rawCacheRead = prices["cache_read_input_token_cost\(suffix)"]
        let rawCacheWrite5m = prices["cache_creation_input_token_cost\(suffix)"]
        let rawCacheWrite1h = prices["cache_creation_input_token_cost_above_1hr\(suffix)"]

        let cacheRead: Double? = rawCacheRead ?? {
            guard let standard, let baseRead = standard.cacheReadCostPerToken, standard.inputCostPerToken > 0 else {
                return nil
            }
            return (baseRead / standard.inputCostPerToken) * input
        }()

        let cacheWrite5m: Double = rawCacheWrite5m ?? {
            if let standard, standard.inputCostPerToken > 0 {
                return (standard.cacheCreationCostPerToken / standard.inputCostPerToken) * input
            }
            return input
        }()

        let cacheWrite1h: Double = rawCacheWrite1h ?? {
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

    private static func readSpeedRates(entry: LiteLLMRawEntry, standard: TokenRates, suffix: String) -> SpeedRates {
        let fast: TokenRates? = if let fastMultiplier = entry.fastMultiplier {
            standard.scaled(by: fastMultiplier)
        } else {
            readTokenRates(prices: entry.extraPrices, suffix: "\(suffix)_priority", standard: standard)
        }
        let ultrafast = readTokenRates(prices: entry.extraPrices, suffix: "\(suffix)_ultrafast", standard: standard)
        return SpeedRates(standard: standard, fast: fast, ultrafast: ultrafast)
    }

    private static func readContextTiers(entry: LiteLLMRawEntry, base: TokenRates) -> [ContextTier] {
        guard !entry.tierThresholds.isEmpty else { return [] }
        return entry.tierThresholds.map { thousands in
            let suffix = "_above_\(thousands)k_tokens"
            let standard = readTokenRates(
                prices: entry.extraPrices, suffix: suffix, standard: base, outputFallback: base.outputCostPerToken
            ) ?? base
            return ContextTier(
                thresholdTokens: thousands * 1_000,
                rates: readSpeedRates(entry: entry, standard: standard, suffix: suffix)
            )
        }
    }

    private static func addBareAliases(to table: inout [String: ModelRate]) {
        // Filter to alias-eligible keys before sorting, avoiding sorting thousands of bare keys twice.
        var eligible: [(key: String, alias: String, rate: ModelRate)] = []
        eligible.reserveCapacity(table.count / 2)
        for (key, rate) in table {
            let alias: String
            if key.contains("/") {
                alias = bareModelName(key)
            } else if key.hasPrefix("anthropic.") {
                alias = String(key.dropFirst("anthropic.".count))
            } else {
                continue
            }
            guard !alias.isEmpty, alias != key, table[alias] == nil else { continue }
            eligible.append((key, alias, rate))
        }
        guard !eligible.isEmpty else { return }
        eligible.sort { $0.key < $1.key }

        var candidates: [String: (rate: ModelRate, firstParty: Bool)] = [:]
        candidates.reserveCapacity(eligible.count)
        for item in eligible {
            let firstParty = isFirstParty(item.key)
            // The bundled rate is the maker's own, so it beats a reseller's.
            guard firstParty || bundledRates[item.alias] == nil else { continue }
            if let existing = candidates[item.alias] {
                if firstParty && !existing.firstParty {
                    candidates[item.alias] = (item.rate, true)
                }
            } else {
                candidates[item.alias] = (item.rate, firstParty)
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

    // MARK: - Model Name Normalization

    private static let effortSuffixes = [
        "-extra-low", "-low", "-medium", "-high", "-max",
        "-tiered", "-thinking", "-agent", "-orchestrator", "-preview"
    ]

    static func normalizeKey(_ model: String) -> String {
        let utf8 = model.utf8
        if !utf8.isEmpty,
           let first = utf8.first, first > 0x20,
           let last = utf8.last, last > 0x20 {
            var needsLower = false
            for b in utf8 {
                if (b >= 0x41 && b <= 0x5A) || b >= 0x80 {
                    needsLower = true
                    break
                }
            }
            if !needsLower { return model }
        }
        return model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func bareModelName(_ key: String) -> String {
        guard let slash = key.lastIndex(of: "/") else { return key }
        return String(key[key.index(after: slash)...])
    }

    static func stripVariantSuffix(_ key: String) -> String {
        guard let bracket = key.firstIndex(of: "[") else { return key }
        return String(key[..<bracket])
    }

    /// Converts `claude-<letters>-<digits>.<digits>` (followed by `-` or end) to dash-separated form without regex.
    static func normalizeDottedClaude(_ bare: String) -> String {
        guard bare.hasPrefix("claude-") else { return bare }
        let utf8 = bare.utf8
        var i = utf8.index(utf8.startIndex, offsetBy: 7) // after "claude-"
        let familyStart = i
        while i < utf8.endIndex, utf8[i] >= 0x61 && utf8[i] <= 0x7A { utf8.formIndex(after: &i) }
        guard i > familyStart, i < utf8.endIndex, utf8[i] == 0x2D /* '-' */ else { return bare }
        utf8.formIndex(after: &i)
        let majorStart = i
        while i < utf8.endIndex, utf8[i] >= 0x30 && utf8[i] <= 0x39 { utf8.formIndex(after: &i) }
        guard i > majorStart, i < utf8.endIndex, utf8[i] == 0x2E /* '.' */ else { return bare }
        let dotIdx = i
        utf8.formIndex(after: &i)
        let minorStart = i
        while i < utf8.endIndex, utf8[i] >= 0x30 && utf8[i] <= 0x39 { utf8.formIndex(after: &i) }
        guard i > minorStart, (i == utf8.endIndex || utf8[i] == 0x2D) else { return bare }
        return String(bare[..<dotIdx]) + "-" + String(bare[utf8.index(after: dotIdx)...])
    }

    static func stripEffortSuffix(_ bare: String) -> String {
        for suffix in effortSuffixes where bare.hasSuffix(suffix) {
            return String(bare.dropLast(suffix.count))
        }
        return bare
    }

    /// Strips trailing `-20YYYYMM` (`-20\d{6}`) or `-20YY-MM-DD` (`-20\d{2}-\d{2}-\d{2}`) without regex.
    static func stripDateSuffix(_ bare: String) -> String {
        let utf8 = bare.utf8
        let len = utf8.count
        @inline(__always)
        func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

        // Check `-20\d{6}` (9 bytes)
        if len > 9 {
            let start = utf8.index(utf8.endIndex, offsetBy: -9)
            let b0 = utf8[start]
            let i1 = utf8.index(after: start)
            let i2 = utf8.index(after: i1)
            if b0 == 0x2D, utf8[i1] == 0x32, utf8[i2] == 0x30 {
                var idx = utf8.index(after: i2)
                var ok = true
                for _ in 0..<6 {
                    if !isDigit(utf8[idx]) { ok = false; break }
                    utf8.formIndex(after: &idx)
                }
                if ok { return String(bare[..<start]) }
            }
        }
        // Check `-20\d{2}-\d{2}-\d{2}` (11 bytes)
        if len > 11 {
            let start = utf8.index(utf8.endIndex, offsetBy: -11)
            var idx = start
            func next() -> UInt8 {
                let v = utf8[idx]
                utf8.formIndex(after: &idx)
                return v
            }
            if next() == 0x2D, next() == 0x32, next() == 0x30,
               isDigit(next()), isDigit(next()),
               next() == 0x2D, isDigit(next()), isDigit(next()),
               next() == 0x2D, isDigit(next()), isDigit(next()) {
                return String(bare[..<start])
            }
        }
        return bare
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
