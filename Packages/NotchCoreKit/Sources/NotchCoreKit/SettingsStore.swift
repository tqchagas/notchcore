import Foundation

public enum NotchAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case black
    case liquidGlass

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .black: return "Black"
        case .liquidGlass: return "Liquid Glass"
        }
    }
}

public enum NotchAccentPreset: String, CaseIterable, Identifiable, Sendable {
    case mint
    case purple
    case blue
    case amber
    case rose
    case white

    public var id: String { rawValue }
    public var displayName: String {
        rawValue.capitalized
    }
}

@MainActor
@Observable
public final class SettingsStore {
    private let defaults: UserDefaults

    public var appearanceMode: NotchAppearanceMode {
        didSet { defaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode) }
    }
    public var accentPreset: NotchAccentPreset {
        didSet { defaults.set(accentPreset.rawValue, forKey: Keys.accentPreset) }
    }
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
    public var hideInFullscreen: Bool {
        didSet { defaults.set(hideInFullscreen, forKey: Keys.hideInFullscreen) }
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
        didSet {
            let clamped = max(1, maxVisibleLiveActivitySlots)
            if maxVisibleLiveActivitySlots != clamped {
                maxVisibleLiveActivitySlots = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.maxVisibleLiveActivitySlots)
            onMaxVisibleSlotsChanged?(clamped)
        }
    }
    @ObservationIgnored public var onMaxVisibleSlotsChanged: ((Int) -> Void)?
    private var moduleEnabledOverrides: [String: Bool] = [:]
    private var moduleEnableRevision: Int = 0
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
        static let appearanceMode = "notchcore.shell.appearanceMode"
        static let accentPreset = "notchcore.shell.accentPreset"
        static let expandedWidth = "notchcore.shell.expandedWidth"
        static let expandedHeight = "notchcore.shell.expandedHeight"
        static let virtualPillWidth = "notchcore.shell.virtualPillWidth"
        static let virtualPillVerticalOffset = "notchcore.shell.virtualPillVerticalOffset"
        static let hideInFullscreen = "notchcore.shell.hideInFullscreen"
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
        self.appearanceMode = NotchAppearanceMode(rawValue: defaults.string(forKey: Keys.appearanceMode) ?? "") ?? .black
        self.accentPreset = NotchAccentPreset(rawValue: defaults.string(forKey: Keys.accentPreset) ?? "") ?? .mint
        self.expandedWidth = max(840, defaults.object(forKey: Keys.expandedWidth) as? Double ?? 860)
        self.expandedHeight = max(360, defaults.object(forKey: Keys.expandedHeight) as? Double ?? 370)
        self.virtualPillWidth = defaults.object(forKey: Keys.virtualPillWidth) as? Double ?? 210
        self.virtualPillVerticalOffset = defaults.object(forKey: Keys.virtualPillVerticalOffset) as? Double ?? 6
        self.hideInFullscreen = defaults.object(forKey: Keys.hideInFullscreen) as? Bool ?? true
        self.hideVirtualPillInFullscreen = defaults.object(forKey: Keys.hideVirtualPillInFullscreen) as? Bool ?? true
        self.hideFromScreenCapture = defaults.object(forKey: Keys.hideFromScreenCapture) as? Bool ?? false
        self.hoverToOpenEnabled = defaults.object(forKey: Keys.hoverToOpenEnabled) as? Bool ?? true
        self.autoCollapseOnOutsideClick = defaults.object(forKey: Keys.autoCollapseOnOutsideClick) as? Bool ?? true
        self.maxVisibleLiveActivitySlots = defaults.object(forKey: Keys.maxVisibleLiveActivitySlots) as? Int ?? 3
        self.targetDisplayID = UInt32(defaults.integer(forKey: Keys.targetDisplayID))
        var order = defaults.stringArray(forKey: Keys.aiProviderOrder) ?? ["antigravity", "codex", "claude"]
        let removedProviders: Set<String> = ["gemini", "cursor", "copilot"]
        order.removeAll { removedProviders.contains($0) }
        if !order.contains("antigravity") {
            order.insert("antigravity", at: 0)
        }
        self.aiProviderOrder = order
        self.hiddenAIProviders = Set(defaults.stringArray(forKey: Keys.hiddenAIProviders) ?? [])
        self.hiddenHomeCards = Set(defaults.stringArray(forKey: Keys.hiddenHomeCards) ?? ["keep-awake", "keyboard-cleaning", "shell-activity"])
    }

    public func isModuleEnabled(_ moduleID: String, defaultValue: Bool) -> Bool {
        _ = moduleEnableRevision
        if let cached = moduleEnabledOverrides[moduleID] {
            return cached
        }
        let key = "notchcore.module.\(moduleID).enabled"
        if defaults.object(forKey: key) == nil {
            return defaultValue
        }
        return defaults.bool(forKey: key)
    }

    public func setModuleEnabled(_ moduleID: String, enabled: Bool) {
        defaults.set(enabled, forKey: "notchcore.module.\(moduleID).enabled")
        moduleEnabledOverrides[moduleID] = enabled
        moduleEnableRevision &+= 1
    }
}
