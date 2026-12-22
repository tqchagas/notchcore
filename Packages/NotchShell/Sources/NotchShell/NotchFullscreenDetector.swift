import AppKit
import CoreGraphics
import Foundation
import IOKit.pwr_mgt

public struct OnScreenWindowSnapshot: Equatable, Sendable {
    public let ownerName: String
    public let ownerPID: pid_t
    public let layer: Int
    public let alpha: Double
    public let bounds: CGRect

    public init(ownerName: String, ownerPID: pid_t, layer: Int, alpha: Double = 1.0, bounds: CGRect) {
        self.ownerName = ownerName
        self.ownerPID = ownerPID
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
    }
}

public enum NotchFullscreenDetector {
    private static let ignoredOwners: Set<String> = [
        "Window Server",
        "Dock",
        "Wallpaper",
        "Control Center",
        "ControlCenter",
        "SystemUIServer",
        "NotificationCenter",
        "Spotlight",
        "Screenshot",
        "screencaptureui",
        "System Events",
        "UniversalControl",
        "AirPlayUIAgent"
    ]

    private static let chromiumBrowsers: Set<String> = [
        "Google Chrome",
        "Google Chrome Canary",
        "Google Chrome Beta",
        "Chromium",
        "Brave Browser",
        "Microsoft Edge",
        "Arc",
        "Vivaldi",
        "Opera",
        "Dia",
        "Comet"
    ]

    private static let nonChromiumBrowsers: Set<String> = [
        "Safari",
        "Safari Technology Preview",
        "Firefox",
        "Firefox Developer Edition",
        "Zen",
        "Zen Browser",
        "Orion"
    ]

    private static let dedicatedMediaPlayers: Set<String> = [
        "VLC",
        "IINA",
        "QuickTime Player",
        "TV",
        "mpv",
        "Infuse",
        "Movist",
        "Movist Pro",
        "Elmedia Player",
        "Plex",
        "Stremio",
        "Jellyfin Media Player",
        "Kodi",
        "Netflix",
        "Prime Video"
    ]

    /// Detects whether `screen` is currently presenting **immersive / video fullscreen**
    /// (e.g., YouTube `[ ]` video fullscreen, VLC/IINA/QuickTime fullscreen, full-bleed games/presentations)
    /// while intentionally returning `false` for normal browsing or coding inside regular macOS Full-Screen Spaces
    /// (such as Chrome with visible tabs/toolbar or iTerm2/Xcode).
    @MainActor
    public static func isScreenInFullscreen(_ screen: NSScreen) -> Bool {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let quartzFrame = CGRect(
            x: screen.frame.origin.x,
            y: primaryHeight - screen.frame.maxY,
            width: screen.frame.width,
            height: screen.frame.height
        )

        let topBarHeight: CGFloat = {
            if let left = screen.auxiliaryTopLeftArea,
               let right = screen.auxiliaryTopRightArea,
               right.minX > left.maxX {
                return max(left.height, right.height, 32)
            }
            return max(24, screen.frame.maxY - screen.visibleFrame.maxY)
        }()

        let snapshots: [OnScreenWindowSnapshot] = rawList.compactMap { entry in
            guard let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let x = boundsDict["X"] as? Double,
                  let y = boundsDict["Y"] as? Double,
                  let w = boundsDict["Width"] as? Double,
                  let h = boundsDict["Height"] as? Double else {
                return nil
            }
            let owner = entry[kCGWindowOwnerName as String] as? String ?? ""
            let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            return OnScreenWindowSnapshot(
                ownerName: owner,
                ownerPID: pid,
                layer: layer,
                alpha: alpha,
                bounds: CGRect(x: x, y: y, width: w, height: h)
            )
        }

        let globalMenuBarAutoHide = UserDefaults.standard.bool(forKey: "_HIHideMenuBar")
        let displaySleepPIDs = activeDisplaySleepAssertionPIDs()
        return evaluate(
            windows: snapshots,
            targetScreenFrame: quartzFrame,
            topBarHeight: topBarHeight,
            globalMenuBarAutoHide: globalMenuBarAutoHide,
            displaySleepAssertionPIDs: displaySleepPIDs,
            ownPID: ProcessInfo.processInfo.processIdentifier
        )
    }

