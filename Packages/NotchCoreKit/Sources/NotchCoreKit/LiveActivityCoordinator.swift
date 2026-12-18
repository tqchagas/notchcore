import Foundation

@MainActor
@Observable
public final class LiveActivityCoordinator {
    public var maxVisibleSlots: Int
    private var itemsByModule: [String: [LiveActivityItem]] = [:]
    private var overlaysByModule: [String: OverlayRequest] = [:]

    public private(set) var visibleActivities: [LiveActivityItem] = []
    public private(set) var activeOverlay: OverlayRequest?

    public init(maxVisibleSlots: Int = 3) {
        self.maxVisibleSlots = max(1, maxVisibleSlots)
    }

    public func updateActivities(_ items: [LiveActivityItem], for moduleID: String, now: Date = Date()) {
        itemsByModule[moduleID] = items
        recompute(now: now)
    }

    public func updateOverlay(_ request: OverlayRequest?, for moduleID: String) {
        if let request {
            overlaysByModule[moduleID] = request
        } else {
            overlaysByModule.removeValue(forKey: moduleID)
        }
        recomputeOverlay()
    }

    public func pruneExpired(now: Date = Date()) {
        var changed = false
        for (moduleID, items) in itemsByModule {
            let filtered = items.filter { item in
                guard let expiresAt = item.expiresAt else { return true }
                return expiresAt > now
            }
            if filtered.count != items.count {
                itemsByModule[moduleID] = filtered
                changed = true
            }
        }
        if changed {
            recompute(now: now)
        }
    }

    public func clearModule(_ moduleID: String) {
        itemsByModule.removeValue(forKey: moduleID)
        overlaysByModule.removeValue(forKey: moduleID)
        recompute(now: Date())
        recomputeOverlay()
    }

    private func recompute(now: Date) {
        let all = itemsByModule.values
            .flatMap { $0 }
            .filter { item in
                guard let expiresAt = item.expiresAt else { return true }
                return expiresAt > now
            }

        let sorted = all.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id < rhs.id
        }

        visibleActivities = Array(sorted.prefix(maxVisibleSlots))
    }

    private func recomputeOverlay() {
        activeOverlay = overlaysByModule.values.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            return lhs.id < rhs.id
        }.first
    }
}
