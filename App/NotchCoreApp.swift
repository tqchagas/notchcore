import AgentActivityModule
import AIUsageModule
import AppKit
import ClipboardModule
import DeviceBatteryModule
import FaceUnlockModule
import KeepAwakeModule
import NotchCoreKit
import NotchShell
import NowPlayingModule
import PomodoroModule
import ScreenshotShelfModule
import ShellActivityModule
import SwiftUI
import SystemHUDModule
import SystemStatsModule
import TerminalModule
import UtilitiesModule

@main
struct NotchCoreApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra(AppBranding.displayName, systemImage: "menubar.dock.rectangle") {
            Button("Toggle Notch Panel") {
                appDelegate.windowController?.toggleExpanded()
            }
            Button("Take Screenshot to Shelf") {
                appDelegate.screenshotShelf?.captureInteractiveScreenshot()
            }
            Button("Toggle Keep Awake (Caffeine)") {
                appDelegate.toggleCaffeineFromMenuBar()
            }
            Button("Lock Keyboard for Cleaning") {
                appDelegate.keyboardCleanLock?.lockKeyboard(durationSeconds: 60, cleanScreen: false)
            }
            Divider()
            Button("Re-attach All Menu Bar Popovers") {
                appDelegate.windowController?.viewModel.detachManager.reattachAll()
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
    var keepAwake: KeepAwakeModule?
    var screenshotShelf: ScreenshotShelfModule?
    var keyboardCleanLock: KeyboardCleaningLockModule?

    private var caffeineStatusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let controller = NotchWindowController(registry: registry)
        self.windowController = controller

        let nowPlaying = NowPlayingModule()
        let aiUsage = AIUsageModule(settings: registry.settings, keychain: registry.keychain)
        let pomodoro = PomodoroModule()
        let keepAwake = KeepAwakeModule()
        self.keepAwake = keepAwake
        let agentActivity = AgentActivityModule(ipcBroker: registry.ipcBroker)
        let deviceBattery = DeviceBatteryModule()
        let systemStats = SystemStatsModule()
        let keyboardBacklight = KeyboardBacklightModule()
        let keyboardCleanLock = KeyboardCleaningLockModule()
        self.keyboardCleanLock = keyboardCleanLock
        let shellActivity = ShellActivityModule(ipcBroker: registry.ipcBroker)
        let systemHUD = SystemHUDModule()
        let terminal = TerminalModule()
        let screenshotShelf = ScreenshotShelfModule()
        screenshotShelf.onRequestCollapse = { [weak controller] in
            controller?.collapse()
        }
        self.screenshotShelf = screenshotShelf
        let clipboard = ClipboardModule()
        clipboard.onRequestCollapseAndRestoreApp = { [weak controller] in
            controller?.collapse()
            controller?.restorePreviousAppIfNeeded()
        }
        let cameraMirror = CameraMirrorModule(permissions: registry.permissions)
        let faceUnlock = FaceUnlockModule(keychain: registry.keychain, permissions: registry.permissions)

        registry.register(nowPlaying)
        registry.register(aiUsage)
        registry.register(pomodoro)
        registry.register(keepAwake)
        registry.register(agentActivity)
        registry.register(deviceBattery)
        registry.register(systemStats)
        registry.register(keyboardBacklight)
        registry.register(keyboardCleanLock)
        registry.register(shellActivity)
        registry.register(systemHUD)
        registry.register(terminal)
        registry.register(screenshotShelf)
        registry.register(clipboard)
        registry.register(cameraMirror)
        registry.register(faceUnlock)

        installCaffeineMenuBarButton()
        controller.show()

        Task {
            await registry.startAllEnabled()
        }
    }

    private func installCaffeineMenuBarButton() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(toggleCaffeineFromMenuBar)
            button.toolTip = "Keep Awake (1-Click Caffeine Toggle)"
        }
        caffeineStatusItem = item
        syncCaffeineMenuBarIcon()
    }

    @objc func toggleCaffeineFromMenuBar() {
        keepAwake?.toggleIndefinite()
        syncCaffeineMenuBarIcon()
    }

    private func syncCaffeineMenuBarIcon() {
        guard let button = caffeineStatusItem?.button else { return }
        let active = keepAwake?.isActive == true
        let symbol = active ? "cup.and.saucer.fill" : "cup.and.saucer"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Keep Awake")
    }

    func applicationWillTerminate(_ notification: Notification) {
        windowController?.viewModel.detachManager.reattachAll()
        let broker = registry.ipcBroker
        Task {
            await broker.stop()
        }
    }
}
