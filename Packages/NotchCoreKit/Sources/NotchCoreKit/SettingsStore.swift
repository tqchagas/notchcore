import Foundation

@MainActor
@Observable
public final class SettingsStore {
    private let defaults: UserDefaults

    public var expandedWidth: Double {
        didSet { defaults.set(expandedWidth, forKey: Keys.expandedWidth) }
    }
    public var expandedHeight: Double {
        didSet { defaults.set(expandedHeight, forKey: Keys.expandedHeight) }
    }
    public var virtualPillWidth: Double {
        didSet { defaults.set(virtualPillWidth, forKey: Keys.virtualPillWidth) }
    }
    public var virtualPillVerticalOffset: Double {
        didSet { defaults.set(virtualPillVerticalOffset, forKey: Keys.virtualPillVerticalOffset) }
    }
    public var hideVirtualPillInFullscreen: Bool {
        didSet { defaults.set(hideVirtualPillInFullscreen, forKey: Keys.hideVirtualPillInFullscreen) }
    }
    public var hideFromScreenCapture: Bool {
        didSet { defaults.set(hideFromScreenCapture, forKey: Keys.hideFromScreenCapture) }
    }
    public var hoverToOpenEnabled: Bool {
        didSet { defaults.set(hoverToOpenEnabled, forKey: Keys.hoverToOpenEnabled) }
    }
    public var autoCollapseOnOutsideClick: Bool {
        didSet { defaults.set(autoCollapseOnOutsideClick, forKey: Keys.autoCollapseOnOutsideClick) }
    }
    public var maxVisibleLiveActivitySlots: Int {
        didSet { defaults.set(maxVisibleLiveActivitySlots, forKey: Keys.maxVisibleLiveActivitySlots) }
    }
    public var targetDisplayID: UInt32 {
        didSet { defaults.set(Int(targetDisplayID), forKey: Keys.targetDisplayID) }
    }
    public var aiProviderOrder: [String] {
        didSet { defaults.set(aiProviderOrder, forKey: Keys.aiProviderOrder) }
    }
    public var hiddenAIProviders: Set<String> {
        didSet { defaults.set(Array(hiddenAIProviders), forKey: Keys.hiddenAIProviders) }
    }
    public var hiddenHomeCards: Set<String> {
        didSet { defaults.set(Array(hiddenHomeCards), forKey: Keys.hiddenHomeCards) }
    }

    private enum Keys {
        static let expandedWidth = "notchcore.shell.expandedWidth"
        static let expandedHeight = "notchcore.shell.expandedHeight"
        static let virtualPillWidth = "notchcore.shell.virtualPillWidth"
        static let virtualPillVerticalOffset = "notchcore.shell.virtualPillVerticalOffset"
        static let hideVirtualPillInFullscreen = "notchcore.shell.hideVirtualPillInFullscreen"
        static let hideFromScreenCapture = "notchcore.shell.hideFromScreenCapture"
        static let hoverToOpenEnabled = "notchcore.shell.hoverToOpenEnabled"
        static let autoCollapseOnOutsideClick = "notchcore.shell.autoCollapseOnOutsideClick"
        static let maxVisibleLiveActivitySlots = "notchcore.shell.maxVisibleLiveActivitySlots"
        static let targetDisplayID = "notchcore.shell.targetDisplayID"
        static let aiProviderOrder = "notchcore.ai.providerOrder"
        static let hiddenAIProviders = "notchcore.ai.hiddenProviders"
        static let hiddenHomeCards = "notchcore.home.hiddenCards"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.expandedWidth = max(840, defaults.object(forKey: Keys.expandedWidth) as? Double ?? 840)
        self.expandedHeight = max(410, defaults.object(forKey: Keys.expandedHeight) as? Double ?? 410)
        self.virtualPillWidth = defaults.object(forKey: Keys.virtualPillWidth) as? Double ?? 210
        self.virtualPillVerticalOffset = defaults.object(forKey: Keys.virtualPillVerticalOffset) as? Double ?? 6
        self.hideVirtualPillInFullscreen = defaults.object(forKey: Keys.hideVirtualPillInFullscreen) as? Bool ?? false
        self.hideFromScreenCapture = defaults.object(forKey: Keys.hideFromScreenCapture) as? Bool ?? false
        self.hoverToOpenEnabled = defaults.object(forKey: Keys.hoverToOpenEnabled) as? Bool ?? true
        self.autoCollapseOnOutsideClick = defaults.object(forKey: Keys.autoCollapseOnOutsideClick) as? Bool ?? true
        self.maxVisibleLiveActivitySlots = defaults.object(forKey: Keys.maxVisibleLiveActivitySlots) as? Int ?? 3
        self.targetDisplayID = UInt32(defaults.integer(forKey: Keys.targetDisplayID))
        var order = defaults.stringArray(forKey: Keys.aiProviderOrder) ?? ["claude", "codex", "gemini", "cursor", "copilot"]
        if !order.contains("gemini") {
            let insertIdx = min(2, order.count)
            order.insert("gemini", at: insertIdx)
        }
        self.aiProviderOrder = order
        self.hiddenAIProviders = Set(defaults.stringArray(forKey: Keys.hiddenAIProviders) ?? [])
        self.hiddenHomeCards = Set(defaults.stringArray(forKey: Keys.hiddenHomeCards) ?? ["keep-awake", "keyboard-cleaning", "shell-activity"])
    }

    public func isModuleEnabled(_ moduleID: String, defaultValue: Bool) -> Bool {
        let key = "notchcore.module.\(moduleID).enabled"
        if defaults.object(forKey: key) == nil {
            return defaultValue
        }
        return defaults.bool(forKey: key)
    }

    public func setModuleEnabled(_ moduleID: String, enabled: Bool) {
        defaults.set(enabled, forKey: "notchcore.module.\(moduleID).enabled")
    }
}
