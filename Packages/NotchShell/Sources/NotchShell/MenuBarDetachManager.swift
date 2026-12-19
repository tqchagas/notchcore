import AppKit
import NotchCoreKit
import SwiftUI

@MainActor
@Observable
public final class MenuBarDetachManager: NSObject {
    public private(set) var detachedTabIDs: Set<String> = []

    @ObservationIgnored private nonisolated(unsafe) var statusItems: [String: NSStatusItem] = [:]
    @ObservationIgnored private nonisolated(unsafe) var popovers: [String: NSPopover] = [:]

    public override init() {
        super.init()
    }

    deinit {
        let items = Array(statusItems.values)
        let pops = Array(popovers.values)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                pops.forEach { $0.close() }
                items.forEach { NSStatusBar.system.removeStatusItem($0) }
            }
        } else {
            DispatchQueue.main.async {
                pops.forEach { $0.close() }
                items.forEach { NSStatusBar.system.removeStatusItem($0) }
            }
        }
    }

    public func isDetached(_ tabID: String) -> Bool {
        detachedTabIDs.contains(tabID)
    }

    public func toggleDetach(
        tabID: String,
        title: String,
        iconSystemName: String,
        settings: SettingsStore? = nil,
        content: AnyView
    ) {
        if isDetached(tabID) {
            reattach(tabID: tabID)
        } else {
            detach(tabID: tabID, title: title, iconSystemName: iconSystemName, settings: settings, content: content)
        }
    }

    public func detach(
        tabID: String,
        title: String,
        iconSystemName: String,
        settings: SettingsStore? = nil,
        content: AnyView
    ) {
        reattach(tabID: tabID)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: iconSystemName, accessibilityDescription: title)
            button.toolTip = "\(AppBranding.displayName) — \(title)"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.identifier = NSUserInterfaceItemIdentifier(tabID)
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 480, height: 380)
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentViewController = NSHostingController(
            rootView: DetachedPopoverContainerView(
                title: title,
                icon: iconSystemName,
                settings: settings,
                content: content
            ) { [weak self] in
                self?.reattach(tabID: tabID)
            }
        )

        statusItems[tabID] = item
        popovers[tabID] = popover
        detachedTabIDs.insert(tabID)

        // Defer showing by one runloop tick so WindowServer lays out the new NSStatusItem first.
        DispatchQueue.main.async { [weak popover, weak item] in
            guard let popover, let button = item?.button else { return }
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    public func reattach(tabID: String) {
        if let popover = popovers.removeValue(forKey: tabID) {
            popover.close()
        }
        if let item = statusItems.removeValue(forKey: tabID) {
            NSStatusBar.system.removeStatusItem(item)
        }
        detachedTabIDs.remove(tabID)
    }

    public func reattachAll() {
        for id in Array(detachedTabIDs) {
            reattach(tabID: id)
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let tabID = sender.identifier?.rawValue,
              let popover = popovers[tabID] else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}

private struct DetachedPopoverContainerView: View {
    let title: String
    let icon: String
    let settings: SettingsStore?
    let content: AnyView
    let onReattach: () -> Void

    var body: some View {
        let appearance = settings?.appearanceMode ?? .black
        let accent = settings?.accentPreset ?? .mint

        VStack(spacing: 0) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("Re-attach") {
                    onReattach()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.6))

            Divider().overlay(Color.white.opacity(0.12))

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.notchAppearance, appearance)
        .environment(\.notchAccent, accent)
        .background(Color(red: 0.08, green: 0.08, blue: 0.095))
        .preferredColorScheme(.dark)
    }
}
