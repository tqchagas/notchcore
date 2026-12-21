import AppKit
import CoreGraphics
import Foundation

public struct OnScreenWindowSnapshot: Equatable, Sendable {
    public let ownerName: String
    public let ownerPID: pid_t
    public let layer: Int
    public let bounds: CGRect

    public init(ownerName: String, ownerPID: pid_t, layer: Int, bounds: CGRect) {
        self.ownerName = ownerName
        self.ownerPID = ownerPID
        self.layer = layer
        self.bounds = bounds
    }
}

public enum NotchFullscreenDetector {
    private static let ignoredOwners: Set<String> = [
        "Window Server",
        "Dock",
        "Wallpaper",
        "ControlCenter",
        "SystemUIServer",
        "NotificationCenter",
        "Spotlight"
    ]

    /// Detects whether `screen` is currently presenting a full-screen Space or borderless full-screen app/video.
    /// Uses only geometry/layer metadata from `CGWindowListCopyWindowInfo` (no Screen Recording permission needed).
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
            return OnScreenWindowSnapshot(
                ownerName: owner,
                ownerPID: pid,
                layer: layer,
                bounds: CGRect(x: x, y: y, width: w, height: h)
            )
        }

        let globalMenuBarAutoHide = UserDefaults.standard.bool(forKey: "_HIHideMenuBar")
        return evaluate(
            windows: snapshots,
            targetScreenFrame: quartzFrame,
            topBarHeight: topBarHeight,
            globalMenuBarAutoHide: globalMenuBarAutoHide,
            ownPID: ProcessInfo.processInfo.processIdentifier
        )
    }

    public static func evaluate(
        windows: [OnScreenWindowSnapshot],
        targetScreenFrame: CGRect,
        topBarHeight: CGFloat,
        globalMenuBarAutoHide: Bool,
        ownPID: pid_t
    ) -> Bool {
        let screenW = targetScreenFrame.width
        let screenH = targetScreenFrame.height
        guard screenW > 0, screenH > 0 else { return false }

        let tolerance: CGFloat = 4.0
        var hasStatusBarOnScreen = false
        var hasUsableFullAppWindow = false

        for w in windows {
            if w.ownerPID == ownPID { continue }

            // Check whether this window belongs horizontally to the target display.
            let intersection = w.bounds.intersection(targetScreenFrame)
            let onTargetDisplay: Bool
            if !intersection.isNull && intersection.width > 1 && intersection.height > 1 {
                onTargetDisplay = true
            } else {
                // Full-screen hidden titlebars can sit just above targetScreenFrame.minY (same X span).
                let xOverlap = min(w.bounds.maxX, targetScreenFrame.maxX) - max(w.bounds.minX, targetScreenFrame.minX)
                onTargetDisplay = xOverlap >= screenW * 0.8 && w.bounds.maxY <= targetScreenFrame.minY && w.bounds.maxY >= targetScreenFrame.minY - 140
            }
            guard onTargetDisplay else { continue }

            // Menu bar status items sit at kCGStatusWindowLevel (25) inside the top bar strip.
            if w.layer == 25 && w.bounds.minY >= targetScreenFrame.minY - 2 && w.bounds.minY < targetScreenFrame.minY + topBarHeight + 4 {
                hasStatusBarOnScreen = true
                continue
            }

            if ignoredOwners.contains(w.ownerName) { continue }

            // Signal 1: Native macOS Full-Screen Space overlay/backdrop strip at layer 26
            // (AppKit creates a full-width NSMainMenuWindowLevel+2 strip at top of fullscreen Spaces).
            if w.layer == 26
                && w.bounds.width >= screenW - tolerance
                && abs(w.bounds.minY - targetScreenFrame.minY) <= tolerance {
                return true
            }

            // Signal 2: Borderless full-screen app/video covering 100% of the target display
            // (including the menu bar / notch top strip — never true for regular desktop windows).
            if w.layer >= 0 && w.layer < 25
                && w.bounds.width >= screenW - tolerance
                && w.bounds.height >= screenH - tolerance
                && abs(w.bounds.minX - targetScreenFrame.minX) <= tolerance
                && abs(w.bounds.minY - targetScreenFrame.minY) <= tolerance {
                return true
            }

            // Track full-width, full-usable-height app windows (macOS "Scale to fit below built-in camera" fullscreen).
            if w.layer >= 0 && w.layer < 25
                && w.bounds.width >= screenW - tolerance
                && w.bounds.height >= (screenH - topBarHeight - tolerance)
                && abs(w.bounds.minX - targetScreenFrame.minX) <= tolerance {
                hasUsableFullAppWindow = true
            }
        }

        // Signal 3: On a normal Desktop Space (without global menu bar auto-hide), layer-25 status bar
        // items are visible. In Full-Screen Spaces (or fullscreen video), status bar items disappear
        // while the fullscreen app fills the entire usable display below the notch.
        if !globalMenuBarAutoHide && !hasStatusBarOnScreen && hasUsableFullAppWindow {
            return true
        }

        return false
    }
}
