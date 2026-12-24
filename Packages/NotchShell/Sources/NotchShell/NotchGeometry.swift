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

public struct NotchDisplayOption: Identifiable, Equatable, Sendable {
    public let id: UInt32
    public let name: String
    public let hasHardwareNotch: Bool

    public init(id: UInt32, name: String, hasHardwareNotch: Bool) {
        self.id = id
        self.name = name
        self.hasHardwareNotch = hasHardwareNotch
    }
}

public enum NotchGeometry {
    /// Width of the concave top ear on each side of `NotchShape`.
    public static let earWidth: CGFloat = 10
    /// Diameter of the detached circular secondary Live Activity mini-island.
    public static let detachedIslandDiameter: CGFloat = 32
    /// Horizontal gap between the main notch edge and the detached circular mini-island.
    public static let detachedIslandGap: CGFloat = 8
    /// Total horizontal slot reserved on each side when a detached mini-island is shown
    /// so the main notch remains pixel-centered over the physical camera cutout.
    public static let detachedIslandSlotWidth: CGFloat = detachedIslandDiameter + detachedIslandGap

    @MainActor
    public static func availableDisplays() -> [NotchDisplayOption] {
        NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {
                return nil
            }
            let hasNotch: Bool = {
                guard let left = screen.auxiliaryTopLeftArea,
                      let right = screen.auxiliaryTopRightArea else { return false }
                return right.minX > left.maxX
            }()
            let name = screen.localizedName.isEmpty ? "Display \(id)" : screen.localizedName
            return NotchDisplayOption(id: id, name: name, hasHardwareNotch: hasNotch)
        }
    }

    @MainActor
    public static func resolveScreen(targetDisplayID: UInt32) -> NSScreen? {
        if targetDisplayID != 0,
           let matched = NSScreen.screens.first(where: { screen in
               (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == targetDisplayID
           }) {
            return matched
        }
        return NSScreen.screens.first(where: { screen in
            guard let left = screen.auxiliaryTopLeftArea,
                  let right = screen.auxiliaryTopRightArea else { return false }
            return right.minX > left.maxX
        })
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
            let available = max(notchWidth + 180, frame.width - 420)
            return NotchDisplayMetrics(
                screenFrame: frame,
                hasHardwareNotch: true,
                hardwareNotchWidth: notchWidth,
                hardwareNotchHeight: notchHeight,
                maxCollapsedWidth: min(available, notchWidth + 420),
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

    public static func collapsedMainBodySize(
        metrics: NotchDisplayMetrics,
        hasPrimaryActivity: Bool,
        compactWings: Bool = false
    ) -> CGSize {
        let earPadding = metrics.hasHardwareNotch ? (earWidth * 2) : 0
        guard hasPrimaryActivity else {
            return CGSize(
                width: metrics.hardwareNotchWidth + earPadding,
                height: metrics.hardwareNotchHeight
            )
        }
        let wingPairWidth: CGFloat = compactWings ? 124 : 220
        let width = min(metrics.maxCollapsedWidth, metrics.hardwareNotchWidth + wingPairWidth + earPadding)
        return CGSize(width: max(metrics.hardwareNotchWidth + earPadding, width), height: metrics.hardwareNotchHeight)
    }

    public static func collapsedSize(
        metrics: NotchDisplayMetrics,
        activityCount: Int,
        compactPrimary: Bool = false
    ) -> CGSize {
        let main = collapsedMainBodySize(
            metrics: metrics,
            hasPrimaryActivity: activityCount > 0,
            compactWings: compactPrimary
        )
        guard activityCount >= 2 else { return main }
        return CGSize(
            width: main.width + (detachedIslandSlotWidth * 2),
            height: main.height
        )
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
