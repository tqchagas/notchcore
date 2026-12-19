import AppKit
import SwiftUI

// MARK: - Environment Keys for Dual Look (Black / Liquid Glass) & Accent

private struct NotchAppearanceKey: EnvironmentKey {
    static let defaultValue: NotchAppearanceMode = .black
}

private struct NotchAccentKey: EnvironmentKey {
    static let defaultValue: NotchAccentPreset = .mint
}

public extension EnvironmentValues {
    var notchAppearance: NotchAppearanceMode {
        get { self[NotchAppearanceKey.self] }
        set { self[NotchAppearanceKey.self] = newValue }
    }

    var notchAccent: NotchAccentPreset {
        get { self[NotchAccentKey.self] }
        set { self[NotchAccentKey.self] = newValue }
    }
}

/// Unified Apple-grade visual design language for NotchCore (Black OLED + Liquid Glass).
public enum NotchTheme {
    // MARK: - Obsidian & Glass Elevation Palette
    public static let housingTop = Color.black
    public static let housingBottom = Color(red: 0.025, green: 0.025, blue: 0.032)
    public static let cardSurface = Color(red: 0.095, green: 0.095, blue: 0.106)       // #18181B
    public static let cardSurfaceHover = Color(red: 0.125, green: 0.125, blue: 0.138)  // #202023
    public static let glassCardSurface = Color.white.opacity(0.068)
    public static let glassCardSurfaceHover = Color.white.opacity(0.11)
    public static let insetSurface = Color.white.opacity(0.075)
    public static let pillSurface = Color.white.opacity(0.10)
    public static let pillSurfaceHover = Color.white.opacity(0.17)

    // MARK: - Text Hierarchy
    public static let textPrimary = Color.white
    public static let textSecondary = Color(red: 0.56, green: 0.56, blue: 0.59)        // #8E8E96
    public static let textTertiary = Color.white.opacity(0.38)

    // MARK: - Vibrant Accents (NotchClippy + Apple Human Interface)
    public static let mint = Color(red: 0.66, green: 0.94, blue: 0.78)                 // #A8F0C7
    public static let green = Color(red: 0.19, green: 0.82, blue: 0.35)                // #30D158
    public static let amber = Color(red: 1.00, green: 0.62, blue: 0.04)                // #FF9F0A
    public static let red = Color(red: 1.00, green: 0.27, blue: 0.23)                  // #FF453A
    public static let purple = Color(red: 0.75, green: 0.35, blue: 0.95)               // #BF5AF2
    public static let pink = Color(red: 0.95, green: 0.48, blue: 0.78)                 // #F27AC7
    public static let blue = Color(red: 0.04, green: 0.52, blue: 1.00)                 // #0A84FF
    public static let cyan = Color(red: 0.00, green: 0.74, blue: 1.00)                 // #00BCFE
    public static let rose = Color(red: 1.00, green: 0.45, blue: 0.62)                 // #FF739E

    public static let agentsGradient = LinearGradient(
        colors: [Color(red: 0.62, green: 0.35, blue: 0.98), Color(red: 0.94, green: 0.50, blue: 0.80)],
        startPoint: .leading,
        endPoint: .trailing
    )

    public static func accent(for preset: NotchAccentPreset) -> Color {
        switch preset {
        case .mint: return mint
        case .purple: return purple
        case .blue: return blue
        case .amber: return amber
        case .rose: return rose
        case .white: return Color(red: 0.94, green: 0.94, blue: 0.96)
        }
    }

    public static func accentForeground(for preset: NotchAccentPreset) -> Color {
        switch preset {
        case .mint, .amber, .white: return Color(red: 0.06, green: 0.09, blue: 0.08)
        case .purple, .blue, .rose: return .white
        }
    }

    public static func accent(named name: String) -> Color {
        switch name.lowercased() {
        case "mint": return mint
        case "green": return green
        case "orange", "amber": return amber
        case "red": return red
        case "purple": return purple
        case "pink", "rose": return rose
        case "blue": return blue
        case "cyan": return cyan
        default: return blue
        }
    }

    public static func cardFill(for mode: NotchAppearanceMode, hovered: Bool = false) -> Color {
        switch mode {
        case .black: return hovered ? cardSurfaceHover : cardSurface
        case .liquidGlass: return hovered ? glassCardSurfaceHover : glassCardSurface
        }
    }

