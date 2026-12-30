import XCTest
@testable import SlopUsage

final class ModelPricingEngineTests: XCTestCase {
    func testBundledRatesPriceClaudeWithCacheReadAnd1hWrite() {
        let record = StatsRecord(
            provider: .claude,
            timestampMs: 1_770_000_000_000,
            model: "claude-opus-4-6",
            tokens: TokenCounts(
                uncachedInput: 1_000_000,
                cachedInput: 2_000_000,
                cacheCreation: 1_000_000,
                output: 500_000,
                reasoning: 200_000
            ),
            cacheCreation1hTokens: 400_000
        )

        let priced = ModelRateTable.bundled.price(record)
        XCTAssertEqual(priced.costSource, .modelPriced)
        // Opus 4.6 bundled: $5 input, $0.50 cache read, $6.25 5m write, $10 1h write, $25 output.
        // 1M * $5 + 2M * $0.50 + 0.6M * $6.25 + 0.4M * $10 + 0.5M * $25 = 5 + 1 + 3.75 + 4 + 12.5 = 26.25
        XCTAssertEqual(priced.costUsd, 26.25, accuracy: 0.0001)
        // Savings: 2M * ($5 - $0.50) = $9.00
        XCTAssertEqual(priced.cacheSavingsUsd ?? 0, 9.0, accuracy: 0.0001)
    }

    func testAModelOnlyResellersListCostsTheSameEveryTime() {
        let entries = (0..<20).flatMap { index in
            ["reseller-m", "gemini-3.1-pro"].map {
                #""shop\#(index + 10)/\#($0)": {"input_cost_per_token": 0.0000\#(index + 10), "output_cost_per_token": 0}"#
            }
        }
        let table = ModelRateTable.parseLiteLLM(data: Data("{\(entries.joined(separator: ","))}".utf8), source: .live)
        XCTAssertEqual(table.lookup("reseller-m")?.speeds.standard.inputCostPerToken ?? 0, 0.00001, accuracy: 1e-12, "the first by name")
        XCTAssertEqual(table.lookup("gemini-3.1-pro"), ModelRateTable.bundled.lookup("gemini-3.1-pro"), "the maker's price beats a reseller's")
    }

    func testLiteLLMParsingFirstPartyPrecedenceAliasesContextTiersAndSpeed() throws {
        let json = """
        {
          "openrouter/test-model": {
            "input_cost_per_token": 0.000010,
            "output_cost_per_token": 0.000030
          },
          "anthropic/test-model": {
            "input_cost_per_token": 0.000003,
            "output_cost_per_token": 0.000015,
            "cache_read_input_token_cost": 0.0000003,
            "cache_creation_input_token_cost": 0.00000375,
            "input_cost_per_token_above_200k_tokens": 0.000006,
            "output_cost_per_token_above_200k_tokens": 0.0000225,
            "provider_specific_entry": { "fast": 2.0 }
          },
          "anthropic/test-alias": {
            "alias_of": "anthropic/test-model"
          }
        }
        """
        let table = ModelRateTable.parseLiteLLM(data: Data(json.utf8), source: .live)
        XCTAssertEqual(table.source, .live)

        // First-party anthropic rate ($3/$15) wins over reseller openrouter ($10/$30) for bare name.
        let standard = StatsRecord(
            provider: .claude,
            timestampMs: 1_770_000_000_000,
            model: "test-model",
            tokens: TokenCounts(uncachedInput: 100_000, output: 100_000)
        )
        XCTAssertEqual(table.price(standard).costUsd, 0.3 + 1.5, accuracy: 0.0001)

        // Alias resolves cleanly.
        let alias = StatsRecord(
            provider: .claude,
            timestampMs: 1_770_000_000_000,
            model: "test-alias",
            tokens: TokenCounts(uncachedInput: 100_000, output: 100_000)
        )
        XCTAssertEqual(table.price(alias).costUsd, 1.8, accuracy: 0.0001)

        // Prompt over 200k switches to high-context tier ($6/$22.5).
        let longContext = StatsRecord(
            provider: .claude,
            timestampMs: 1_770_000_000_000,
            model: "test-model[1m]",
            tokens: TokenCounts(uncachedInput: 250_000, output: 100_000)
        )
        XCTAssertEqual(table.price(longContext).costUsd, 1.5 + 2.25, accuracy: 0.0001)

        // Fast speed doubles base rate via provider_specific_entry.fast.
        let fast = StatsRecord(
            provider: .claude,
            timestampMs: 1_770_000_000_000,
            model: "test-model",
            tokens: TokenCounts(uncachedInput: 100_000, output: 100_000),
            speed: .fast
        )
        XCTAssertEqual(table.price(fast).costUsd, 3.6, accuracy: 0.0001)
    }

    func testNormalizationHandlesDottedClaudeEffortAndSyntheticModels() {
        XCTAssertNotNil(ModelRateTable.bundled.lookup("claude-sonnet-4.5"))
        XCTAssertNotNil(ModelRateTable.bundled.lookup("claude-opus-4-6[1m]"))
        XCTAssertNotNil(ModelRateTable.bundled.lookup("gemini-3.5-flash-high"))
        XCTAssertNil(ModelRateTable.bundled.lookup("<synthetic>"))
        XCTAssertNil(ModelRateTable.bundled.lookup("opus"))
    }

    func testProviderReportedCostTakesPrecedenceWhileKeepingCacheSavings() {
        let record = StatsRecord(
            provider: .claude,
            timestampMs: 1_770_000_000_000,
            model: "claude-sonnet-4-6",
            tokens: TokenCounts(uncachedInput: 100_000, cachedInput: 1_000_000, output: 10_000),
            reportedCostUsd: 1.23
        )
        let priced = ModelRateTable.bundled.price(record)
        XCTAssertEqual(priced.costSource, .providerReported)
        XCTAssertEqual(priced.costUsd, 1.23, accuracy: 0.0001)
        XCTAssertGreaterThan(priced.cacheSavingsUsd ?? 0, 0)
    }
}
