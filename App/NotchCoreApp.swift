import AgentActivityModule
import AIUsageModule
import AppKit
import ClipboardModule
import CommandPaletteModule
import DeviceBatteryModule
import FaceUnlockModule
import KeepAwakeModule
import NotchCoreKit
import NotchShell
import NowPlayingModule
import PomodoroModule
import ProcessManagerModule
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
            Button("Open Command Palette (⌃⌥K)") {
                appDelegate.windowController?.expand(tabID: "palette")
            }
            Button("Open Clipboard History (⌃⌥V)") {
                appDelegate.windowController?.expand(tabID: "clipboard")
            }
            Button("Kill Process…") {
                appDelegate.windowController?.expand(tabID: "processes")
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
        let processManager = ProcessManagerModule()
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

        let palette = CommandPaletteModule()
        palette.onRequestCollapse = { [weak controller] in
            controller?.collapse()
        }
        palette.clipboardSearchProvider = { [weak clipboard] query in
            guard let clipboard else { return [] }
            let lower = query.lowercased()
            return clipboard.entries
                .filter { $0.plainText.lowercased().contains(lower) || ($0.ocrText?.lowercased().contains(lower) ?? false) }
                .prefix(4)
                .map { entry in
                    (title: entry.plainText, copy: { clipboard.copyEntry(entry) })
                }
        }
        palette.processSearchProvider = { [weak processManager] query in
            guard let processManager else { return [] }
            return processManager.filteredProcesses(matching: query).prefix(8).map { proc in
                PaletteProcessHit(
                    id: proc.pid,
                    name: proc.name,
                    detail: "PID \(proc.pid) • CPU \(proc.formattedCPU) • \(proc.formattedMemory)",
                    kill: { _ = processManager.killProcess(proc, force: false) },
                    forceKill: { _ = processManager.killProcess(proc, force: true) }
                )
            }
        }
        palette.actionsProvider = { [weak self, weak keepAwake, weak pomodoro, weak screenshotShelf, weak keyboardCleanLock, weak keyboardBacklight, weak aiUsage, weak processManager, weak controller] in
            [
                PaletteAction(id: "act-kill", title: "Kill Process", subtitle: "Browse & kill running processes by CPU or RAM", iconSystemName: "xmark.octagon.fill") {
                    processManager?.refreshProcesses()
                    controller?.expand(tabID: "processes")
                },
                PaletteAction(id: "act-caffeine", title: "Toggle Keep Awake (Caffeine)", subtitle: keepAwake?.isActive == true ? "Currently Active" : "Prevent Mac sleep", iconSystemName: "cup.and.saucer.fill") {
                    self?.toggleCaffeineFromMenuBar()
                },
                PaletteAction(id: "act-pomo", title: "Start 25m Focus Timer", subtitle: "Pomodoro session in the notch", iconSystemName: "timer") {
                    pomodoro?.startPreset(minutes: 25, mode: .focus)
                    controller?.collapse()
                },
                PaletteAction(id: "act-shot", title: "Capture Screenshot to Shelf", subtitle: "Select area & copy to clipboard", iconSystemName: "camera.viewfinder") {
                    screenshotShelf?.captureInteractiveScreenshot()
                },
                PaletteAction(id: "act-clean-kbd", title: "Lock Keyboard for Cleaning", subtitle: "60s key lock (⌘⎋ unlocks)", iconSystemName: "keyboard.badge.eye") {
                    keyboardCleanLock?.lockKeyboard(durationSeconds: 60, cleanScreen: false)
                    controller?.collapse()
                },
                PaletteAction(id: "act-clean-screen", title: "Clean Screen Mode", subtitle: "Blackout all displays (⌘⎋ unlocks)", iconSystemName: "display") {
                    keyboardCleanLock?.lockKeyboard(durationSeconds: 60, cleanScreen: true)
                    controller?.collapse()
                },
                PaletteAction(id: "act-kbd-light", title: "Toggle Keyboard Backlight", subtitle: "Kill or restore keyboard illumination", iconSystemName: "light.max") {
                    keyboardBacklight?.toggleKill()
                },
                PaletteAction(id: "act-ai-refresh", title: "Refresh AI Limits Now", subtitle: "Poll Antigravity, Codex, Claude, Cursor & Copilot", iconSystemName: "sparkles") {
                    Task { await aiUsage?.refreshNow() }
                    controller?.expand(tabID: "ai")
                },
                PaletteAction(id: "act-tab-mirror", title: "Open Camera Mirror", subtitle: "Quick webcam appearance check", iconSystemName: "video.fill") {
                    controller?.expand(tabID: "mirror")
                },
                PaletteAction(id: "act-tab-terminal", title: "Open Notch Terminal", subtitle: "Persistent zsh PTY session", iconSystemName: "apple.terminal") {
                    controller?.expand(tabID: "terminal")
                }
            ]
        }

        registry.register(nowPlaying)
        registry.register(aiUsage)
        registry.register(palette)
        registry.register(pomodoro)
        registry.register(keepAwake)
        registry.register(agentActivity)
        registry.register(deviceBattery)
        registry.register(systemStats)
        registry.register(keyboardBacklight)
        registry.register(keyboardCleanLock)
        registry.register(shellActivity)
        registry.register(systemHUD)
        registry.register(processManager)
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
