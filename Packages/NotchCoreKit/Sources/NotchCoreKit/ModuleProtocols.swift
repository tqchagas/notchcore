import SwiftUI

public enum PermissionKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case camera
    case accessibility
    case automation
    case calendar

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .camera: return "Camera"
        case .accessibility: return "Accessibility"
        case .automation: return "Automation"
        case .calendar: return "Calendar"
        }
    }
}

public enum ModuleState: Equatable, Sendable {
    case stopped
    case running
    case needsPermission(PermissionKind)
    case degraded(reason: String)
}

@MainActor
public protocol NotchModule: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var iconSystemName: String { get }
    var requiredPermissions: [PermissionKind] { get }
    var state: ModuleState { get }
    var isEnabledByDefault: Bool { get }

    func start() async
    func stop() async
}

public enum LiveActivityPriority: Int, Comparable, Codable, Sendable {
    case media = 30
    case runningShell = 50
    case activeAgent = 60
    case alert = 80
    case criticalApproval = 100

    public static func < (lhs: LiveActivityPriority, rhs: LiveActivityPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum NotchToastTrailingStyle: Equatable, Sendable {
    case chevron
    case batteryRing(percent: Int)
    case checkmarkRing
}

public struct NotchToast: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let iconSystemName: String
    public let accentColorName: String
    public let targetTabID: String?
    public let duration: TimeInterval
    public let trailingStyle: NotchToastTrailingStyle
    public let subtitleAboveTitle: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String? = nil,
        iconSystemName: String,
        accentColorName: String = "accent",
        targetTabID: String? = nil,
        duration: TimeInterval = 2.8,
        trailingStyle: NotchToastTrailingStyle = .chevron,
        subtitleAboveTitle: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.iconSystemName = iconSystemName
        self.accentColorName = accentColorName
        self.targetTabID = targetTabID
        self.duration = duration
        self.trailingStyle = trailingStyle
        self.subtitleAboveTitle = subtitleAboveTitle
    }
}

public enum LiveActivityTrailingAccessory: Equatable, Sendable {
    case auto
    case battery(percent: Int, isCharging: Bool)
    case text(String)
}

public struct LiveActivityItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let moduleID: String
    public let title: String
    public let subtitle: String?
    public let iconSystemName: String
    public let accentColorName: String
    public let priority: LiveActivityPriority
    public let isAnimated: Bool
    public let artworkData: Data?
    public let expiresAt: Date?
    public let createdAt: Date
    public let trailingAccessory: LiveActivityTrailingAccessory
    public let compactTitleHidden: Bool

    public init(
        id: String,
        moduleID: String,
        title: String,
        subtitle: String? = nil,
        iconSystemName: String,
        accentColorName: String = "accent",
        priority: LiveActivityPriority,
        isAnimated: Bool = false,
        artworkData: Data? = nil,
        expiresAt: Date? = nil,
        createdAt: Date = Date(),
        trailingAccessory: LiveActivityTrailingAccessory = .auto,
        compactTitleHidden: Bool = false
    ) {
        self.id = id
        self.moduleID = moduleID
        self.title = title
        self.subtitle = subtitle
        self.iconSystemName = iconSystemName
        self.accentColorName = accentColorName
        self.priority = priority
        self.isAnimated = isAnimated
        self.artworkData = artworkData
        self.expiresAt = expiresAt
        self.createdAt = createdAt
        self.trailingAccessory = trailingAccessory
        self.compactTitleHidden = compactTitleHidden
    }
}

@MainActor
public protocol LiveActivityProvider: NotchModule {
    var activitiesStream: AsyncStream<[LiveActivityItem]> { get }
}

@MainActor
public protocol ToastProvider: NotchModule {
    var toastStream: AsyncStream<NotchToast> { get }
}

@MainActor
public protocol PeekContentProvider: NotchModule {
    func makePeekView(for activityID: String) -> AnyView?
}

public struct OverlayRequest: Identifiable, Sendable {
    public let id: String
    public let moduleID: String
    public let priority: LiveActivityPriority
    public let requiresKeyFocus: Bool
    public let viewFactory: @MainActor @Sendable () -> AnyView

    public init(
        id: String,
        moduleID: String,
        priority: LiveActivityPriority,
        requiresKeyFocus: Bool = false,
        viewFactory: @escaping @MainActor @Sendable () -> AnyView
    ) {
        self.id = id
        self.moduleID = moduleID
        self.priority = priority
        self.requiresKeyFocus = requiresKeyFocus
        self.viewFactory = viewFactory
    }
}

@MainActor
public protocol InteractiveOverlayProvider: NotchModule {
    var overlayStream: AsyncStream<OverlayRequest?> { get }
}

public enum HomeCardSize: String, Codable, Sendable {
    case compact
    case wide
}

@MainActor
public protocol HomeCardProvider: NotchModule {
    var defaultCardOrder: Int { get }
    var cardSize: HomeCardSize { get }
    func makeHomeCardView() -> AnyView
}

@MainActor
public protocol NotchTabProvider: NotchModule {
    var tabID: String { get }
    var tabTitle: String { get }
    var tabIcon: String { get }
    var defaultTabOrder: Int { get }
    var requiresKeyFocus: Bool { get }
    func makeTabView() -> AnyView
}

public enum SharedTabHost: String, CaseIterable, Sendable {
    case ai
}

@MainActor
public protocol NotchTabSectionProvider: NotchModule {
    var targetTab: SharedTabHost { get }
    var defaultSectionOrder: Int { get }
    func makeSectionView() -> AnyView
}

public struct HeaderQuickAction: Identifiable, Sendable {
    public let id: String
    public let iconSystemName: String
    public let helpText: String
    public let isActive: Bool
    public let activeAccentName: String
    public let action: @MainActor @Sendable () -> Void

    public init(
        id: String,
        iconSystemName: String,
        helpText: String,
        isActive: Bool,
        activeAccentName: String = "orange",
        action: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.iconSystemName = iconSystemName
        self.helpText = helpText
        self.isActive = isActive
        self.activeAccentName = activeAccentName
        self.action = action
    }
}

@MainActor
public protocol HeaderQuickActionProvider: NotchModule {
    var headerActionOrder: Int { get }
    func currentHeaderAction() -> HeaderQuickAction
}

@MainActor
public protocol SettingsSectionProvider: NotchModule {
    var settingsOrder: Int { get }
    func makeSettingsView() -> AnyView
}

public struct HeaderQuotaBadge: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let percent: Int
    public let ratio: Double

    public init(id: String, label: String, percent: Int, ratio: Double) {
        self.id = id
        self.label = label
        self.percent = percent
        self.ratio = ratio
    }
}

@MainActor
public protocol HeaderQuotaBadgeProvider: NotchModule {
    func currentHeaderQuotaBadges() -> [HeaderQuotaBadge]
}

@MainActor
public protocol TabAttentionProvider: NotchModule {
    var attentionTabID: String { get }
    var hasAttentionNeeded: Bool { get }
}
