import Foundation
import SwiftUI

@MainActor
@Observable
public final class ModuleRegistry {
    public let settings: SettingsStore
    public let permissions: PermissionCenter
    public let keychain: KeychainStore
    public let ipcBroker: LocalIPCBroker
    public let liveActivities: LiveActivityCoordinator

    public private(set) var modules: [any NotchModule] = []
    private var streamTasks: [String: [Task<Void, Never>]] = [:]

    public init(
        settings: SettingsStore = SettingsStore(),
        permissions: PermissionCenter = PermissionCenter(),
        keychain: KeychainStore = KeychainStore(),
        ipcBroker: LocalIPCBroker = LocalIPCBroker(),
        liveActivities: LiveActivityCoordinator? = nil
    ) {
        self.settings = settings
        self.permissions = permissions
        self.keychain = keychain
        self.ipcBroker = ipcBroker
        self.liveActivities = liveActivities ?? LiveActivityCoordinator(maxVisibleSlots: settings.maxVisibleLiveActivitySlots)
    }

    public func register(_ module: any NotchModule) {
        guard !modules.contains(where: { $0.id == module.id }) else { return }
        modules.append(module)
    }

    public func startAllEnabled() async {
        do {
            try await ipcBroker.start()
        } catch {
            NotchLogger.ipc.error("Failed to start IPC broker: \(error.localizedDescription, privacy: .public)")
        }

        for module in modules {
            if settings.isModuleEnabled(module.id, defaultValue: module.isEnabledByDefault) {
                await startModule(module)
            }
        }
    }

    public func setModuleEnabled(_ moduleID: String, enabled: Bool) async {
        settings.setModuleEnabled(moduleID, enabled: enabled)
        guard let module = modules.first(where: { $0.id == moduleID }) else { return }
        if enabled {
            await startModule(module)
        } else {
            await stopModule(module)
        }
    }

    public func startModule(_ module: any NotchModule) async {
        cancelTasks(for: module.id)

        var tasks: [Task<Void, Never>] = []

        if let provider = module as? any LiveActivityProvider {
            let task = Task { [weak self, weak provider] in
                guard let self, let provider else { return }
                for await items in provider.activitiesStream {
                    self.liveActivities.updateActivities(items, for: provider.id)
                }
            }
            tasks.append(task)
        }

        if let overlayProvider = module as? any InteractiveOverlayProvider {
            let task = Task { [weak self, weak overlayProvider] in
                guard let self, let overlayProvider else { return }
                for await request in overlayProvider.overlayStream {
                    self.liveActivities.updateOverlay(request, for: overlayProvider.id)
                }
            }
            tasks.append(task)
        }

        if let toastProvider = module as? any ToastProvider {
            let task = Task { [weak self, weak toastProvider] in
                guard let self, let toastProvider else { return }
                for await toast in toastProvider.toastStream {
                    self.liveActivities.presentToast(toast)
                }
            }
            tasks.append(task)
        }

        streamTasks[module.id] = tasks
        await module.start()
    }

    public func stopModule(_ module: any NotchModule) async {
        cancelTasks(for: module.id)
        await module.stop()
        liveActivities.clearModule(module.id)
    }

    private func cancelTasks(for moduleID: String) {
        streamTasks[moduleID]?.forEach { $0.cancel() }
        streamTasks.removeValue(forKey: moduleID)
    }

    public var homeCards: [any HomeCardProvider] {
        modules
            .compactMap { $0 as? any HomeCardProvider }
            .filter { settings.isModuleEnabled($0.id, defaultValue: $0.isEnabledByDefault) }
            .filter { !settings.hiddenHomeCards.contains($0.id) }
            .sorted { $0.defaultCardOrder < $1.defaultCardOrder }
    }

    public var tabs: [any NotchTabProvider] {
        modules
            .compactMap { $0 as? any NotchTabProvider }
            .filter { settings.isModuleEnabled($0.id, defaultValue: $0.isEnabledByDefault) }
            .sorted { $0.defaultTabOrder < $1.defaultTabOrder }
    }

    public func tabSections(for host: SharedTabHost) -> [any NotchTabSectionProvider] {
        modules
            .compactMap { $0 as? any NotchTabSectionProvider }
            .filter { $0.targetTab == host }
            .filter { settings.isModuleEnabled($0.id, defaultValue: $0.isEnabledByDefault) }
            .sorted { $0.defaultSectionOrder < $1.defaultSectionOrder }
    }

    public var settingsSections: [any SettingsSectionProvider] {
        modules
            .compactMap { $0 as? any SettingsSectionProvider }
            .sorted { $0.settingsOrder < $1.settingsOrder }
    }

    public var headerQuickActions: [HeaderQuickAction] {
        modules
            .compactMap { $0 as? any HeaderQuickActionProvider }
            .filter { settings.isModuleEnabled($0.id, defaultValue: $0.isEnabledByDefault) }
            .sorted { $0.headerActionOrder < $1.headerActionOrder }
            .map { $0.currentHeaderAction() }
    }

    public var headerQuotaBadges: [HeaderQuotaBadge] {
        modules
            .compactMap { $0 as? any HeaderQuotaBadgeProvider }
            .filter { settings.isModuleEnabled($0.id, defaultValue: $0.isEnabledByDefault) }
            .flatMap { $0.currentHeaderQuotaBadges() }
    }

    public func tabNeedsAttention(_ tabID: String) -> Bool {
        modules
            .compactMap { $0 as? any TabAttentionProvider }
            .contains { $0.attentionTabID == tabID && $0.hasAttentionNeeded }
    }

    public func peekView(for activity: LiveActivityItem) -> AnyView? {
        guard let provider = modules.first(where: { $0.id == activity.moduleID }) as? any PeekContentProvider else {
            return nil
        }
        return provider.makePeekView(for: activity.id)
    }
}
