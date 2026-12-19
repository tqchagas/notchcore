import AppKit
import Foundation
import NotchCoreKit
import SwiftUI
import Testing
@testable import NotchShell

@Suite("NotchShell Tests")
struct NotchShellTests {
    @Test("Collapsed pill size grows with active Live Activities and caps at maxCollapsedWidth")
    func collapsedSizeGrowth() {
        let metrics = NotchDisplayMetrics(
            screenFrame: NSRect(x: 0, y: 0, width: 1512, height: 982),
            hasHardwareNotch: true,
            hardwareNotchWidth: 180,
            hardwareNotchHeight: 34,
            maxCollapsedWidth: 600,
            topInset: 0
        )

        let idle = NotchGeometry.collapsedSize(metrics: metrics, activityCount: 0)
        #expect(idle.width == 200) // 180 + 2 * 10pt concave ears
        #expect(idle.height == 34)

        let one = NotchGeometry.collapsedSize(metrics: metrics, activityCount: 1)
        #expect(one.width == 436) // 180 + 236 symmetric wings + 20 ears

        let two = NotchGeometry.collapsedSize(metrics: metrics, activityCount: 2)
        #expect(two.width == 536)

        let capped = NotchGeometry.collapsedSize(metrics: metrics, activityCount: 5)
        #expect(capped.width == 600)
    }

    @Test("Panel frame centers horizontally and anchors to top of screen")
    func panelFrameAnchoring() {
        let metrics = NotchDisplayMetrics(
            screenFrame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            hasHardwareNotch: false,
            hardwareNotchWidth: 210,
            hardwareNotchHeight: 34,
            maxCollapsedWidth: 490,
            topInset: 6
        )

        let frame = NotchGeometry.panelFrame(metrics: metrics, contentSize: CGSize(width: 640, height: 380))
        #expect(frame.origin.x == 400.0)
        #expect(frame.origin.y == 514.0)
        #expect(frame.width == 640.0)
        #expect(frame.height == 380.0)
    }

    @Test("ViewModel requires key focus on settings and key-focus overlays and omits disabled tabs")
    @MainActor
    func viewModelFocusAndTabs() {
        let suite = "notchcore.shelltests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = ModuleRegistry(settings: SettingsStore(defaults: defaults))
        let vm = NotchShellViewModel(registry: registry)

        #expect(vm.availableTabIDs() == ["home", "ai", "tools", "settings"])
        #expect(!vm.isTabAvailable("processes"))
        #expect(!vm.isTabAvailable("shelf"))

        vm.presentation = .expanded
        vm.selectedTabID = "settings"
        #expect(vm.currentTabRequiresKeyFocus)

        vm.presentation = .collapsed
        #expect(!vm.currentTabRequiresKeyFocus)
        registry.liveActivities.updateOverlay(
            OverlayRequest(id: "ov-1", moduleID: "agent", priority: .criticalApproval, requiresKeyFocus: true) {
                AnyView(EmptyView())
            },
            for: "agent"
        )
        #expect(vm.currentTabRequiresKeyFocus)
    }
}
