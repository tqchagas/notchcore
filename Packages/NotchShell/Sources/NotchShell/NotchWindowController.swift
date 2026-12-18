import AppKit
import Carbon.HIToolbox
import Combine
import NotchCoreKit
import SwiftUI

public final class NotchPanel: NSPanel {
    public var allowsKeyFocus: Bool = false

    public override var canBecomeKey: Bool {
        allowsKeyFocus
    }

    public override var canBecomeMain: Bool {
        false
    }
}

@MainActor
public final class NotchWindowController: NSObject {
    public let viewModel: NotchShellViewModel
    private var panel: NotchPanel?
    private var outsideClickMonitor: Any?
    private var keyMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var collapseObserver: NSObjectProtocol?
    private var appActivateObserver: NSObjectProtocol?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var hotKeyHandler: EventHandlerRef?
    private var shrinkFrameTask: Task<Void, Never>?

    public static let shadowHorizontalPadding: CGFloat = 24
    public static let shadowBottomPadding: CGFloat = 24
    public static let floatingDockReserveHeight: CGFloat = 54

    public init(registry: ModuleRegistry) {
        self.viewModel = NotchShellViewModel(registry: registry)
        super.init()
    }

    public func show() {
        if panel == nil {
            createPanel()
        }
        updateWindowFrame(animated: false)
        panel?.orderFrontRegardless()
        installMonitors()
    }

    public func close() {
        removeMonitors()
        panel?.close()
        panel = nil
    }

