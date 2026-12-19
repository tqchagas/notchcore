import Foundation

public struct ModelPricing: Codable, Equatable, Sendable {
    public let inputPerMillionUSD: Double
    public let outputPerMillionUSD: Double
    public let cacheReadPerMillionUSD: Double
    public let cacheWritePerMillionUSD: Double

    public init(
        inputPerMillionUSD: Double,
        outputPerMillionUSD: Double,
        cacheReadPerMillionUSD: Double = 0,
        cacheWritePerMillionUSD: Double = 0
    ) {
        self.inputPerMillionUSD = inputPerMillionUSD
        self.outputPerMillionUSD = outputPerMillionUSD
        self.cacheReadPerMillionUSD = cacheReadPerMillionUSD
        self.cacheWritePerMillionUSD = cacheWritePerMillionUSD
    }
}

public struct TokenUsageRecord: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let model: String
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int

    public init(
        timestamp: Date = Date(),
        model: String,
        inputTokens: Int,
        outputTokens: Int,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0
    ) {
        self.timestamp = timestamp
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
    }

    public var totalTokens: Int {
        inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens
    }
}

public struct ModelPricingCatalog: Sendable {
    public static let `default` = ModelPricingCatalog()

    private let pricesByPrefix: [(prefix: String, pricing: ModelPricing)] = [
        ("claude-opus-4", ModelPricing(inputPerMillionUSD: 15.0, outputPerMillionUSD: 75.0, cacheReadPerMillionUSD: 1.5, cacheWritePerMillionUSD: 18.75)),
        ("claude-sonnet-4", ModelPricing(inputPerMillionUSD: 3.0, outputPerMillionUSD: 15.0, cacheReadPerMillionUSD: 0.3, cacheWritePerMillionUSD: 3.75)),
        ("claude-3-5-sonnet", ModelPricing(inputPerMillionUSD: 3.0, outputPerMillionUSD: 15.0, cacheReadPerMillionUSD: 0.3, cacheWritePerMillionUSD: 3.75)),
        ("claude-3-5-haiku", ModelPricing(inputPerMillionUSD: 0.8, outputPerMillionUSD: 4.0, cacheReadPerMillionUSD: 0.08, cacheWritePerMillionUSD: 1.0)),
        ("claude-haiku-4", ModelPricing(inputPerMillionUSD: 0.8, outputPerMillionUSD: 4.0, cacheReadPerMillionUSD: 0.08, cacheWritePerMillionUSD: 1.0)),
        ("gpt-5-codex", ModelPricing(inputPerMillionUSD: 1.5, outputPerMillionUSD: 6.0, cacheReadPerMillionUSD: 0.375)),
        ("gpt-5", ModelPricing(inputPerMillionUSD: 1.25, outputPerMillionUSD: 10.0, cacheReadPerMillionUSD: 0.125)),
        ("gpt-4o-mini", ModelPricing(inputPerMillionUSD: 0.15, outputPerMillionUSD: 0.60, cacheReadPerMillionUSD: 0.075)),
        ("gpt-4o", ModelPricing(inputPerMillionUSD: 2.5, outputPerMillionUSD: 10.0, cacheReadPerMillionUSD: 1.25)),
        ("o4-mini", ModelPricing(inputPerMillionUSD: 1.1, outputPerMillionUSD: 4.4, cacheReadPerMillionUSD: 0.275)),
        ("o3-mini", ModelPricing(inputPerMillionUSD: 1.1, outputPerMillionUSD: 4.4, cacheReadPerMillionUSD: 0.55)),
        ("o3", ModelPricing(inputPerMillionUSD: 2.0, outputPerMillionUSD: 8.0, cacheReadPerMillionUSD: 0.5)),
        ("codex", ModelPricing(inputPerMillionUSD: 1.5, outputPerMillionUSD: 6.0, cacheReadPerMillionUSD: 0.375))
    ]

    private let fallback = ModelPricing(inputPerMillionUSD: 3.0, outputPerMillionUSD: 15.0, cacheReadPerMillionUSD: 0.3, cacheWritePerMillionUSD: 3.75)

    public init() {}

    public func pricing(for model: String) -> ModelPricing {
        let normalized = model.lowercased()
        for entry in pricesByPrefix where normalized.contains(entry.prefix) {
            return entry.pricing
        }
        return fallback
    }

    public func costUSD(for record: TokenUsageRecord) -> Double {
        let p = pricing(for: record.model)
        let inputCost = Double(record.inputTokens) / 1_000_000.0 * p.inputPerMillionUSD
        let outputCost = Double(record.outputTokens) / 1_000_000.0 * p.outputPerMillionUSD
        let cacheReadCost = Double(record.cacheReadTokens) / 1_000_000.0 * p.cacheReadPerMillionUSD
        let cacheWriteCost = Double(record.cacheWriteTokens) / 1_000_000.0 * p.cacheWritePerMillionUSD
        return inputCost + outputCost + cacheReadCost + cacheWriteCost
    }
}
