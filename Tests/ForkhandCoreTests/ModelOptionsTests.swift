import XCTest
@testable import ForkhandCore

final class ModelOptionsTests: XCTestCase {
    func testClaudeIdsAreReadWhateverTheirSpelling() {
        XCTAssertEqual(ClaudeVersion("claude-sonnet-5-5")?.key, "sonnet-5-5")
        XCTAssertEqual(ClaudeVersion("cc.anthropic/claude-sonnet-5-5")?.key, "sonnet-5-5")
        XCTAssertEqual(ClaudeVersion("claude-4-opus")?.key, "opus-4")
        XCTAssertEqual(ClaudeVersion("claude-3.7-sonnet-latest")?.key, "sonnet-3-7")
        XCTAssertEqual(ClaudeVersion("claude-sonnet-4-5-20250929")?.key, "sonnet-4-5", "a date is not a version")
        XCTAssertEqual(ClaudeVersion("sonnet")?.key, "sonnet")
        XCTAssertNil(ClaudeVersion("opus-mt-en-de"), "not Claude")
        XCTAssertNil(ClaudeVersion("gpt-5.5"))
    }

    func testPricesAreFormattedWithoutNoise() {
        XCTAssertEqual(ModelPrice.format(3), "$3")
        XCTAssertEqual(ModelPrice.format(0.3), "$0.30")
        XCTAssertEqual(ModelPrice.format(0.125), "$0.125")
        XCTAssertEqual(ModelPrice.format(16.462387), "$16.46")
        XCTAssertEqual(ModelPrice.format(0.01), "$0.01")
        XCTAssertEqual(ModelPrice.format(0), "free")
        XCTAssertEqual(ModelPrice.format(nil), "—")
    }

    func testListedClaudePricesAreAnthropicsOwn() {
        let p = ModelPricing.zen("claude-sonnet-5-5")
        XCTAssertEqual(p?.input, 2); XCTAssertEqual(p?.output, 10); XCTAssertEqual(p?.cacheRead, 0.10); XCTAssertEqual(p?.cacheWrite, 2.5)
        XCTAssertEqual(p?.basis, .published)
        XCTAssertEqual(ModelPricing.zen("claude-haiku-5-5")?.tiered, true)
        XCTAssertNil(ModelPricing.zen("gpt-5.5"))
    }

    func testAnExchangePriceKeepsTheListProportionsAndSaysItIsAnEstimate() throws {
        // The exchange charges 2x the list output price for sonnet-4-5 ($15 -> $30): everything else doubles with it.
        let p = try XCTUnwrap(ModelPricing.exchange("claude-sonnet-4-5", output: 30))
        XCTAssertEqual(p.input, 6); XCTAssertEqual(p.output, 30); XCTAssertEqual(p.cacheRead ?? 0, 0.6, accuracy: 1e-9)
        XCTAssertEqual(p.basis, .estimated)
        // A Claude model off the list uses Anthropic's multipliers: input is a fifth of output, a cache hit a tenth of input.
        let q = try XCTUnwrap(ModelPricing.exchange("claude-3.7-sonnet-latest", output: 15))
        XCTAssertEqual(q.input ?? 0, 3, accuracy: 1e-9); XCTAssertEqual(q.cacheRead ?? 0, 0.3, accuracy: 1e-9); XCTAssertEqual(q.cacheWrite ?? 0, 3.75, accuracy: 1e-9)
        // Any other model: only the output price is known, and it says so.
        let r = try XCTUnwrap(ModelPricing.exchange("aion-3.0", output: 2.5))
        XCTAssertNil(r.input); XCTAssertEqual(r.output, 2.5); XCTAssertEqual(r.basis, .outputOnly)
        XCTAssertNil(ModelPricing.exchange("aion-3.0", output: nil))
    }

    private func sample() -> [ModelOption] {
        let liquid = [
            ModelInfo(id: "liquid.auto", isRouter: true),
            ModelInfo(id: "claude-sonnet-4-5", creator: "Anthropic", outputPrice: 30, supportsTools: true),
            ModelInfo(id: "claude-sonnet-5-5", creator: "Anthropic", outputPrice: 12, supportsTools: true),
            ModelInfo(id: "claude-haiku-4-5", creator: "Anthropic", outputPrice: 6),
            ModelInfo(id: "aion-3.0", creator: "Aion", outputPrice: 2.5, supportsTools: false),
            ModelInfo(id: "flux-pro", modality: "image"),
        ]
        return ModelOptions.make(liquid: liquid, liquidFallback: "x", zen: [ModelInfo(id: "claude-opus-4-5"), ModelInfo(id: "claude-opus-5-5"), ModelInfo(id: "gpt-5.5")])
    }

