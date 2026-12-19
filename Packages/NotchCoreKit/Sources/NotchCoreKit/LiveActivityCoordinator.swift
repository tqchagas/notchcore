import Foundation

@MainActor
@Observable
public final class LiveActivityCoordinator {
    public var maxVisibleSlots: Int {
        didSet {
            let clamped = max(1, maxVisibleSlots)
            if maxVisibleSlots != clamped {
                maxVisibleSlots = clamped
                return
            }
            recompute(now: Date())
        }
    }
    private var itemsByModule: [String: [LiveActivityItem]] = [:]
    private var overlaysByModule: [String: OverlayRequest] = [:]

    public private(set) var visibleActivities: [LiveActivityItem] = []
    public private(set) var activeOverlay: OverlayRequest?
    public private(set) var activeToast: NotchToast?
    @ObservationIgnored private nonisolated(unsafe) var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var expirationTask: Task<Void, Never>?
    private var isToastHovered: Bool = false

    public init(maxVisibleSlots: Int = 3) {
        self.maxVisibleSlots = max(1, maxVisibleSlots)
    }

    deinit {
        toastDismissTask?.cancel()
        expirationTask?.cancel()
    }

    public func presentToast(_ toast: NotchToast) {
        toastDismissTask?.cancel()
        activeToast = toast
        if !isToastHovered {
            scheduleToastDismiss(toastID: toast.id, delay: max(0.8, toast.duration))
        }
    }

    public func setToastHovered(_ hovered: Bool) {
        isToastHovered = hovered
        guard let current = activeToast else { return }
        if hovered {
            toastDismissTask?.cancel()
            toastDismissTask = nil
        } else {
            scheduleToastDismiss(toastID: current.id, delay: 1.0)
        }
    }

    private func scheduleToastDismiss(toastID: String, delay: TimeInterval) {
        toastDismissTask?.cancel()
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            if self.activeToast?.id == toastID && !self.isToastHovered {
                self.activeToast = nil
            }
        }
    }

    public func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        isToastHovered = false
        activeToast = nil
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
        } else {
            scheduleNextExpiration(now: now)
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
        scheduleNextExpiration(now: now)
    }

    private func scheduleNextExpiration(now: Date) {
        expirationTask?.cancel()
        expirationTask = nil
        let earliest = itemsByModule.values
            .flatMap { $0 }
            .compactMap(\.expiresAt)
            .filter { $0 > now }
            .min()
        guard let earliest else { return }
        let delay = max(0.05, earliest.timeIntervalSince(now) + 0.05)
        expirationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.pruneExpired(now: Date())
        }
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
