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
    private nonisolated(unsafe) var outsideClickMonitor: Any?
    private nonisolated(unsafe) var keyMonitor: Any?
    private nonisolated(unsafe) var screenObserver: NSObjectProtocol?
    private nonisolated(unsafe) var collapseObserver: NSObjectProtocol?
    private nonisolated(unsafe) var appActivateObserver: NSObjectProtocol?
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var screensWakeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var spaceObserver: NSObjectProtocol?
    private nonisolated(unsafe) var fullscreenPollTask: Task<Void, Never>?
    private nonisolated(unsafe) var hotKeyRefs: [EventHotKeyRef] = []
    private nonisolated(unsafe) var hotKeyHandler: EventHandlerRef?
    private nonisolated(unsafe) var shrinkFrameTask: Task<Void, Never>?
    private var pendingShrinkTarget: NSRect?
    private var isHiddenForFullscreen: Bool = false
    private var allowExpandedOverrideInFullscreen: Bool = false

    public static let shadowHorizontalPadding: CGFloat = 24
    public static let shadowBottomPadding: CGFloat = 24
    public static let floatingDockReserveHeight: CGFloat = 54

    public init(registry: ModuleRegistry) {
        self.viewModel = NotchShellViewModel(registry: registry)
        super.init()
    }

    deinit {
        shrinkFrameTask?.cancel()
        fullscreenPollTask?.cancel()
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        if let handler = hotKeyHandler {
            RemoveEventHandler(handler)
        }
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        if let collapseObserver {
            NotificationCenter.default.removeObserver(collapseObserver)
        }
        if let appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivateObserver)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let screensWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(screensWakeObserver)
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
    }

    public func show() {
        if panel == nil {
            createPanel()
        }
        syncPanelProperties(activateApp: false)
        updateWindowFrame(animated: false)
        installMonitors()
        evaluateFullscreenVisibility(forceInitialOrder: true)
    }

    public func close() {
        shrinkFrameTask?.cancel()
        shrinkFrameTask = nil
        pendingShrinkTarget = nil
        isHiddenForFullscreen = false
        allowExpandedOverrideInFullscreen = false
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
            viewModel.selectedTabID = viewModel.isTabAvailable(tabID) ? tabID : "home"
        }
        if isHiddenForFullscreen {
            allowExpandedOverrideInFullscreen = true
            isHiddenForFullscreen = false
        }
        viewModel.presentation = .expanded
        syncPanelProperties(activateApp: true)
        updateWindowFrame(animated: true)
        panel?.orderFrontRegardless()
    }

    public func collapse(immediate: Bool = false, restorePreviousApp: Bool = false) {
        viewModel.presentation = .collapsed
        viewModel.hoverTargetActivityID = nil
        allowExpandedOverrideInFullscreen = false
        panel?.resignKey()
        syncPanelProperties(activateApp: false)
        updateWindowFrame(animated: !immediate)
        if restorePreviousApp && NSApp.isActive {
            restorePreviousAppIfNeeded()
            viewModel.previousFrontmostApp = nil
        }
        evaluateFullscreenVisibility()
    }

    public func restorePreviousAppIfNeeded() {
        guard let app = viewModel.previousFrontmostApp else { return }
        app.activate(options: [])
    }

    public func toggleExpanded() {
        if viewModel.presentation == .expanded {
            collapse(restorePreviousApp: true)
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
            syncPanelProperties(activateApp: false)
            updateWindowFrame(animated: true)
        }
    }

    public func syncPanelProperties(activateApp: Bool = false) {
        guard let panel else { return }
        let settings = viewModel.registry.settings
        panel.sharingType = settings.hideFromScreenCapture ? .none : .readOnly

        // Keep `.fullScreenAuxiliary` so NotchCore remains visible on regular macOS Full-Screen app Spaces
        // (e.g. Chrome browsing, iTerm2, IDEs). Video/immersive fullscreen hides explicitly via `orderOut(nil)`.
        let behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        if panel.collectionBehavior != behavior {
            panel.collectionBehavior = behavior
        }

        if isHiddenForFullscreen {
            panel.allowsKeyFocus = false
            return
        }

        let needsKey = viewModel.currentTabRequiresKeyFocus
        let allowsKey = (viewModel.presentation == .expanded) || needsKey
        panel.allowsKeyFocus = allowsKey

        if needsKey {
            panel.makeKeyAndOrderFront(nil)
            if activateApp || (viewModel.presentation != .expanded && viewModel.registry.liveActivities.activeOverlay?.requiresKeyFocus == true) {
                NSApp.activate(ignoringOtherApps: true)
            }
        } else if viewModel.presentation == .expanded && activateApp {
            panel.makeKeyAndOrderFront(nil)
        } else if viewModel.registry.liveActivities.activeOverlay != nil {
            panel.orderFrontRegardless()
        }
    }

    public func evaluateFullscreenVisibility(forceInitialOrder: Bool = false) {
        guard let panel else { return }
        let settings = viewModel.registry.settings
        guard settings.hideInFullscreen else {
            allowExpandedOverrideInFullscreen = false
            if isHiddenForFullscreen || forceInitialOrder {
                isHiddenForFullscreen = false
                syncPanelProperties(activateApp: false)
                updateWindowFrame(animated: false)
                panel.orderFrontRegardless()
            }
            return
        }

        guard let screen = NotchGeometry.resolveScreen(targetDisplayID: settings.targetDisplayID) else { return }
        let inFullscreen = NotchFullscreenDetector.isScreenInFullscreen(screen)

        if inFullscreen {
            if allowExpandedOverrideInFullscreen && viewModel.presentation == .expanded {
                return
            }
            allowExpandedOverrideInFullscreen = false
            if !isHiddenForFullscreen || panel.isVisible {
                isHiddenForFullscreen = true
                shrinkFrameTask?.cancel()
                shrinkFrameTask = nil
                pendingShrinkTarget = nil
                viewModel.isPinnedOpen = false
                viewModel.presentation = .collapsed
                viewModel.hoverTargetActivityID = nil
                panel.resignKey()
                syncPanelProperties(activateApp: false)
                panel.orderOut(nil)
            }
        } else {
            allowExpandedOverrideInFullscreen = false
            if isHiddenForFullscreen || forceInitialOrder {
                isHiddenForFullscreen = false
                syncPanelProperties(activateApp: false)
                updateWindowFrame(animated: false)
                panel.orderFrontRegardless()
            }
        }
    }

    public func updateWindowFrame(animated: Bool) {
        guard let panel, !isHiddenForFullscreen else { return }
        let settings = viewModel.registry.settings
        guard let screen = NotchGeometry.resolveScreen(targetDisplayID: settings.targetDisplayID) else { return }
        let metrics = NotchGeometry.metrics(for: screen, settings: settings)
        viewModel.displayMetrics = metrics

        let activities = viewModel.registry.liveActivities.visibleActivities
        let collapsed = NotchGeometry.collapsedSize(
            metrics: metrics,
            activityCount: activities.count,
            compactPrimary: activities.first?.compactTitleHidden ?? false
        )
        let hasToast = viewModel.registry.liveActivities.activeToast != nil
        let targetSize: CGSize
        if let overlay = viewModel.registry.liveActivities.activeOverlay, viewModel.presentation != .expanded {
            let isCompactHUD = overlay.id.hasPrefix("hud-")
            let isSlimApproval = overlay.priority == .criticalApproval && !overlay.requiresKeyFocus
            let overlayWidth: CGFloat = isCompactHUD ? 360 : (isSlimApproval ? 470 : 460)
            let overlayExtraHeight: CGFloat = isCompactHUD ? 48 : (isSlimApproval ? 76 : 132)
            let w = max(collapsed.width, overlayWidth) + Self.shadowHorizontalPadding * 2
            let h = metrics.hardwareNotchHeight + overlayExtraHeight + Self.shadowBottomPadding
            targetSize = CGSize(width: w, height: h)
        } else if hasToast && viewModel.presentation != .expanded {
            let w = max(collapsed.width, max(metrics.hardwareNotchWidth + 210, 410)) + Self.shadowHorizontalPadding * 2
            let h = metrics.hardwareNotchHeight + 70 + Self.shadowBottomPadding
            targetSize = CGSize(width: w, height: h)
        } else {
            switch viewModel.presentation {
            case .collapsed:
                if metrics.hasHardwareNotch {
                    targetSize = collapsed
                } else {
                    targetSize = CGSize(width: collapsed.width + 24, height: collapsed.height + 14)
                }
            case .peek:
                let w = max(collapsed.width, max(metrics.hardwareNotchWidth + 190, 390)) + Self.shadowHorizontalPadding * 2
                let h = metrics.hardwareNotchHeight + 76 + Self.shadowBottomPadding
                targetSize = CGSize(width: w, height: h)
            case .expanded:
                let maxW = max(480, metrics.screenFrame.width - Self.shadowHorizontalPadding * 2 - 24)
                let maxH = max(300, metrics.screenFrame.height - Self.floatingDockReserveHeight - Self.shadowBottomPadding - 48)
                let bodyW = min(max(CGFloat(settings.expandedWidth), 840), maxW)
                let bodyH = min(max(CGFloat(settings.expandedHeight), 360), maxH)
                let w = bodyW + Self.shadowHorizontalPadding * 2
                let h = bodyH + Self.floatingDockReserveHeight + Self.shadowBottomPadding
                targetSize = CGSize(width: w, height: h)
            }
        }

        let frame = NotchGeometry.panelFrame(metrics: metrics, contentSize: targetSize)
        let currentFrame = panel.frame

        if let pending = pendingShrinkTarget, rectsClose(pending, frame) {
            return
        }
        if shrinkFrameTask == nil && rectsClose(currentFrame, frame) {
            return
        }

        let needsGrow = (frame.width > currentFrame.width + 2) || (frame.height > currentFrame.height + 2)
        let needsShrink = (frame.width < currentFrame.width - 2) || (frame.height < currentFrame.height - 2)

        shrinkFrameTask?.cancel()
        shrinkFrameTask = nil
        pendingShrinkTarget = nil

        if !animated {
            panel.setFrame(frame, display: true)
            return
        }

        if needsGrow && needsShrink {
            // Mixed-axis transition: expand immediately to the union size so SwiftUI never clips,
            // then shrink to exact target bounds after the spring settles.
            let unionSize = CGSize(width: max(currentFrame.width, frame.width), height: max(currentFrame.height, frame.height))
            let unionFrame = NotchGeometry.panelFrame(metrics: metrics, contentSize: unionSize)
            panel.setFrame(unionFrame, display: true)
            scheduleShrink(to: frame, panel: panel)
        } else if needsShrink {
            scheduleShrink(to: frame, panel: panel)
        } else {
            // Expand the transparent NSPanel immediately so SwiftUI's 120fps spring morph never clips!
            panel.setFrame(frame, display: true)
        }
    }

    private func scheduleShrink(to frame: NSRect, panel: NotchPanel) {
        pendingShrinkTarget = frame
        shrinkFrameTask = Task { [weak self, weak panel] in
            try? await Task.sleep(for: .milliseconds(380))
            guard !Task.isCancelled, let panel else { return }
            panel.setFrame(frame, display: true)
            self?.shrinkFrameTask = nil
            self?.pendingShrinkTarget = nil
        }
    }

    private func rectsClose(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) < 0.5
            && abs(lhs.origin.y - rhs.origin.y) < 0.5
            && abs(lhs.size.width - rhs.size.width) < 0.5
            && abs(lhs.size.height - rhs.size.height) < 0.5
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
        panel.sharingType = viewModel.registry.settings.hideFromScreenCapture ? .none : .readOnly

        let rootView = NotchRootView(
            viewModel: viewModel,
            shadowHorizontalPadding: Self.shadowHorizontalPadding,
            shadowBottomPadding: Self.shadowBottomPadding,
            onRequestExpand: { [weak self] tab in self?.expand(tabID: tab) },
            onRequestCollapse: { [weak self] in self?.collapse(restorePreviousApp: true) },
            onRequestPeek: { [weak self] peek in
                self?.setPresentation(peek ? .peek : .collapsed)
            },
            onRequestRelayout: { [weak self] in
                self?.syncPanelProperties(activateApp: false)
                self?.updateWindowFrame(animated: true)
                self?.evaluateFullscreenVisibility()
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
        self.panel = panel
    }

    private func installMonitors() {
        removeMonitors()

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      let panel = self.panel,
                      self.viewModel.presentation == .expanded,
                      !self.viewModel.isPinnedOpen,
                      self.viewModel.registry.settings.autoCollapseOnOutsideClick else { return }
                let mouseLocation = NSEvent.mouseLocation
                if !panel.frame.contains(mouseLocation) {
                    self.collapse(restorePreviousApp: false)
                }
            }
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.viewModel.presentation == .expanded {
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if flags == .command, let chars = event.charactersIgnoringModifiers, let num = Int(chars), (1...9).contains(num) {
                    self.viewModel.selectTabByIndex(num)
                    self.syncPanelProperties(activateApp: true)
                    return nil
                }
                if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
                    self.collapse(restorePreviousApp: true)
                    return nil
                }
                if event.keyCode == 53 {
                    self.collapse(restorePreviousApp: true)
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
                guard let self else { return }
                self.updateWindowFrame(animated: false)
                self.evaluateFullscreenVisibility()
                if !self.isHiddenForFullscreen {
                    self.panel?.orderFrontRegardless()
                }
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
            let selfBundle = (Bundle.main.bundleIdentifier ?? "").lowercased()
            guard !bundleID.isEmpty && bundleID != selfBundle else { return }
            let isSystemPrompt = bundleID.contains("usernotificationcenter")
                || bundleID.contains("systempreferences")
                || bundleID.contains("systemsettings")
                || bundleID.contains("securityagent")
                || bundleID.contains("coreservicesuia")
                || bundleID.contains("universalaccess")
                || bundleID.contains("tcc")
                || bundleID.contains("screencapture")
            Task { @MainActor in
                guard let self else { return }
                if isSystemPrompt {
                    self.viewModel.isPinnedOpen = false
                    self.collapse(immediate: true, restorePreviousApp: false)
                } else if self.viewModel.presentation == .expanded,
                          !self.viewModel.isPinnedOpen,
                          self.viewModel.registry.settings.autoCollapseOnOutsideClick {
                    self.collapse(restorePreviousApp: false)
                }
                self.evaluateFullscreenVisibility()
            }
        }

        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.evaluateFullscreenVisibility()
                // Follow-up check once macOS finishes the Space slide animation
                try? await Task.sleep(for: .milliseconds(250))
                self?.evaluateFullscreenVisibility()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.updateWindowFrame(animated: false)
                self.evaluateFullscreenVisibility()
                if !self.isHiddenForFullscreen {
                    self.panel?.orderFrontRegardless()
                }
            }
        }

        screensWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.updateWindowFrame(animated: false)
                self.evaluateFullscreenVisibility()
                if !self.isHiddenForFullscreen {
                    self.panel?.orderFrontRegardless()
                }
            }
        }

        fullscreenPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { break }
                self.evaluateFullscreenVisibility()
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
                        guard controller.viewModel.isTabAvailable("palette") else { return }
                        if controller.viewModel.presentation == .expanded && controller.viewModel.selectedTabID == "palette" {
                            controller.collapse(restorePreviousApp: true)
                        } else {
                            controller.expand(tabID: "palette")
                        }
                    } else if id == 2 {
                        guard controller.viewModel.isTabAvailable("clipboard") else { return }
                        if controller.viewModel.presentation == .expanded && controller.viewModel.selectedTabID == "clipboard" {
                            controller.collapse(restorePreviousApp: true)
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
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if let screensWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(screensWakeObserver)
            self.screensWakeObserver = nil
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
        fullscreenPollTask?.cancel()
        fullscreenPollTask = nil
    }
}
