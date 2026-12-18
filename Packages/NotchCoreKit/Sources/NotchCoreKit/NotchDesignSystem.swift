import SwiftUI

/// Unified Apple-grade visual design language for NotchCore (inspired by Dynamic Island & Notchy).
public enum NotchTheme {
    // MARK: - Obsidian Elevation Palette
    public static let housingTop = Color.black
    public static let housingBottom = Color(red: 0.035, green: 0.035, blue: 0.045)
    public static let cardSurface = Color(red: 0.112, green: 0.112, blue: 0.124)      // #1C1C1F
    public static let cardSurfaceHover = Color(red: 0.138, green: 0.138, blue: 0.152) // #232327
    public static let insetSurface = Color.white.opacity(0.075)
    public static let pillSurface = Color.white.opacity(0.10)
    public static let pillSurfaceHover = Color.white.opacity(0.17)

    // MARK: - Text Hierarchy
    public static let textPrimary = Color.white
    public static let textSecondary = Color(red: 0.56, green: 0.56, blue: 0.58)       // #8E8E93
    public static let textTertiary = Color.white.opacity(0.38)

    // MARK: - Vibrant Apple Accents
    public static let green = Color(red: 0.19, green: 0.82, blue: 0.35)               // #30D158
    public static let amber = Color(red: 1.00, green: 0.62, blue: 0.04)               // #FF9F0A
    public static let red = Color(red: 1.00, green: 0.27, blue: 0.23)                 // #FF453A
    public static let purple = Color(red: 0.75, green: 0.35, blue: 0.95)              // #BF5AF2
    public static let blue = Color(red: 0.04, green: 0.52, blue: 1.00)                // #0A84FF
    public static let cyan = Color(red: 0.00, green: 0.74, blue: 1.00)                // #00BCFE

    public static func accent(named name: String) -> Color {
        switch name.lowercased() {
        case "green": return green
        case "orange", "amber": return amber
        case "red": return red
        case "purple": return purple
        case "blue": return blue
        case "cyan": return cyan
        default: return blue
        }
    }

    // MARK: - Specular Hairline Borders
    public static let cardBorderGradient = LinearGradient(
        colors: [Color.white.opacity(0.14), Color.white.opacity(0.04)],
        startPoint: .top,
        endPoint: .bottom
    )

    public static let housingBorderGradient = LinearGradient(
        colors: [Color.white.opacity(0.02), Color.white.opacity(0.09), Color.white.opacity(0.16)],
        startPoint: .top,
        endPoint: .bottom
    )

    // MARK: - Dynamic Island Physics
    public static let morphSpring = Animation.spring(response: 0.34, dampingFraction: 0.80, blendDuration: 0.1)
    public static let snappySpring = Animation.spring(response: 0.24, dampingFraction: 0.84)
    public static let toastSpring = Animation.spring(response: 0.32, dampingFraction: 0.76)

    public static let cardRadius: CGFloat = 16
}

/// Bespoke card title bar matching Notchy's clean iconography and optional trailing metadata.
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

            ZStack(alignment: .leading) {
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
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard let onScrub else { return }
                        let ratio = min(1, max(0, Double(drag.location.x / w)))
                        onScrub(ratio)
                    }
            )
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

    var body: some View {
        let baseFill: Color = {
            if isProminent, let tint {
                return tint.opacity(configuration.isPressed ? 0.72 : (isHovering ? 0.95 : 0.85))
            }
            if let tint {
                return tint.opacity(configuration.isPressed ? 0.28 : (isHovering ? 0.26 : 0.18))
            }
            return Color.white.opacity(configuration.isPressed ? 0.20 : (isHovering ? 0.16 : 0.10))
        }()

        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isProminent ? .white : (tint ?? Color.white.opacity(0.92)))
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(baseFill, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color.white.opacity(isProminent ? 0.18 : 0.08), lineWidth: 0.5)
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
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (tint == .white ? Color.white.opacity(0.12) : tint.opacity(0.18)),
                in: Capsule()
            )
    }
}
