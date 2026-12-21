import AppKit
import Foundation
import ServiceManagement

public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case requiresApproval
    case disabled
    case unavailable(reason: String)

    public var isRegistered: Bool {
        switch self {
        case .enabled, .requiresApproval:
            return true
        case .disabled, .unavailable:
            return false
        }
    }

    public var summaryText: String {
        switch self {
        case .enabled:
            return "Starts automatically when you log in."
        case .requiresApproval:
            return "Registered — approve NotchCore in System Settings → Login Items."
        case .disabled:
            return "Not scheduled to launch at login."
        case .unavailable(let reason):
            return reason
        }
    }
}

@MainActor
@Observable
public final class LaunchAtLoginManager {
    public private(set) var status: LaunchAtLoginStatus = .disabled
    public private(set) var lastError: String?

    public var isEnabled: Bool {
        status.isRegistered
    }

    public var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public var isInstalledInApplications: Bool {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        let userApps = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .standardizedFileURL.path
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApps + "/")
    }

    public init(autoRefresh: Bool = true) {
        if autoRefresh {
            refresh()
        }
    }

    public func refresh() {
        guard isRunningFromAppBundle else {
            status = .unavailable(reason: "Install NotchCore.app in /Applications to enable Launch at Login.")
            return
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            status = .enabled
        case .requiresApproval:
            status = .requiresApproval
        case .notRegistered, .notFound:
            status = .disabled
        @unknown default:
            status = .disabled
        }
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) -> Bool {
        lastError = nil
        guard isRunningFromAppBundle else {
            status = .unavailable(reason: "Install NotchCore.app in /Applications to enable Launch at Login.")
            lastError = "Not running from an .app bundle."
            return false
        }

        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else if SMAppService.mainApp.status != .notRegistered {
                try SMAppService.mainApp.unregister()
            }
            refresh()
            return true
        } catch {
            lastError = error.localizedDescription
            NotchLogger.shell.error("Launch at Login update failed: \(error.localizedDescription, privacy: .public)")
            refresh()
            return false
        }
    }

    public func openLoginItemsSettings() {
        NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
