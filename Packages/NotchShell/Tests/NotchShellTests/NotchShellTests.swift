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

    @Test("NotchFullscreenDetector distinguishes Desktop Space from Native and Borderless Full-Screen")
    func fullscreenDetectorScenarios() {
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let ownPID: pid_t = 999

        // 1. Normal Desktop Space: maximized Chrome below notch + visible layer-25 menu bar items -> NOT fullscreen
        let desktopWindows = [
            OnScreenWindowSnapshot(ownerName: "ControlCenter", ownerPID: 100, layer: 25, bounds: CGRect(x: 1300, y: 0, width: 170, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Window Server", ownerPID: 1, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923))
        ]
        #expect(!NotchFullscreenDetector.evaluate(
            windows: desktopWindows,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            ownPID: ownPID
        ))

        // 2. Native macOS Full-Screen Space (e.g. Chrome/YouTube): layer-26 fullscreen top strip + below-notch window -> FULLSCREEN
        let nativeFullscreenWindows = [
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 26, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Window Server", ownerPID: 1, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923))
        ]
        #expect(NotchFullscreenDetector.evaluate(
            windows: nativeFullscreenWindows,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            ownPID: ownPID
        ))

        // 3. Borderless full-screen video (covers 100% of display including top 33px) -> FULLSCREEN even with global menu bar auto-hide
        let borderlessFullscreenWindows = [
            OnScreenWindowSnapshot(ownerName: "VLC", ownerPID: 300, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956))
        ]
        #expect(NotchFullscreenDetector.evaluate(
            windows: borderlessFullscreenWindows,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: true,
            ownPID: ownPID
        ))

        // 4. Fullscreen app on a SECOND display does NOT hide the notch on screen 0
        let secondDisplayFullscreen = [
            OnScreenWindowSnapshot(ownerName: "ControlCenter", ownerPID: 100, layer: 25, bounds: CGRect(x: 1300, y: 0, width: 170, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Safari", ownerPID: 400, layer: 26, bounds: CGRect(x: 1470, y: 0, width: 2560, height: 24)),
            OnScreenWindowSnapshot(ownerName: "Safari", ownerPID: 400, layer: 0, bounds: CGRect(x: 1470, y: 0, width: 2560, height: 1440))
        ]
        #expect(!NotchFullscreenDetector.evaluate(
            windows: secondDisplayFullscreen,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            ownPID: ownPID
        ))
    }
}
