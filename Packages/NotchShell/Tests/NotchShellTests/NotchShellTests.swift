import AppKit
import Foundation
import NotchCoreKit
import SwiftUI
import Testing
@testable import NotchShell

@Suite("NotchShell Tests")
struct NotchShellTests {
    @Test("Collapsed pill size reserves symmetrical detached mini-island slots and respects compact wings")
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
        #expect(one.width == 420) // 180 + 220 symmetric wings + 20 ears

        let oneCompact = NotchGeometry.collapsedSize(metrics: metrics, activityCount: 1, compactPrimary: true)
        #expect(oneCompact.width == 324) // 180 + 124 compact wings + 20 ears

        let two = NotchGeometry.collapsedSize(metrics: metrics, activityCount: 2)
        #expect(two.width == 500) // 420 main + 2 * 40pt symmetrical detached mini-island slots

        let twoCompact = NotchGeometry.collapsedSize(metrics: metrics, activityCount: 2, compactPrimary: true)
        #expect(twoCompact.width == 404) // 324 main + 2 * 40pt symmetrical detached mini-island slots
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

    @Test("NotchFullscreenDetector hides only for video/immersive fullscreen, not regular Chrome or iTerm2 Spaces")
    func fullscreenDetectorScenarios() {
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let ownPID: pid_t = 999

        // 1. Normal Desktop Space: maximized Chrome below notch + visible layer-25 menu bar items -> NOT hidden
        let desktopWindows = [
            OnScreenWindowSnapshot(ownerName: "Control Center", ownerPID: 100, layer: 25, bounds: CGRect(x: 1300, y: 0, width: 170, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Window Server", ownerPID: 1, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923))
        ]
        #expect(!NotchFullscreenDetector.evaluate(
            windows: desktopWindows,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            displaySleepAssertionPIDs: [200],
            ownPID: ownPID
        ))

        // 2. Normal Chrome browsing in macOS green-button Full-Screen Space (tabs at y=+33, toolbar at y=+74) -> NOT hidden!
        let chromeRegularSpaceWindows = [
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 26, alpha: 0.0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Window Server", ownerPID: 1, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 41)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 74, width: 1470, height: 80)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923))
        ]
        #expect(!NotchFullscreenDetector.evaluate(
            windows: chromeRegularSpaceWindows,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            displaySleepAssertionPIDs: [200],
            ownPID: ownPID
        ))

        // 3. iTerm2 in macOS Full-Screen Space -> NOT hidden!
        let itermSpaceWindows = [
            OnScreenWindowSnapshot(ownerName: "iTerm2", ownerPID: 250, layer: 26, alpha: 0.0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Window Server", ownerPID: 1, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "iTerm2", ownerPID: 250, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923))
        ]
        #expect(!NotchFullscreenDetector.evaluate(
            windows: itermSpaceWindows,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            ownPID: ownPID
        ))

        // 4. Chrome YouTube [ ] Video Full-Screen: tab strip slid to y=-73 & toolbar to y=-113 -> HIDDEN!
        let chromeVideoFullscreenWindows = [
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 26, alpha: 0.0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Window Server", ownerPID: 1, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: -73, width: 1470, height: 41)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: -113, width: 1470, height: 81)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923))
        ]
        #expect(NotchFullscreenDetector.evaluate(
            windows: chromeVideoFullscreenWindows,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            ownPID: ownPID
        ))

        // 5. Dedicated media player (VLC) in fullscreen Space & Safari fullscreen video with display sleep assertion -> HIDDEN!
        let vlcFullscreen = [
            OnScreenWindowSnapshot(ownerName: "VLC", ownerPID: 300, layer: 26, alpha: 0.0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "VLC", ownerPID: 300, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923))
        ]
        #expect(NotchFullscreenDetector.evaluate(
            windows: vlcFullscreen,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            ownPID: ownPID
        ))

        let safariVideoFullscreen = [
            OnScreenWindowSnapshot(ownerName: "Safari", ownerPID: 400, layer: 26, alpha: 0.0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Safari", ownerPID: 400, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923))
        ]
        #expect(NotchFullscreenDetector.evaluate(
            windows: safariVideoFullscreen,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            displaySleepAssertionPIDs: [400],
            ownPID: ownPID
        ))

        // 6. Borderless full-bleed video/game (covers 100% including top 33px) -> HIDDEN, and second-display fullscreen doesn't hide screen 0
        let borderlessFullscreen = [
            OnScreenWindowSnapshot(ownerName: "IINA", ownerPID: 350, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956))
        ]
        #expect(NotchFullscreenDetector.evaluate(
            windows: borderlessFullscreen,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: true,
            ownPID: ownPID
        ))

        let secondDisplayFullscreen = [
            OnScreenWindowSnapshot(ownerName: "Control Center", ownerPID: 100, layer: 25, bounds: CGRect(x: 1300, y: 0, width: 170, height: 33)),
            OnScreenWindowSnapshot(ownerName: "VLC", ownerPID: 300, layer: 0, bounds: CGRect(x: 1470, y: 0, width: 2560, height: 1440))
        ]
        #expect(!NotchFullscreenDetector.evaluate(
            windows: secondDisplayFullscreen,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            ownPID: ownPID
        ))

        // 7. System overlay like macOS Screenshot at layer=24 covering full display must NEVER hide the notch!
        let chromeWithScreenshotDaemonOverlay = [
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 26, alpha: 0.0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 155)),
            OnScreenWindowSnapshot(ownerName: "Window Server", ownerPID: 1, layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33)),
            OnScreenWindowSnapshot(ownerName: "Screenshot", ownerPID: 512, layer: 24, alpha: 1.0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 41)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 74, width: 1470, height: 81)),
            OnScreenWindowSnapshot(ownerName: "Google Chrome", ownerPID: 200, layer: 0, bounds: CGRect(x: 0, y: 155, width: 1470, height: 801))
        ]
        #expect(!NotchFullscreenDetector.evaluate(
            windows: chromeWithScreenshotDaemonOverlay,
            targetScreenFrame: screen,
            topBarHeight: 33,
            globalMenuBarAutoHide: false,
            ownPID: ownPID
        ))
    }
}
