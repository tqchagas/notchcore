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
    public let launchAtLogin: LaunchAtLoginManager

    public private(set) var modules: [any NotchModule] = []
    @ObservationIgnored private nonisolated(unsafe) var streamTasks: [String: [Task<Void, Never>]] = [:]

    public init(
        settings: SettingsStore = SettingsStore(),
        permissions: PermissionCenter = PermissionCenter(),
        keychain: KeychainStore = KeychainStore(),
        ipcBroker: LocalIPCBroker = LocalIPCBroker(),
        liveActivities: LiveActivityCoordinator? = nil,
        launchAtLogin: LaunchAtLoginManager = LaunchAtLoginManager()
    ) {
        self.settings = settings
        self.permissions = permissions
        self.keychain = keychain
        self.ipcBroker = ipcBroker
        self.launchAtLogin = launchAtLogin
        let coordinator = liveActivities ?? LiveActivityCoordinator(maxVisibleSlots: settings.maxVisibleLiveActivitySlots)
        self.liveActivities = coordinator
        settings.onMaxVisibleSlotsChanged = { [weak coordinator] slots in
            coordinator?.maxVisibleSlots = slots
        }
    }

    deinit {
        for tasks in streamTasks.values {
            for task in tasks {
                task.cancel()
            }
        }
    }

    public func register(_ module: any NotchModule) {
        guard !modules.contains(where: { $0.id == module.id }) else { return }
        modules.append(module)
    }

    public func startAllEnabled() async {
        let enabledIDs = modules
            .filter { settings.isModuleEnabled($0.id, defaultValue: $0.isEnabledByDefault) }
            .map(\.id)

        // Start all enabled modules concurrently so slow providers never stall IPC/hook listeners.
        let startTasks = enabledIDs.map { moduleID in
            Task { @MainActor in
                if let module = self.modules.first(where: { $0.id == moduleID }) {
                    await self.startModule(module)
                }
            }
        }
        for task in startTasks {
            await task.value
        }

        // Open the IPC Unix socket only after enabled modules have attached their event streams.
        do {
            try await ipcBroker.start()
        } catch {
            NotchLogger.ipc.error("Failed to start IPC broker: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func stopAll() async {
        for module in modules {
            await module.stop()
            liveActivities.clearModule(module.id)
        }
        for tasks in streamTasks.values {
            for task in tasks {
                task.cancel()
            }
        }
        streamTasks.removeAll()
        await ipcBroker.stop()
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
        ensureStreamTasksAttached(for: module)
        await module.start()
    }

    public func stopModule(_ module: any NotchModule) async {
        await module.stop()
        liveActivities.clearModule(module.id)
    }

    /// Keeps single-consumer AsyncStreams attached across toggle off/on cycles so re-enabling a module never reads a terminated stream.
    private func ensureStreamTasksAttached(for module: any NotchModule) {
        guard streamTasks[module.id] == nil else { return }
        var tasks: [Task<Void, Never>] = []
        let moduleID = module.id
        let defaultEnabled = module.isEnabledByDefault

        if let provider = module as? any LiveActivityProvider {
            let task = Task { [weak self, weak provider] in
                guard let self, let provider else { return }
                for await items in provider.activitiesStream {
                    guard self.settings.isModuleEnabled(moduleID, defaultValue: defaultEnabled) else { continue }
                    self.liveActivities.updateActivities(items, for: provider.id)
                }
            }
            tasks.append(task)
        }

        if let overlayProvider = module as? any InteractiveOverlayProvider {
            let task = Task { [weak self, weak overlayProvider] in
                guard let self, let overlayProvider else { return }
                for await request in overlayProvider.overlayStream {
                    guard self.settings.isModuleEnabled(moduleID, defaultValue: defaultEnabled) else { continue }
                    self.liveActivities.updateOverlay(request, for: overlayProvider.id)
                }
            }
            tasks.append(task)
        }

        if let toastProvider = module as? any ToastProvider {
            let task = Task { [weak self, weak toastProvider] in
                guard let self, let toastProvider else { return }
                for await toast in toastProvider.toastStream {
                    guard self.settings.isModuleEnabled(moduleID, defaultValue: defaultEnabled) else { continue }
                    self.liveActivities.presentToast(toast)
                }
            }
            tasks.append(task)
        }

        streamTasks[module.id] = tasks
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
            .filter { settings.isModuleEnabled($0.id, defaultValue: $0.isEnabledByDefault) }
            .contains { $0.attentionTabID == tabID && $0.hasAttentionNeeded }
    }

    public func peekView(for activity: LiveActivityItem) -> AnyView? {
        guard let provider = modules.first(where: { $0.id == activity.moduleID }) as? any PeekContentProvider,
              settings.isModuleEnabled(provider.id, defaultValue: provider.isEnabledByDefault) else {
            return nil
        }
        return provider.makePeekView(for: activity.id)
    }
}
