import Foundation
import NotchCoreKit

public struct AIProviderSnapshot: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let iconSystemName: String
    public let windowUsedRatio: Double // 0.0 ... 1.0
    public let windowLabel: String
    public let resetCountdownText: String?
    public let tokensToday: Int
    public let costTodayUSD: Double
    public let statusNote: String?

    public init(
        id: String,
        displayName: String,
        iconSystemName: String,
        windowUsedRatio: Double,
        windowLabel: String,
        resetCountdownText: String? = nil,
        tokensToday: Int,
        costTodayUSD: Double,
        statusNote: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.iconSystemName = iconSystemName
        self.windowUsedRatio = min(1.0, max(0.0, windowUsedRatio))
        self.windowLabel = windowLabel
        self.resetCountdownText = resetCountdownText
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
