import AppKit
import Foundation
import NotchCoreKit

public struct NotchDisplayMetrics: Equatable, Sendable {
    public let screenFrame: NSRect
    public let hasHardwareNotch: Bool
    public let hardwareNotchWidth: CGFloat
    public let hardwareNotchHeight: CGFloat
    public let maxCollapsedWidth: CGFloat
    public let topInset: CGFloat

    public init(
        screenFrame: NSRect,
        hasHardwareNotch: Bool,
        hardwareNotchWidth: CGFloat,
        hardwareNotchHeight: CGFloat,
        maxCollapsedWidth: CGFloat,
        topInset: CGFloat
    ) {
        self.screenFrame = screenFrame
        self.hasHardwareNotch = hasHardwareNotch
        self.hardwareNotchWidth = hardwareNotchWidth
        self.hardwareNotchHeight = hardwareNotchHeight
        self.maxCollapsedWidth = maxCollapsedWidth
        self.topInset = topInset
    }
}

public enum NotchGeometry {
    @MainActor
    public static func resolveScreen(targetDisplayID: UInt32) -> NSScreen? {
        if targetDisplayID != 0,
           let matched = NSScreen.screens.first(where: { screen in
               (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == targetDisplayID
           }) {
            return matched
        }
        return NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    @MainActor
    public static func metrics(for screen: NSScreen, settings: SettingsStore) -> NotchDisplayMetrics {
        let frame = screen.frame
        if let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea,
           right.minX > left.maxX {
            let notchWidth = right.minX - left.maxX
            let notchHeight = max(left.height, right.height, 32)
            // Keep at least 120pt breathing room on each side for menu bar items
            let available = max(notchWidth + 140, frame.width - 420)
            return NotchDisplayMetrics(
                screenFrame: frame,
                hasHardwareNotch: true,
                hardwareNotchWidth: notchWidth,
                hardwareNotchHeight: notchHeight,
                maxCollapsedWidth: min(available, notchWidth + 320),
                topInset: 0
            )
        }

        let pillWidth = CGFloat(settings.virtualPillWidth)
        let offset = CGFloat(settings.virtualPillVerticalOffset)
        return NotchDisplayMetrics(
            screenFrame: frame,
            hasHardwareNotch: false,
            hardwareNotchWidth: pillWidth,
            hardwareNotchHeight: 34,
            maxCollapsedWidth: min(frame.width - 360, pillWidth + 280),
            topInset: offset
        )
    }

    public static func collapsedSize(
        metrics: NotchDisplayMetrics,
        activityCount: Int
    ) -> CGSize {
        let extraWidth = CGFloat(max(0, activityCount)) * 84
        let width = min(metrics.maxCollapsedWidth, metrics.hardwareNotchWidth + extraWidth)
        return CGSize(width: max(metrics.hardwareNotchWidth, width), height: metrics.hardwareNotchHeight)
    }

    public static func panelFrame(
        metrics: NotchDisplayMetrics,
        contentSize: CGSize
    ) -> NSRect {
        let x = metrics.screenFrame.midX - (contentSize.width / 2.0)
        let y = metrics.screenFrame.maxY - metrics.topInset - contentSize.height
        return NSRect(x: x, y: y, width: contentSize.width, height: contentSize.height)
    }
}
