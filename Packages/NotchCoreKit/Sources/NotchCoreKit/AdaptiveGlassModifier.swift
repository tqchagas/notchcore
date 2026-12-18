import AppKit
import SwiftUI

public struct VisualEffectBackground: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    ) {
        self.material = material
        self.blendingMode = blendingMode
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

public struct AdaptiveGlassSurface<S: InsettableShape>: ViewModifier {
    private let shape: S
    private let interactive: Bool
    private let tintOpacity: Double

    public init(shape: S, interactive: Bool = true, tintOpacity: Double = 0.72) {
        self.shape = shape
        self.interactive = interactive
        self.tintOpacity = tintOpacity
    }

    public func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .background(Color.black.opacity(0.45), in: shape)
                .glassEffect(
                    interactive ? .regular.tint(Color.black.opacity(0.35)).interactive() : .regular.tint(Color.black.opacity(0.35)),
                    in: shape
                )
        } else {
            content
                .background {
                    ZStack {
                        VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                        Color.black.opacity(tintOpacity)
                    }
                    .clipShape(shape)
                }
                .overlay {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.22),
                                    Color.white.opacity(0.06)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                }
        }
    }
}

public extension View {
    func adaptiveGlass<S: InsettableShape>(
        in shape: S,
        interactive: Bool = true,
        tintOpacity: Double = 0.72
    ) -> some View {
        modifier(AdaptiveGlassSurface(shape: shape, interactive: interactive, tintOpacity: tintOpacity))
    }
}
