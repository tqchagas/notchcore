import Foundation
import NotchCoreKit

public struct AIQuotaBucket: Identifiable, Equatable, Sendable {
    public let id: String
    public let group: String
    public let label: String
    public let usedRatio: Double
    public let resetCountdownText: String?
    public let isDisabled: Bool

    public init(
        id: String,
        group: String,
        label: String,
        usedRatio: Double,
        resetCountdownText: String? = nil,
        isDisabled: Bool = false
    ) {
        self.id = id
        self.group = group
        self.label = label
        self.usedRatio = min(1.0, max(0.0, usedRatio))
        self.resetCountdownText = resetCountdownText
        self.isDisabled = isDisabled
    }
}

public struct AIProviderSnapshot: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let iconSystemName: String
    public let planBadge: String?
    public let windowUsedRatio: Double // 0.0 ... 1.0
    public let windowLabel: String
    public let resetCountdownText: String?
    public let secondaryWindowUsedRatio: Double?
    public let secondaryWindowLabel: String?
    public let secondaryResetCountdownText: String?
    public let extraBuckets: [AIQuotaBucket]
    public let tokensToday: Int
    public let costTodayUSD: Double
    public let statusNote: String?

    public init(
        id: String,
        displayName: String,
        iconSystemName: String,
        planBadge: String? = nil,
        windowUsedRatio: Double,
        windowLabel: String,
        resetCountdownText: String? = nil,
        secondaryWindowUsedRatio: Double? = nil,
        secondaryWindowLabel: String? = nil,
        secondaryResetCountdownText: String? = nil,
        extraBuckets: [AIQuotaBucket] = [],
        tokensToday: Int,
        costTodayUSD: Double,
        statusNote: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.iconSystemName = iconSystemName
        self.planBadge = planBadge
        self.windowUsedRatio = min(1.0, max(0.0, windowUsedRatio))
        self.windowLabel = windowLabel
        self.resetCountdownText = resetCountdownText
        self.secondaryWindowUsedRatio = secondaryWindowUsedRatio.map { min(1.0, max(0.0, $0)) }
        self.secondaryWindowLabel = secondaryWindowLabel
        self.secondaryResetCountdownText = secondaryResetCountdownText
        self.extraBuckets = extraBuckets
        self.tokensToday = tokensToday
        self.costTodayUSD = costTodayUSD
        self.statusNote = statusNote
    }
}

public struct DailyTokenPoint: Identifiable, Equatable, Sendable {
    public let id: Date
    public let date: Date
    public let tokens: Int
    public let costUSD: Double

    public init(date: Date, tokens: Int, costUSD: Double) {
        self.id = date
        self.date = date
        self.tokens = tokens
        self.costUSD = costUSD
    }
}

@MainActor
public protocol AIUsageProvider: AnyObject {
    var providerID: String { get }
    var displayName: String { get }
    func refresh(now: Date) async -> AIProviderSnapshot
    func recentDailySeries(now: Date) -> [DailyTokenPoint]
}
