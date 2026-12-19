import AppKit
@preconcurrency import AVFoundation
import Foundation
import NotchCoreKit
import SwiftUI

@MainActor
@Observable
public final class CameraMirrorModule: NotchTabProvider {
    public let id = "camera-mirror"
    public let displayName = "Camera Mirror"
    public let iconSystemName = "video.fill"
    public let requiredPermissions: [PermissionKind] = [.camera]
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let tabID = "mirror"
    public let tabTitle = "Mirror"
    public let tabIcon = "video.fill"
    public let defaultTabOrder = 45
    public let requiresKeyFocus = false

    public var isFlippedHorizontally: Bool = true
    public private(set) var permissionDenied: Bool = false

    private let permissions: PermissionCenter

    public init(permissions: PermissionCenter) {
        self.permissions = permissions
    }

    public func start() async {
        state = .running
    }

    public func stop() async {
        state = .stopped
    }

    public func requestCameraIfNeeded() async -> Bool {
        let granted = await permissions.requestCameraAccess()
        permissionDenied = !granted
        return granted
    }

    public func makeTabView() -> AnyView {
        AnyView(CameraMirrorTabView(module: self, permissions: permissions))
    }
}

private struct CameraMirrorTabView: View {
    @Bindable var module: CameraMirrorModule
    let permissions: PermissionCenter
    @State private var authorized = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if authorized {
                CameraPreviewRepresentable(mirrored: module.isFlippedHorizontally)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(12)

                HStack(spacing: 8) {
                    Button {
                        module.isFlippedHorizontally.toggle()
                    } label: {
                        Label(module.isFlippedHorizontally ? "Mirrored" : "Normal", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.65), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                }
                .padding(22)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.6))
                    Text("Camera Mirror")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Quickly check your look before a call. Camera stops the instant you leave this tab.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                    Button("Enable Camera") {
                        Task {
                            authorized = await module.requestCameraIfNeeded()
                            if !authorized {
                                permissions.openSystemSettings(for: .camera)
                            }
                        }
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.blue, isProminent: true))
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            authorized = await module.requestCameraIfNeeded()
        }
    }
}

private final class CameraPreviewNSView: NSView {
    private nonisolated(unsafe) let session = AVCaptureSession()
    private let previewLayer = AVCaptureVideoPreviewLayer()
    private let queue = DispatchQueue(label: "com.notchcore.mirror.camera")

    var isMirrored: Bool = true {
        didSet { updateMirrorTransform() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        previewLayer.session = session
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)
        startCapture()
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        updateMirrorTransform()
        CATransaction.commit()
    }

    private func updateMirrorTransform() {
        previewLayer.setAffineTransform(isMirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
    }

    private func startCapture() {
        let captureSession = session
        queue.async {
            captureSession.beginConfiguration()
            captureSession.sessionPreset = .high
            if let device = AVCaptureDevice.default(for: .video),
               let input = try? AVCaptureDeviceInput(device: device),
               captureSession.canAddInput(input) {
                captureSession.addInput(input)
            }
            captureSession.commitConfiguration()
            captureSession.startRunning()
        }
    }

    nonisolated func stopCapture() {
        let captureSession = session
        queue.async {
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }

    deinit {
        stopCapture()
    }
}

private struct CameraPreviewRepresentable: NSViewRepresentable {
    let mirrored: Bool

    func makeNSView(context: Context) -> CameraPreviewNSView {
        let v = CameraPreviewNSView()
        v.isMirrored = mirrored
        return v
    }

    func updateNSView(_ nsView: CameraPreviewNSView, context: Context) {
        nsView.isMirrored = mirrored
    }

    static func dismantleNSView(_ nsView: CameraPreviewNSView, coordinator: ()) {
        nsView.stopCapture()
    }
}
