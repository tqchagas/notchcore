import SwiftUI

public enum AIProviderBrand: String, Equatable, Sendable, CaseIterable {
    case claude
    case codex
    case antigravity

    public static func from(source: String) -> AIProviderBrand? {
        let raw = source
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "brand:", with: "")
        if raw.contains("claude") || raw.contains("anthropic") {
            return .claude
        }
        if raw.contains("codex") || raw.contains("openai") || raw.contains("gpt") {
            return .codex
        }
        if raw.contains("antigravity") || raw == "agy" || raw.contains("gemini") {
            return .antigravity
        }
        return nil
    }

    public static func fromIconName(_ iconName: String) -> AIProviderBrand? {
        guard iconName.hasPrefix("brand:") else { return nil }
        return from(source: iconName)
    }

    public var iconToken: String {
        "brand:\(rawValue)"
    }

    public var brandColor: Color {
        switch self {
        case .claude:
            return Color(red: 0.85, green: 0.47, blue: 0.34) // Anthropic terracotta #D97757
        case .codex:
            return Color(red: 0.06, green: 0.64, blue: 0.50) // OpenAI emerald #10A37F
        case .antigravity:
            return Color(red: 0.52, green: 0.45, blue: 0.98) // Antigravity indigo-violet
        }
    }

    public var secondaryWaveColor: Color {
        switch self {
        case .claude:
            return Color(red: 0.98, green: 0.75, blue: 0.56)
        case .codex:
            return Color(red: 0.45, green: 0.94, blue: 0.78)
        case .antigravity:
            return Color(red: 0.30, green: 0.85, blue: 0.96)
        }
    }

    public var accentColorName: String {
        switch self {
        case .claude: return "orange"
        case .codex: return "green"
        case .antigravity: return "purple"
        }
    }
}

/// Crisp vector brand mark for Claude (Anthropic starburst), GPT/Codex (OpenAI 6-petal knot),
/// and Antigravity (arched A-wing delta mark).
public struct AIProviderBrandIcon: View {
    public let brand: AIProviderBrand
    public var size: CGFloat
    public var color: Color?

    public init(brand: AIProviderBrand, size: CGFloat = 14, color: Color? = nil) {
        self.brand = brand
        self.size = size
        self.color = color
    }

    public var body: some View {
        Group {
            switch brand {
            case .claude:
                ClaudeStarburstShape()
                    .fill(color ?? brand.brandColor)
            case .codex:
                OpenAIBlossomView(color: color ?? .white, size: size)
            case .antigravity:
                if let color {
                    AntigravityWingShape()
                        .fill(color)
                } else {
                    AntigravityWingShape()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.28, green: 0.66, blue: 1.0),
                                    Color(red: 0.62, green: 0.42, blue: 1.0),
                                    Color(red: 0.95, green: 0.44, blue: 0.68)
                                ],
                                startPoint: .bottomLeading,
                                endPoint: .topTrailing
                            )
                        )
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// Authentic Claude / Anthropic 12-ray starburst mark.
private struct ClaudeStarburstShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) * 0.48
        let rayCount = 12
        var path = Path()

        // Central core
        let coreR = radius * 0.20
        path.addEllipse(in: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2))

        for i in 0..<rayCount {
            // Slight organic asymmetry matching the Claude spark mark
            let baseAngle = (Double(i) / Double(rayCount)) * (2.0 * .pi) - (.pi / 2.0)
            let lengthFactor: CGFloat = (i % 2 == 0) ? 1.0 : 0.84
            let rayLen = radius * lengthFactor
            let halfBaseW = radius * 0.085
            let halfTipW = radius * 0.055

            let cosA = CGFloat(cos(baseAngle))
            let sinA = CGFloat(sin(baseAngle))
            let perpX = -sinA
            let perpY = cosA

            let innerR = radius * 0.14
            let p1 = CGPoint(x: center.x + cosA * innerR + perpX * halfBaseW, y: center.y + sinA * innerR + perpY * halfBaseW)
            let p2 = CGPoint(x: center.x + cosA * rayLen + perpX * halfTipW, y: center.y + sinA * rayLen + perpY * halfTipW)
            let p3 = CGPoint(x: center.x + cosA * rayLen - perpX * halfTipW, y: center.y + sinA * rayLen - perpY * halfTipW)
            let p4 = CGPoint(x: center.x + cosA * innerR - perpX * halfBaseW, y: center.y + sinA * innerR - perpY * halfBaseW)

            path.move(to: p1)
            path.addLine(to: p2)
            path.addArc(
                center: CGPoint(x: center.x + cosA * rayLen, y: center.y + sinA * rayLen),
                radius: halfTipW,
                startAngle: .radians(baseAngle + .pi / 2),
                endAngle: .radians(baseAngle - .pi / 2),
                clockwise: true
            )
            path.addLine(to: p3)
            path.addLine(to: p4)
            path.closeSubpath()
        }
        return path
    }
}

/// Authentic OpenAI / Codex 6-petal interlocking hexagonal blossom mark.
private struct OpenAIBlossomView: View {
    let color: Color
    let size: CGFloat

    var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let strokeW = max(1.15, s * 0.115)
            let loopW = s * 0.34
            let loopH = s * 0.56
            let offsetY = -s * 0.14
            let offsetX = s * 0.10

            for i in 0..<6 {
                let angle = Angle.degrees(Double(i) * 60.0)
                var ctx = context
                ctx.translateBy(x: center.x, y: center.y)
                ctx.rotate(by: angle)

                let rect = CGRect(
                    x: -loopW / 2 + offsetX,
                    y: -loopH / 2 + offsetY,
                    width: loopW,
                    height: loopH
                )
                let petal = Path(roundedRect: rect, cornerRadius: loopW * 0.48)
                ctx.stroke(
                    petal,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}

/// Authentic Antigravity (AGY) sweeping arched A-wing mark.
private struct AntigravityWingShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let x0 = rect.minX
        let y0 = rect.minY

        var path = Path()
        // Outer sweeping A-arch rising to a smooth peak
        path.move(to: CGPoint(x: x0 + w * 0.12, y: y0 + h * 0.88))
        path.addCurve(
            to: CGPoint(x: x0 + w * 0.50, y: y0 + h * 0.10),
            control1: CGPoint(x: x0 + w * 0.24, y: y0 + h * 0.44),
            control2: CGPoint(x: x0 + w * 0.36, y: y0 + h * 0.10)
        )
        path.addCurve(
            to: CGPoint(x: x0 + w * 0.88, y: y0 + h * 0.88),
            control1: CGPoint(x: x0 + w * 0.64, y: y0 + h * 0.10),
            control2: CGPoint(x: x0 + w * 0.76, y: y0 + h * 0.44)
        )
        // Right foot returning inward along a lifted floating curve
        path.addCurve(
            to: CGPoint(x: x0 + w * 0.50, y: y0 + h * 0.60),
            control1: CGPoint(x: x0 + w * 0.76, y: y0 + h * 0.86),
            control2: CGPoint(x: x0 + w * 0.64, y: y0 + h * 0.60)
        )
        // Left foot closing smoothly
        path.addCurve(
            to: CGPoint(x: x0 + w * 0.12, y: y0 + h * 0.88),
            control1: CGPoint(x: x0 + w * 0.36, y: y0 + h * 0.60),
            control2: CGPoint(x: x0 + w * 0.24, y: y0 + h * 0.86)
        )
        path.closeSubpath()
        return path
    }
}
