import AgentActivityModule
import AIUsageModule
import AppKit
import ClipboardModule
import CommandPaletteModule
import Darwin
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
            Menu("Screenshot") {
                Button("Capture Area (Selection)") {
                    if appDelegate.registry.settings.isModuleEnabled("screenshot-shelf", defaultValue: true) {
                        appDelegate.screenshotShelf?.capture(.area)
                    }
                }
                Button("Capture Area to Clipboard") {
                    if appDelegate.registry.settings.isModuleEnabled("screenshot-shelf", defaultValue: true) {
                        appDelegate.screenshotShelf?.capture(.areaToClipboard)
                    }
                }
                Button("Capture Window") {
                    if appDelegate.registry.settings.isModuleEnabled("screenshot-shelf", defaultValue: true) {
                        appDelegate.screenshotShelf?.capture(.window)
                    }
                }
                Button("Capture Full Screen") {
                    if appDelegate.registry.settings.isModuleEnabled("screenshot-shelf", defaultValue: true) {
                        appDelegate.screenshotShelf?.capture(.fullScreen)
                    }
                }
                Button("Capture Full Screen (3s Delay)") {
                    if appDelegate.registry.settings.isModuleEnabled("screenshot-shelf", defaultValue: true) {
                        appDelegate.screenshotShelf?.capture(.delayedFullScreen)
                    }
                }
                Divider()
                Button("Open Captures Shelf") {
                    appDelegate.windowController?.expand(tabID: "shelf")
                }
            }
            Button("Toggle Keep Awake (Caffeine)") {
                appDelegate.toggleCaffeineFromMenuBar()
            }
            Button("Lock Keyboard for Cleaning") {
                if appDelegate.registry.settings.isModuleEnabled("keyboard-cleaning", defaultValue: true) {
                    appDelegate.keyboardCleanLock?.lockKeyboard(durationSeconds: 60, cleanScreen: false)
                }
            }
            Divider()
            Button("Re-attach All Menu Bar Popovers") {
                appDelegate.windowController?.viewModel.detachManager.reattachAll()
            }
            Toggle("Launch at Login", isOn: Binding(
                get: { appDelegate.registry.launchAtLogin.isEnabled },
                set: { appDelegate.registry.launchAtLogin.setEnabled($0) }
            ))
            if appDelegate.registry.launchAtLogin.status == .requiresApproval {
                Button("Approve in System Settings…") {
                    appDelegate.registry.launchAtLogin.openLoginItemsSettings()
                }
            }
            Button("Settings…") {
                appDelegate.windowController?.expand(tabID: "settings")
            }
            Divider()
            Text("\(AppBranding.displayName) \(AppBranding.versionDisplayString)")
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
    private var isDuplicateInstance = false
    private var activateObserver: NSObjectProtocol?

    private static let activateExistingNotification = Notification.Name("com.notchcore.activateExistingInstance")

    func applicationDidFinishLaunching(_ notification: Notification) {
        if terminateIfAnotherInstanceIsRunning() {
            return
        }

        NSApp.setActivationPolicy(.accessory)

        let controller = NotchWindowController(registry: registry)
        self.windowController = controller

        activateObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.activateExistingNotification,
            object: nil,
            queue: .main
        ) { [weak controller] _ in
            Task { @MainActor in
                controller?.expand()
            }
        }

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
        palette.onCollapseAndRestoreApp = { [weak controller] in
            controller?.collapse(restorePreviousApp: true)
        }
        palette.onOpenClipboardTab = { [weak controller] in
            controller?.expand(tabID: "clipboard")
        }
        palette.clipboardItemsProvider = { [weak clipboard] query, limit in
            guard let clipboard else { return [] }
            let source = clipboard.allRecentEntries.isEmpty ? clipboard.entries : clipboard.allRecentEntries
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matching = trimmed.isEmpty
                ? source
                : source.filter { entry in
                    entry.plainText.lowercased().contains(trimmed)
                        || (entry.pageTitle?.lowercased().contains(trimmed) ?? false)
                        || (entry.ocrText?.lowercased().contains(trimmed) ?? false)
                }
            let now = Date()
            return matching.prefix(limit).map { entry in
                let rawTitle: String = {
                    if let pt = entry.pageTitle, !pt.isEmpty { return pt }
                    if entry.kind == .image {
                        if let ocr = entry.ocrText, !ocr.isEmpty { return ocr }
                        return "Image / Screenshot"
                    }
                    return entry.plainText
                }()
                let cleanTitle = rawTitle
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let secs = max(0, Int(now.timeIntervalSince(entry.createdAt)))
                let age: String = {
                    if secs < 60 { return "now" }
                    if secs < 3600 { return "\(secs / 60)m ago" }
                    if secs < 86400 { return "\(secs / 3600)h ago" }
                    return "\(secs / 86400)d ago"
                }()
                let icon: String = {
                    if entry.kind == .image { return "photo" }
                    let actions = SmartActionDetector.detect(in: entry.plainText)
                    if actions.contains(where: { if case .url = $0 { return true }; return false }) { return "link" }
                    if actions.contains(where: { if case .colorHex = $0 { return true }; return false }) { return "eyedropper" }
                    return "doc.on.clipboard"
                }()
                var detailParts = [age]
                if entry.kind == .image {
                    detailParts.append("Image")
                } else {
                    detailParts.append("\(entry.plainText.count) chars")
                }
                if entry.isPinned { detailParts.append("Pinned") }
                return PaletteClipboardHit(
                    id: entry.id,
                    title: cleanTitle.isEmpty ? "Clipboard item" : cleanTitle,
                    subtitle: detailParts.joined(separator: " • "),
                    iconSystemName: icon,
                    isPinned: entry.isPinned,
                    copy: { clipboard.copyEntry(entry) }
                )
            }
        }
        palette.onEnterKillMode = { [weak processManager] in
            processManager?.refreshProcesses()
        }
        palette.onOpenScreenshotTab = { [weak controller] in
            controller?.expand(tabID: "shelf")
        }
        palette.onEnterScreenshotMode = { [weak screenshotShelf] in
            screenshotShelf?.refreshNow()
        }
        palette.screenshotActionsProvider = { [weak screenshotShelf, weak controller] in
            [
                PaletteAction(
                    id: "shot-area",
                    title: "Capture Area (Selection)",
                    subtitle: "Select region, copy to clipboard & stage on Shelf",
                    iconSystemName: "viewfinder"
                ) {
                    screenshotShelf?.capture(.area)
                },
                PaletteAction(
                    id: "shot-clipboard",
                    title: "Capture Area to Clipboard",
                    subtitle: "Select region straight to clipboard without saving a file",
                    iconSystemName: "doc.on.clipboard"
                ) {
                    screenshotShelf?.capture(.areaToClipboard)
                },
                PaletteAction(
                    id: "shot-window",
                    title: "Capture Window",
                    subtitle: "Click any window to capture, copy & stage on Shelf",
                    iconSystemName: "macwindow"
                ) {
                    screenshotShelf?.capture(.window)
                },
                PaletteAction(
                    id: "shot-full",
                    title: "Capture Full Screen",
                    subtitle: "Capture entire screen immediately to clipboard & Shelf",
                    iconSystemName: "rectangle.dashed"
                ) {
                    screenshotShelf?.capture(.fullScreen)
                },
                PaletteAction(
                    id: "shot-delay",
                    title: "Capture Full Screen (3s Delay)",
                    subtitle: "Wait 3 seconds (timer), then capture full screen",
                    iconSystemName: "timer"
                ) {
                    screenshotShelf?.capture(.delayedFullScreen)
                },
                PaletteAction(
                    id: "shot-shelf",
                    title: "Open Captures Shelf",
                    subtitle: "Browse, drag, pin & manage recent screenshots",
                    iconSystemName: "photo.on.rectangle.angled"
                ) {
                    controller?.expand(tabID: "shelf")
                }
            ]
        }
        palette.screenshotItemsProvider = { [weak screenshotShelf] query, limit in
            guard let screenshotShelf else { return [] }
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matching = trimmed.isEmpty
                ? screenshotShelf.screenshots
                : screenshotShelf.screenshots.filter { $0.url.lastPathComponent.lowercased().contains(trimmed) }
            let now = Date()
            return matching.prefix(limit).map { shot in
                let secs = max(0, Int(now.timeIntervalSince(shot.createdAt)))
                let age: String = {
                    if secs < 60 { return "now" }
                    if secs < 3600 { return "\(secs / 60)m ago" }
                    if secs < 86400 { return "\(secs / 3600)h ago" }
                    return "\(secs / 86400)d ago"
                }()
                return PaletteScreenshotHit(
                    id: shot.id,
                    title: shot.url.deletingPathExtension().lastPathComponent,
                    subtitle: "\(age) • \(shot.url.pathExtension.uppercased())",
                    copy: { screenshotShelf.copyToClipboard(shot) },
                    pin: { screenshotShelf.pinFloating(shot) },
                    revealInFinder: { screenshotShelf.revealInFinder(shot) }
                )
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
                PaletteAction(id: "act-clipboard", title: "Clipboard History", subtitle: "Browse & copy recent text, links, colors & images (⌃⌥V)", iconSystemName: "doc.on.clipboard.fill") {
                    controller?.expand(tabID: "clipboard")
                },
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
        observeCaffeineState()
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

    private func observeCaffeineState() {
        withObservationTracking {
            _ = keepAwake?.isActive
            _ = registry.settings.isModuleEnabled("keep-awake", defaultValue: true)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncCaffeineMenuBarIcon()
                self.observeCaffeineState()
            }
        }
    }

    @objc func toggleCaffeineFromMenuBar() {
        guard registry.settings.isModuleEnabled("keep-awake", defaultValue: true) else { return }
        keepAwake?.toggleIndefinite()
        syncCaffeineMenuBarIcon()
    }

    private func syncCaffeineMenuBarIcon() {
        let enabled = registry.settings.isModuleEnabled("keep-awake", defaultValue: true)
        caffeineStatusItem?.isVisible = enabled
        guard let button = caffeineStatusItem?.button else { return }
        let active = enabled && (keepAwake?.isActive == true)
        let symbol = active ? "cup.and.saucer.fill" : "cup.and.saucer"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Keep Awake")
    }

    private func terminateIfAnotherInstanceIsRunning() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? AppBranding.bundleIdentifier
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
        guard !others.isEmpty else { return false }

        isDuplicateInstance = true
        DistributedNotificationCenter.default().postNotificationName(
            Self.activateExistingNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        NSApp.terminate(nil)
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isDuplicateInstance {
            return .terminateNow
        }
        windowController?.viewModel.detachManager.reattachAll()
        var replied = false
        let finishOnce: @MainActor () -> Void = {
            guard !replied else { return }
            replied = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        Task { @MainActor in
            await self.registry.stopAll()
            finishOnce()
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            finishOnce()
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let activateObserver {
            DistributedNotificationCenter.default().removeObserver(activateObserver)
            self.activateObserver = nil
        }
        guard !isDuplicateInstance else { return }
        unlink(AppBranding.ipcSocketURL.path)
    }
}
