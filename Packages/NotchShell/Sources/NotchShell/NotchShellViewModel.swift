import AppKit
import Combine
import NotchCoreKit
import SwiftUI

public enum NotchPresentationState: Equatable, Sendable {
    case collapsed
    case peek
    case expanded
}

@MainActor
@Observable
public final class NotchShellViewModel {
    public let registry: ModuleRegistry
    public let detachManager = MenuBarDetachManager()
    public var presentation: NotchPresentationState = .collapsed
    public var selectedTabID: String = "home"
    public var isPinnedOpen: Bool = false
    public var hoverTargetActivityID: String?
    public var previousFrontmostApp: NSRunningApplication?
    public var displayMetrics: NotchDisplayMetrics = NotchDisplayMetrics(
        screenFrame: NSRect(x: 0, y: 0, width: 1512, height: 982),
        hasHardwareNotch: true,
        hardwareNotchWidth: 185,
        hardwareNotchHeight: 32,
        maxCollapsedWidth: 520,
        topInset: 0
    )

    public init(registry: ModuleRegistry) {
        self.registry = registry
    }

    public func availableTabIDs() -> [String] {
        var ids = ["home", "ai", "tools"]
        let preferredOrder = ["clipboard", "terminal", "processes", "shelf"]
        let enabledTabIDs = registry.tabs.map(\.tabID)
        for id in preferredOrder where enabledTabIDs.contains(id) {
            ids.append(id)
        }
        for id in enabledTabIDs where !ids.contains(id) {
            ids.append(id)
        }
        ids.append("settings")
        return ids
    }

    public func isTabAvailable(_ tabID: String) -> Bool {
        switch tabID {
        case "home", "ai", "tools", "settings":
            return true
        default:
            return registry.tabs.contains(where: { $0.tabID == tabID })
        }
    }

    public func selectTabByIndex(_ oneBasedIndex: Int) {
        let ids = availableTabIDs()
        let idx = oneBasedIndex - 1
        guard idx >= 0 && idx < ids.count else { return }
        selectedTabID = ids[idx]
    }

    public func stepTab(delta: Int) {
        let ids = availableTabIDs()
        guard let currentIndex = ids.firstIndex(of: selectedTabID) else { return }
        let nextIndex = (currentIndex + delta + ids.count) % ids.count
        selectedTabID = ids[nextIndex]
    }

    public var currentTabRequiresKeyFocus: Bool {
        if presentation != .expanded,
           let overlay = registry.liveActivities.activeOverlay,
           overlay.requiresKeyFocus {
            return true
        }
        guard presentation == .expanded else { return false }
        if selectedTabID == "tools" || selectedTabID == "settings" { return true }
        return registry.tabs.first(where: { $0.tabID == selectedTabID })?.requiresKeyFocus ?? false
    }
}