    public static func cardBorder(for mode: NotchAppearanceMode) -> LinearGradient {
        switch mode {
        case .black:
            return LinearGradient(
                colors: [Color.white.opacity(0.13), Color.white.opacity(0.04)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .liquidGlass:
            return LinearGradient(
                colors: [Color.white.opacity(0.24), Color.white.opacity(0.09)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    // MARK: - Specular Hairline Borders
    public static let cardBorderGradient = LinearGradient(
        colors: [Color.white.opacity(0.14), Color.white.opacity(0.04)],
        startPoint: .top,
        endPoint: .bottom
    )

    public static let housingBorderGradient = LinearGradient(
        colors: [Color.white.opacity(0.02), Color.white.opacity(0.10), Color.white.opacity(0.18)],
        startPoint: .top,
        endPoint: .bottom
    )

    public static let liquidGlassBorderGradient = LinearGradient(
        colors: [Color.white.opacity(0.06), Color.white.opacity(0.24), Color.white.opacity(0.30)],
        startPoint: .top,
        endPoint: .bottom
    )

    // MARK: - Dynamic Island Physics
    public static let morphSpring = Animation.spring(response: 0.34, dampingFraction: 0.80, blendDuration: 0.1)
    public static let snappySpring = Animation.spring(response: 0.24, dampingFraction: 0.84)
    public static let toastSpring = Animation.spring(response: 0.32, dampingFraction: 0.76)

    public static let cardRadius: CGFloat = 16
}

/// Seamless Black or Liquid Glass housing backdrop that always merges into the hardware black notch at the top bezel.
public struct NotchHousingBackdrop: View {
    public let mode: NotchAppearanceMode
    public let hasDropdownSurface: Bool
    public let hardwareBezelHeight: CGFloat

    public init(mode: NotchAppearanceMode, hasDropdownSurface: Bool, hardwareBezelHeight: CGFloat = 34) {
        self.mode = mode
        self.hasDropdownSurface = hasDropdownSurface
        self.hardwareBezelHeight = hardwareBezelHeight
    }

    public var body: some View {
        if !hasDropdownSurface {
            Color.black
        } else if mode == .black {
            LinearGradient(
                colors: [NotchTheme.housingTop, NotchTheme.housingTop, NotchTheme.housingBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            // Liquid Glass look (inspired by NotchClippy):
            // Live frosted vibrancy behind the window + pure black top bezel fade so it merges seamlessly with the hardware notch!
            ZStack(alignment: .top) {
                VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.98), location: 0.0),
                        .init(color: Color.black.opacity(0.92), location: 0.11),
                        .init(color: Color.black.opacity(0.46), location: 0.28),
                        .init(color: Color.black.opacity(0.28), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }
}

/// Bespoke card title bar matching NotchClippy/Notchy clean iconography and optional trailing metadata.
public struct NotchCardHeader<Trailing: View>: View {
    private let title: String
    private let icon: String
    private let tint: Color
    private let trailing: Trailing

    public init(
        _ title: String,
        icon: String,
        tint: Color = NotchTheme.textSecondary,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.trailing = trailing()
    }

    public init(_ title: String, icon: String, tint: Color = NotchTheme.textSecondary) where Trailing == EmptyView {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.trailing = EmptyView()
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.88))
            Spacer(minLength: 4)
            trailing
        }
    }
}

/// Custom thick glowing capsule meter / scrubber replacing stock macOS ProgressView & Slider.
public struct NotchCapsuleBar: View {
    private let value: Double
    private let tint: Color
    private let height: CGFloat
    private let onScrub: ((Double) -> Void)?

    @State private var isHovering = false

    public init(
        value: Double,
        tint: Color = .white,
        height: CGFloat = 5,
        onScrub: ((Double) -> Void)? = nil
    ) {
        self.value = min(1, max(0, value))
        self.tint = tint
        self.height = height
        self.onScrub = onScrub
    }

    public var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let fillW = max(value > 0.005 ? height : 0, w * CGFloat(value))

            let bar = ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.14))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.88), tint],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: fillW)
                    .shadow(color: tint.opacity(0.35), radius: 3, y: 0)
            }
            .frame(height: isHovering && onScrub != nil ? height + 2 : height)
            .frame(maxHeight: .infinity, alignment: .center)

            if let onScrub {
                bar
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                let ratio = min(1, max(0, Double(drag.location.x / w)))
                                onScrub(ratio)
                            }
                    )
            } else {
                bar
            }
        }
        .frame(height: max(height + 6, 12))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovering = hovering
            }
        }
    }
}

/// Sleek translucent pill button replacing stock macOS gray `.bordered` buttons inside the notch.
public struct NotchPillButtonStyle: ButtonStyle {
    public let tint: Color?
    public let isProminent: Bool

    public init(tint: Color? = nil, isProminent: Bool = false) {
        self.tint = tint
        self.isProminent = isProminent
    }

    public func makeBody(configuration: Configuration) -> some View {
        NotchPillButtonLabel(configuration: configuration, tint: tint, isProminent: isProminent)
    }
}

private struct NotchPillButtonLabel: View {
    let configuration: ButtonStyle.Configuration
    let tint: Color?
    let isProminent: Bool
    @State private var isHovering = false

    private var prominentInk: Color {
        guard isProminent, let tint else {
            return isProminent ? .white : (tint ?? Color.white.opacity(0.92))
        }
        // Use crisp dark ink on bright pastel tints like Mint / Amber / White
        if tint == NotchTheme.mint || tint == NotchTheme.amber || tint == .white {
            return Color(red: 0.05, green: 0.08, blue: 0.07)
        }
        return .white
    }

    var body: some View {
        let baseFill: Color = {
            if isProminent, let tint {
                return tint.opacity(configuration.isPressed ? 0.78 : (isHovering ? 1.0 : 0.92))
            }
            if let tint {
                return tint.opacity(configuration.isPressed ? 0.28 : (isHovering ? 0.26 : 0.18))
            }
            return Color.white.opacity(configuration.isPressed ? 0.22 : (isHovering ? 0.17 : 0.11))
        }()

        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(prominentInk)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(baseFill, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color.white.opacity(isProminent ? 0.20 : 0.09), lineWidth: 0.5)
            }
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

public struct NotchMicroBadge: View {
    private let text: String
    private let tint: Color

    public init(_ text: String, tint: Color = .white) {
        self.text = text
        self.tint = tint
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .foregroundStyle(tint == .white ? Color.white.opacity(0.82) : tint)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(
                (tint == .white ? Color.white.opacity(0.12) : tint.opacity(0.18)),
                in: Capsule()
            )
    }
}