    func testTheNewestOfEachClaudeFamilyIsAdvisedAndOnlyThat() {
        let o = sample()
        func advice(_ s: AgentChoice.Source, _ m: String) -> ModelOption.Advice? { o.first { $0.source == s && $0.model == m }?.advice }
        XCTAssertEqual(advice(.liquid, "claude-sonnet-5-5"), .recommended)
        XCTAssertNil(advice(.liquid, "claude-sonnet-4-5"), "an older Sonnet is not recommended")
        XCTAssertEqual(advice(.liquid, "claude-haiku-4-5"), .fast)
        XCTAssertEqual(advice(.opencode, "claude-opus-5-5"), .mostCapable)
        XCTAssertNil(advice(.opencode, "claude-opus-4-5"))
        XCTAssertEqual(advice(.liquid, "liquid.auto"), .router)
        XCTAssertEqual(advice(.claude, "sonnet"), .recommended)
        XCTAssertNil(advice(.liquid, "aion-3.0"), "no advice about models the jobs were not tested with")
    }

    func testListsHoldOnlyWhatAnAgentCanUse() {
        let o = sample()
        XCTAssertFalse(o.contains { $0.model == "flux-pro" }, "an image model is not a text model")
        XCTAssertFalse(o.contains { $0.source == .opencode && $0.model == "gpt-5.5" }, "Zen models the claude command cannot drive are left out")
        XCTAssertTrue(o.first { $0.source == .claude }?.price?.basis == .included)
    }

    func testSearchNeedsEveryWordAndPutsNameMatchesFirst() {
        let o = sample()
        XCTAssertEqual(ModelOptions.search(o, query: "sonnet 5").map(\.model).first, "claude-sonnet-5-5")
        XCTAssertTrue(ModelOptions.search(o, query: "aion").allSatisfy { $0.model == "aion-3.0" })
        XCTAssertFalse(ModelOptions.search(o, query: "anthropic fast").isEmpty, "maker and advice are searchable")
        XCTAssertTrue(ModelOptions.search(o, query: "nonexistent").isEmpty)
        XCTAssertEqual(ModelOptions.search(o, query: "  ").count, o.count, "an empty query is everything")
        XCTAssertEqual(ModelOptions.search(o, query: "recommended").first?.advice, .recommended)
    }

    func testOnlyAnExactClaudeIdGetsAFriendlyName() {
        XCTAssertEqual(ModelOptions.displayName("claude-sonnet-5-5", nil), "Claude Sonnet 5.5")
        XCTAssertEqual(ModelOptions.displayName("cc.anthropic/claude-opus-5-5", nil), "Claude Opus 5.5")
        XCTAssertEqual(ModelOptions.displayName("claude-4-sonnet", nil), "Claude Sonnet 4")
        XCTAssertEqual(ModelOptions.displayName("sonnet", nil), "Claude Sonnet")
        XCTAssertEqual(ModelOptions.displayName("claude-sonnet-5:thinking", nil), "claude-sonnet-5:thinking", "a variant keeps its id")
        XCTAssertEqual(ModelOptions.displayName("claude-sonnet-latest", nil), "claude-sonnet-latest")
        XCTAssertEqual(ModelOptions.displayName("claude-sonnet-4-5-20250929", nil), "claude-sonnet-4-5-20250929")
        XCTAssertEqual(ModelOptions.displayName("aion-3.0", nil), "aion-3.0")
        XCTAssertEqual(ModelOptions.displayName("x", "Given Name"), "Given Name")
    }

    func testSuggestedIsTheRecommendedModelOfEachAccount() {
        let s = ModelOptions.suggested(sample())
        XCTAssertTrue(s.allSatisfy { $0.advice == .recommended })
        XCTAssertEqual(Set(s.map(\.source)), [.claude, .liquid], "one per account that has a Sonnet")
        let liquid = sample().filter { $0.source == .liquid }
        XCTAssertEqual(ModelOptions.advisedFirst(liquid).first?.advice, .recommended, "advised models lead their account")
        XCTAssertEqual(ModelOptions.advisedFirst(liquid).map(\.model).filter { $0.hasPrefix("claude") }.count, 3)
    }
}
