import AppKit
import Darwin
import Foundation
import NotchCoreKit
import ObjectiveC.runtime
import SwiftUI

/// Dynamic bridge to macOS CoreBrightness's `KeyboardBrightnessClient` (no private SDK headers required).
final class CoreBrightnessBridge: @unchecked Sendable {
    private let client: NSObject?
    private let keyboardID: UInt64 = 1

    init() {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        if let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
            self.client = cls.init()
        } else {
            self.client = nil
        }
    }

    var isSupported: Bool {
        client != nil
    }

    func getBrightness() -> Float {
        guard let client else { return 0 }
        let sel = NSSelectorFromString("brightnessForKeyboard:")
        guard client.responds(to: sel),
              let imp = class_getMethodImplementation(type(of: client), sel) else {
            return 0
        }
        typealias Getter = @convention(c) (AnyObject, Selector, UInt64) -> Float
        let fn = unsafeBitCast(imp, to: Getter.self)
        let val = fn(client, sel, keyboardID)
        return val.isFinite ? min(1, max(0, val)) : 0
    }

    func setBrightness(_ value: Float) {
        guard let client else { return }
        let clamped = min(1, max(0, value))
        let sel = NSSelectorFromString("setBrightness:forKeyboard:")
        guard client.responds(to: sel),
              let imp = class_getMethodImplementation(type(of: client), sel) else {
            return
        }
        typealias Setter = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
        let fn = unsafeBitCast(imp, to: Setter.self)
        _ = fn(client, sel, clamped, keyboardID)
    }
}

@MainActor
@Observable
public final class KeyboardBacklightModule: InteractiveOverlayProvider, HomeCardProvider {
    public let id = "keyboard-backlight"
    public let displayName = "Keyboard Backlight"
    public let iconSystemName = "light.max"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 26
    public let cardSize: HomeCardSize = .compact

    public private(set) var brightness: Double = 0.5
    public private(set) var isSupported: Bool = false
    private var lastNonZeroBrightness: Double = 0.5

    @ObservationIgnored private let bridge = CoreBrightnessBridge()
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var overlayContinuation: AsyncStream<OverlayRequest?>.Continuation?
    @ObservationIgnored public let overlayStream: AsyncStream<OverlayRequest?>

    public init() {
        let ov = AsyncStream.makeStream(of: OverlayRequest?.self)
        self.overlayStream = ov.stream
        self.overlayContinuation = ov.continuation
        self.isSupported = bridge.isSupported
    }

    public func start() async {
        state = .running
        refresh()
    }

    public func stop() async {
        dismissTask?.cancel()
        dismissTask = nil
        overlayContinuation?.yield(nil)
        state = .stopped
    }

    public func refresh() {
        guard isSupported else { return }
        let current = Double(bridge.getBrightness())
        brightness = current
        if current > 0.05 {
            lastNonZeroBrightness = current
        }
    }

    public func setBrightness(_ value: Double, showHUD: Bool = true) {
        let clamped = min(1, max(0, value))
        brightness = clamped
        if clamped > 0.05 {
            lastNonZeroBrightness = clamped
        }
        if isSupported {
            bridge.setBrightness(Float(clamped))
        }
        if showHUD {
            presentHUD(level: clamped)
        }
    }

    public func step(delta: Double) {
        setBrightness(brightness + delta, showHUD: true)
    }

    public func toggleKill() {
        if brightness > 0.01 {
            setBrightness(0, showHUD: true)
        } else {
            setBrightness(max(0.25, lastNonZeroBrightness), showHUD: true)
        }
    }

    private func presentHUD(level: Double) {
        let req = OverlayRequest(
            id: "hud-kbd-backlight",
            moduleID: id,
            priority: .alert,
            requiresKeyFocus: false
        ) {
            AnyView(KeyboardBacklightHUDView(level: level))
        }
        overlayContinuation?.yield(req)
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            self?.overlayContinuation?.yield(nil)
        }
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(KeyboardBacklightCardView(module: self))
    }
}

private struct KeyboardBacklightHUDView: View {
    let level: Double

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: level <= 0.01 ? "light.min" : "light.max")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 20)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(0, geo.size.width * CGFloat(min(1, max(0, level)))))
                }
            }
            .frame(height: 6)

            Text("\(Int(round(level * 100)))%")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 36, alignment: .trailing)
        }
        .padding(.vertical, 6)
    }
}

private struct KeyboardBacklightCardView: View {
    let module: KeyboardBacklightModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Keyboard Light", systemImage: "light.max")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("\(Int(round(module.brightness * 100)))%")
                    .font(.caption.monospaced())
                    .foregroundStyle(.white.opacity(0.75))
            }

            Slider(
                value: Binding(
                    get: { module.brightness },
                    set: { module.setBrightness($0, showHUD: false) }
                ),
                in: 0...1
            )

            HStack(spacing: 6) {
                Button("Off") { module.setBrightness(0) }
                Button("50%") { module.setBrightness(0.5) }
                Button("100%") { module.setBrightness(1.0) }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
    }
}