    public static func evaluate(
        windows: [OnScreenWindowSnapshot],
        targetScreenFrame: CGRect,
        topBarHeight: CGFloat,
        globalMenuBarAutoHide: Bool,
        displaySleepAssertionPIDs: Set<pid_t> = [],
        ownPID: pid_t
    ) -> Bool {
        let screenW = targetScreenFrame.width
        let screenH = targetScreenFrame.height
        guard screenW > 0, screenH > 0 else { return false }

        let tolerance: CGFloat = 4.0
        var hasStatusBarOnScreen = false
        var fullscreenSpaceOwners: Set<pid_t> = []
        var usableFullAppOwners: [(pid: pid_t, name: String)] = []
        var hiddenToolbarOwners: Set<pid_t> = []

        for w in windows {
            if w.ownerPID == ownPID { continue }

            let intersection = w.bounds.intersection(targetScreenFrame)
            let horizontallyMatches = (min(w.bounds.maxX, targetScreenFrame.maxX) - max(w.bounds.minX, targetScreenFrame.minX)) >= screenW * 0.8
            let isSlidAboveTop = horizontallyMatches
                && w.bounds.maxY <= targetScreenFrame.minY + 1
                && w.bounds.maxY >= targetScreenFrame.minY - 220

            let onTargetDisplay = (!intersection.isNull && intersection.width > 1 && intersection.height > 1) || isSlidAboveTop
            guard onTargetDisplay else { continue }

            // Menu bar status items sit at kCGStatusWindowLevel (25) inside the top bar strip.
            if w.layer == 25 && w.bounds.minY >= targetScreenFrame.minY - 2 && w.bounds.minY < targetScreenFrame.minY + topBarHeight + 4 {
                hasStatusBarOnScreen = true
                continue
            }

            if ignoredOwners.contains(w.ownerName) { continue }

            // Track native macOS Full-Screen Space owners (layer 26 top overlay strip).
            if w.layer == 26
                && w.bounds.width >= screenW - tolerance
                && abs(w.bounds.minY - targetScreenFrame.minY) <= tolerance {
                fullscreenSpaceOwners.insert(w.ownerPID)
                continue
            }

            // Track Chromium/browser toolbar/tab strips slid off-screen above the top edge during video/content fullscreen.
            if isSlidAboveTop
                && w.layer == 0
                && w.alpha > 0.01
                && w.bounds.width >= screenW - tolerance
                && w.bounds.height >= 24 && w.bounds.height <= 180 {
                hiddenToolbarOwners.insert(w.ownerPID)
                continue
            }

            // Only inspect normal application windows (layer == 0). System overlays like macOS Screenshot
            // (`layer == 24`, full-screen bounds) must never trigger full-screen video detection.
            guard w.layer == 0, w.alpha > 0.01 else { continue }

            // Rule 1: True full-bleed immersive fullscreen covering 100% of the display including the top notch/menu bar
            // (games, borderless video players, Keynote presentations, full-bleed HTML5 fullscreen).
            if w.bounds.width >= screenW - tolerance
                && w.bounds.height >= screenH - tolerance
                && abs(w.bounds.minX - targetScreenFrame.minX) <= tolerance
                && abs(w.bounds.minY - targetScreenFrame.minY) <= tolerance {
                return true
            }

            // Track apps filling the full below-notch usable area (macOS "Scale to fit below built-in camera").
            if w.bounds.width >= screenW - tolerance
                && w.bounds.height >= (screenH - topBarHeight - tolerance)
                && abs(w.bounds.minX - targetScreenFrame.minX) <= tolerance {
                usableFullAppOwners.append((w.ownerPID, w.ownerName))
            }
        }

        let inFullscreenSpace = !fullscreenSpaceOwners.isEmpty || (!globalMenuBarAutoHide && !hasStatusBarOnScreen)
        guard inFullscreenSpace else { return false }

        for owner in usableFullAppOwners {
            let isSpaceOwner = fullscreenSpaceOwners.isEmpty || fullscreenSpaceOwners.contains(owner.pid)
            guard isSpaceOwner else { continue }

            // Rule 2: Dedicated video/media players in fullscreen always hide the notch.
            if dedicatedMediaPlayers.contains(owner.name) {
                return true
            }

            // Rule 3: Chromium browsers (Chrome, Brave, Edge, Arc, etc.) — hide ONLY when content/video fullscreen
            // slides the tab/address toolbar off-screen above the top edge (normal browsing keeps toolbar visible at y >= 33).
            if chromiumBrowsers.contains(owner.name) {
                if hiddenToolbarOwners.contains(owner.pid) {
                    return true
                }
                continue
            }

            // Rule 4: Safari / Firefox / other browsers in a Full-Screen Space while actively holding a display-sleep
            // video assertion (e.g. fullscreen YouTube/Netflix playback).
            if nonChromiumBrowsers.contains(owner.name) && displaySleepAssertionPIDs.contains(owner.pid) {
                return true
            }
        }

        return false
    }

    private static func activeDisplaySleepAssertionPIDs() -> Set<pid_t> {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let dict = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            return []
        }
        var pids = Set<pid_t>()
        for (pidNum, assertions) in dict {
            for assertion in assertions {
                let type = assertion[kIOPMAssertionTypeKey as String] as? String ?? ""
                if type.contains("DisplaySleep") {
                    pids.insert(pidNum.int32Value)
                    break
                }
            }
        }
        return pids
    }
}
