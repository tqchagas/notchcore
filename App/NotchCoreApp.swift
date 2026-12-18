import AgentActivityModule
import AIUsageModule
import AppKit
import ClipboardModule
import DeviceBatteryModule
import FaceUnlockModule
import NotchCoreKit
import NotchShell
import NowPlayingModule
import PomodoroModule
import ShellActivityModule
import SwiftUI
import SystemHUDModule
import SystemStatsModule
import TerminalModule

@main
struct NotchCoreApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra(AppBranding.displayName, systemImage: "menubar.dock.rectangle") {
            Button("Toggle Notch Panel") {
                appDelegate.windowController?.toggleExpanded()
            }
            Divider()
            Button("Quit \(AppBranding.displayName)") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let registry = ModuleRegistry()
    var windowController: NotchWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let controller = NotchWindowController(registry: registry)
        self.windowController = controller

        let nowPlaying = NowPlayingModule()
        let aiUsage = AIUsageModule(settings: registry.settings, keychain: registry.keychain)
        let pomodoro = PomodoroModule()
        let agentActivity = AgentActivityModule(ipcBroker: registry.ipcBroker)
        let deviceBattery = DeviceBatteryModule()
        let systemStats = SystemStatsModule()
        let shellActivity = ShellActivityModule(ipcBroker: registry.ipcBroker)
        let systemHUD = SystemHUDModule()
        let terminal = TerminalModule()
        let clipboard = ClipboardModule()
        clipboard.onRequestCollapseAndRestoreApp = { [weak controller] in
            controller?.collapse()
            controller?.restorePreviousAppIfNeeded()
        }
        let faceUnlock = FaceUnlockModule(keychain: registry.keychain, permissions: registry.permissions)

        registry.register(nowPlaying)
        registry.register(aiUsage)
        registry.register(pomodoro)
        registry.register(agentActivity)
        registry.register(deviceBattery)
        registry.register(systemStats)
        registry.register(shellActivity)
        registry.register(systemHUD)
        registry.register(terminal)
        registry.register(clipboard)
        registry.register(faceUnlock)

        controller.show()

        Task {
            await registry.startAllEnabled()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        let broker = registry.ipcBroker
        Task {
            await broker.stop()
        }
    }
}