    public func expand(tabID: String? = nil) {
        if viewModel.presentation == .collapsed || viewModel.presentation == .peek {
            if let frontmost = NSWorkspace.shared.frontmostApplication,
               frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
                viewModel.previousFrontmostApp = frontmost
            }
        }
        if let tabID {
            viewModel.selectedTabID = tabID
        }
        viewModel.presentation = .expanded
        syncPanelProperties()
        updateWindowFrame(animated: true)
    }

    public func collapse(immediate: Bool = false) {
        viewModel.presentation = .collapsed
        viewModel.hoverTargetActivityID = nil
        syncPanelProperties()
        updateWindowFrame(animated: !immediate)
    }

    public func restorePreviousAppIfNeeded() {
        guard let app = viewModel.previousFrontmostApp else { return }
        app.activate(options: [])
    }

    public func toggleExpanded() {
        if viewModel.presentation == .expanded {
            collapse()
        } else {
            expand()
        }
    }

    public func setPresentation(_ state: NotchPresentationState) {
        if state == .expanded {
            expand()
        } else if state == .collapsed {
            collapse()
        } else {
            viewModel.presentation = .peek
            syncPanelProperties()
            updateWindowFrame(animated: true)
        }
    }

    public func syncPanelProperties() {
        guard let panel else { return }
        let settings = viewModel.registry.settings
        panel.sharingType = settings.hideFromScreenCapture ? .none : .readOnly

        let needsKey = viewModel.currentTabRequiresKeyFocus
        panel.allowsKeyFocus = needsKey
        if needsKey && viewModel.presentation == .expanded {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: false)
        }
    }

    public func updateWindowFrame(animated: Bool) {
        guard let panel else { return }
        let settings = viewModel.registry.settings
        guard let screen = NotchGeometry.resolveScreen(targetDisplayID: settings.targetDisplayID) else { return }
        let metrics = NotchGeometry.metrics(for: screen, settings: settings)
        viewModel.displayMetrics = metrics

        let hasToast = viewModel.registry.liveActivities.activeToast != nil
        let targetSize: CGSize
        if let overlay = viewModel.registry.liveActivities.activeOverlay, viewModel.presentation != .expanded {
            let collapsed = NotchGeometry.collapsedSize(
                metrics: metrics,
                activityCount: viewModel.registry.liveActivities.visibleActivities.count
            )
            let isCompactHUD = overlay.id.hasPrefix("hud-")
            let w = max(collapsed.width, isCompactHUD ? 360 : 410) + Self.shadowHorizontalPadding * 2
            let h = metrics.hardwareNotchHeight + (isCompactHUD ? 48 : 136) + Self.shadowBottomPadding
            targetSize = CGSize(width: w, height: h)
        } else if hasToast && viewModel.presentation != .expanded {
            let w = max(metrics.hardwareNotchWidth + 190, 390) + Self.shadowHorizontalPadding * 2
            let h = metrics.hardwareNotchHeight + 70 + Self.shadowBottomPadding
            targetSize = CGSize(width: w, height: h)
        } else {
            switch viewModel.presentation {
            case .collapsed:
                targetSize = NotchGeometry.collapsedSize(
                    metrics: metrics,
                    activityCount: viewModel.registry.liveActivities.visibleActivities.count
                )
            case .peek:
                let w = max(metrics.hardwareNotchWidth + 190, 390) + Self.shadowHorizontalPadding * 2
                let h = metrics.hardwareNotchHeight + 76 + Self.shadowBottomPadding
                targetSize = CGSize(width: w, height: h)
            case .expanded:
                let w = max(CGFloat(settings.expandedWidth), 840) + Self.shadowHorizontalPadding * 2
                let h = CGFloat(settings.expandedHeight) + Self.floatingDockReserveHeight + Self.shadowBottomPadding
                targetSize = CGSize(width: w, height: h)
            }
        }

        let frame = NotchGeometry.panelFrame(metrics: metrics, contentSize: targetSize)
        let currentFrame = panel.frame
        let isShrinking = (frame.width < currentFrame.width - 2) || (frame.height < currentFrame.height - 2)

        shrinkFrameTask?.cancel()
        shrinkFrameTask = nil

        if !animated {
            panel.setFrame(frame, display: true)
            return
        }

        if isShrinking {
            // Let SwiftUI spring-morph the black NotchShape back into the hardware bezel smoothly first,
            // then shrink the transparent NSPanel so clicks around the notch pass straight through.
            shrinkFrameTask = Task { [weak self, weak panel] in
                try? await Task.sleep(for: .milliseconds(270))
                guard !Task.isCancelled, let panel else { return }
                panel.setFrame(frame, display: true)
                self?.shrinkFrameTask = nil
            }
        } else {
            // Expand the transparent NSPanel immediately so SwiftUI's 120fps spring morph never clips!
            panel.setFrame(frame, display: true)
        }
    }

    private func createPanel() {
        let initialRect = NSRect(x: 0, y: 0, width: 220, height: 34)
        let panel = NotchPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Crucial: disable AppKit window shadow so macOS never draws a rectangular frame around the notch
        panel.hasShadow = false
        panel.level = .statusBar + 3
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false

        let rootView = NotchRootView(
            viewModel: viewModel,
            shadowHorizontalPadding: Self.shadowHorizontalPadding,
            shadowBottomPadding: Self.shadowBottomPadding,
            onRequestExpand: { [weak self] tab in self?.expand(tabID: tab) },
            onRequestCollapse: { [weak self] in self?.collapse() },
            onRequestPeek: { [weak self] peek in
                self?.setPresentation(peek ? .peek : .collapsed)
            },
            onRequestRelayout: { [weak self] in
                self?.syncPanelProperties()
                self?.updateWindowFrame(animated: true)
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
        self.panel = panel
    }

    private func installMonitors() {
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      let panel = self.panel,
                      self.viewModel.presentation == .expanded,
                      !self.viewModel.isPinnedOpen,
                      self.viewModel.registry.settings.autoCollapseOnOutsideClick else { return }
                let mouseLocation = NSEvent.mouseLocation
                if !panel.frame.contains(mouseLocation) {
                    self.collapse()
                }
            }
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.viewModel.presentation == .expanded {
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if flags == .command, let chars = event.charactersIgnoringModifiers, let num = Int(chars), (1...9).contains(num) {
                    self.viewModel.selectTabByIndex(num)
                    self.syncPanelProperties()
                    return nil
                }
                if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
                    self.collapse()
                    return nil
                }
                if event.keyCode == 53 && !self.viewModel.currentTabRequiresKeyFocus {
                    self.collapse()
                    return nil
                }
            }
            return event
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateWindowFrame(animated: false)
            }
        }

        collapseObserver = NotificationCenter.default.addObserver(
            forName: .notchCoreRequestCollapse,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.viewModel.isPinnedOpen = false
                self?.collapse(immediate: true)
            }
        }

        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundleID = ((note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? "").lowercased()
            let isSystemPrompt = bundleID.contains("usernotificationcenter")
                || bundleID.contains("systempreferences")
                || bundleID.contains("systemsettings")
                || bundleID.contains("securityagent")
                || bundleID.contains("coreservicesuia")
                || bundleID.contains("universalaccess")
                || bundleID.contains("tcc")
                || bundleID.contains("screencapture")
            guard isSystemPrompt else { return }
            Task { @MainActor in
                self?.viewModel.isPinnedOpen = false
                self?.collapse(immediate: true)
            }
        }

        registerGlobalHotKeys()
    }

    private func registerGlobalHotKeys() {
        unregisterGlobalHotKeys()

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userInfo in
                guard let event, let userInfo else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return noErr }
                let controller = Unmanaged<NotchWindowController>.fromOpaque(userInfo).takeUnretainedValue()
                let id = hotKeyID.id
                Task { @MainActor in
                    if id == 1 {
                        if controller.viewModel.presentation == .expanded && controller.viewModel.selectedTabID == "palette" {
                            controller.collapse()
                        } else {
                            controller.expand(tabID: "palette")
                        }
                    } else if id == 2 {
                        if controller.viewModel.presentation == .expanded && controller.viewModel.selectedTabID == "clipboard" {
                            controller.collapse()
                        } else {
                            controller.expand(tabID: "clipboard")
                        }
                    }
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &hotKeyHandler
        )

        let modifiers = UInt32(controlKey | optionKey)
        // ⌃⌥K -> Command Palette (kVK_ANSI_K = 0x28)
        var paletteRef: EventHotKeyRef?
        let paletteID = EventHotKeyID(signature: OSType(0x4E43484B), id: 1)
        if RegisterEventHotKey(UInt32(kVK_ANSI_K), modifiers, paletteID, GetApplicationEventTarget(), 0, &paletteRef) == noErr,
           let paletteRef {
            hotKeyRefs.append(paletteRef)
        }

        // ⌃⌥V -> Clipboard History (kVK_ANSI_V = 0x09)
        var clipRef: EventHotKeyRef?
        let clipID = EventHotKeyID(signature: OSType(0x4E43484B), id: 2)
        if RegisterEventHotKey(UInt32(kVK_ANSI_V), modifiers, clipID, GetApplicationEventTarget(), 0, &clipRef) == noErr,
           let clipRef {
            hotKeyRefs.append(clipRef)
        }
    }

    private func unregisterGlobalHotKeys() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = hotKeyHandler {
            RemoveEventHandler(handler)
            hotKeyHandler = nil
        }
    }

    private func removeMonitors() {
        unregisterGlobalHotKeys()
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        if let collapseObserver {
            NotificationCenter.default.removeObserver(collapseObserver)
            self.collapseObserver = nil
        }
        if let appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivateObserver)
            self.appActivateObserver = nil
        }
    }
}
