import AppKit
import ApplicationServices
import Foundation
import NotchCoreKit
import SwiftUI

@MainActor
@Observable
public final class KeyboardCleaningLockModule: LiveActivityProvider, ToastProvider, HeaderQuickActionProvider, HomeCardProvider {
    public let id = "keyboard-cleaning"
    public let displayName = "Keyboard Cleaning Lock"
    public let iconSystemName = "keyboard.badge.eye"
    public let requiredPermissions: [PermissionKind] = [.accessibility]
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 27
    public let cardSize: HomeCardSize = .compact
    public let headerActionOrder = 20

    public func currentHeaderAction() -> HeaderQuickAction {
        HeaderQuickAction(
            id: "hdr-clean-lock",
            iconSystemName: isLocked ? "lock.fill" : "lock.open",
            helpText: isLocked ? "Unlock keyboard (\(secondsRemaining)s)" : "Lock keyboard for cleaning (⌘⎋ unlocks)",
            isActive: isLocked,
            activeAccentName: "orange"
        ) { [weak self] in
            if self?.isLocked == true {
                self?.unlock()
            } else {
                self?.lockKeyboard(durationSeconds: 60, cleanScreen: false)
            }
        }
    }

    public private(set) var isLocked: Bool = false
    public private(set) var isCleanScreenActive: Bool = false
    public private(set) var secondsRemaining: Int = 0
    public private(set) var statusMessage: String?

    @ObservationIgnored private nonisolated(unsafe) var eventTap: CFMachPort?
    @ObservationIgnored private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private nonisolated(unsafe) var blackoutWindows: [NSWindow] = []
    @ObservationIgnored private nonisolated(unsafe) var countdownTask: Task<Void, Never>?

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init() {
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
    }

    deinit {
        countdownTask?.cancel()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        let wins = blackoutWindows
        if !wins.isEmpty {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    for win in wins {
                        win.orderOut(nil)
                        win.close()
                    }
                }
            } else {
                DispatchQueue.main.async {
                    for win in wins {
                        win.orderOut(nil)
                        win.close()
                    }
                }
            }
        }
    }

    public func start() async {
        state = .running
    }

    public func stop() async {
        unlock()
        state = .stopped
    }

    public func lockKeyboard(durationSeconds: Int = 60, cleanScreen: Bool = false) {
        guard AXIsProcessTrusted() else {
            NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
            statusMessage = "Grant Accessibility permission to lock keys."
            toastContinuation?.yield(NotchToast(
                title: "Accessibility Required",
                subtitle: "Enable NotchCore in Accessibility to lock keyboard",
                iconSystemName: "lock.shield",
                accentColorName: "orange",
                targetTabID: "settings",
                duration: 3.5
            ))
            return
        }

        unlock()
        statusMessage = nil

        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let module = Unmanaged<KeyboardCleaningLockModule>.fromOpaque(userInfo).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let activeTap = module.eventTap {
                        CGEvent.tapEnable(tap: activeTap, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                // Unlock shortcut: Command + Escape (keyCode 53)
                if type == .keyDown {
                    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                    if keyCode == 53 && event.flags.contains(.maskCommand) {
                        Task { @MainActor in
                            module.unlock()
                        }
                        return nil
                    }
                }
                return nil // Swallow all keys while cleaning
            },
            userInfo: selfPtr
        ) else {
            statusMessage = "Could not create keyboard lock tap."
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.isLocked = true
        self.secondsRemaining = durationSeconds

        if cleanScreen {
            showBlackoutScreens()
        }

        publishActivity()
        toastContinuation?.yield(NotchToast(
            title: cleanScreen ? "Clean Screen & Keyboard Locked" : "Keyboard Locked",
            subtitle: "Press ⌘⎋ anytime to unlock immediately",
            iconSystemName: "lock.fill",
            accentColorName: "orange",
            targetTabID: "home",
            duration: 2.8
        ))

        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { break }
                if self.secondsRemaining <= 1 {
                    self.unlock()
                    break
                }
                self.secondsRemaining -= 1
                self.publishActivity()
            }
        }
    }

    public func unlock() {
        countdownTask?.cancel()
        countdownTask = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        eventTap = nil
        runLoopSource = nil

        hideBlackoutScreens()

        let wasLocked = isLocked
        isLocked = false
        secondsRemaining = 0
        activitiesContinuation?.yield([])

        if wasLocked {
            toastContinuation?.yield(NotchToast(
                title: "Keyboard Unlocked",
                subtitle: "Ready to type again",
                iconSystemName: "lock.open.fill",
                accentColorName: "green",
                targetTabID: "home",
                duration: 2.0
            ))
        }
    }

    private func showBlackoutScreens() {
        hideBlackoutScreens()
        isCleanScreenActive = true
        for screen in NSScreen.screens {
            let win = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.isReleasedWhenClosed = false
            win.backgroundColor = .black
            win.isOpaque = true
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            win.ignoresMouseEvents = false

            let label = NSTextField(labelWithString: "Clean Screen Active • Press ⌘⎋ to unlock")
            label.textColor = NSColor.white.withAlphaComponent(0.28)
            label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            let container = NSView(frame: screen.frame)
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -36)
            ])
            win.contentView = container
            win.orderFrontRegardless()
            blackoutWindows.append(win)
        }
    }

    private func hideBlackoutScreens() {
        for win in blackoutWindows {
            win.orderOut(nil)
            win.close()
        }
        blackoutWindows.removeAll()
        isCleanScreenActive = false
    }

    private func publishActivity() {
        guard isLocked else {
            activitiesContinuation?.yield([])
            return
        }
        activitiesContinuation?.yield([
            LiveActivityItem(
                id: "kbd-clean-lock",
                moduleID: id,
                title: isCleanScreenActive ? "Clean Screen" : "Keys Locked",
                subtitle: "\(secondsRemaining)s • ⌘⎋",
                iconSystemName: "lock.fill",
                accentColorName: "orange",
                priority: .criticalApproval,
                isAnimated: false
            )
        ])
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(KeyboardCleaningCardView(module: self))
    }
}

private struct KeyboardCleaningCardView: View {
    let module: KeyboardCleaningLockModule

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("Clean Lock", icon: "keyboard.badge.eye", tint: module.isLocked ? NotchTheme.amber : NotchTheme.textSecondary) {
                if module.isLocked {
                    NotchMicroBadge("\(module.secondsRemaining)s", tint: NotchTheme.amber)
                }
            }

            Text(module.statusMessage ?? "Lock keys to wipe safely. ⌘⎋ unlocks instantly.")
                .font(.system(size: 11))
                .foregroundStyle(NotchTheme.textSecondary)
                .lineLimit(2)

            Spacer(minLength: 2)

            HStack(spacing: 6) {
                if module.isLocked {
                    Button("Unlock Now") { module.unlock() }
                        .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.green, isProminent: true))
                } else {
                    Button("Lock Keys") { module.lockKeyboard(durationSeconds: 60, cleanScreen: false) }
                        .buttonStyle(NotchPillButtonStyle())
                    Button("Clean Screen") { module.lockKeyboard(durationSeconds: 60, cleanScreen: true) }
                        .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.amber))
                }
            }
        }
    }
}
