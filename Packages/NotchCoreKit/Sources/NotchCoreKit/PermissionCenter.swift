import AppKit
import ApplicationServices
import AVFoundation

@MainActor
@Observable
public final class PermissionCenter {
    public private(set) var cameraAuthorized: Bool = false
    public private(set) var accessibilityAuthorized: Bool = false

    public init() {
        refresh()
    }

    public func refresh() {
        cameraAuthorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        accessibilityAuthorized = AXIsProcessTrusted()
    }

    public func requestCameraAccess() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            cameraAuthorized = true
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            cameraAuthorized = granted
            return granted
        default:
            cameraAuthorized = false
            return false
        }
    }

    public func promptAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        accessibilityAuthorized = AXIsProcessTrustedWithOptions(options)
    }

    public func openSystemSettings(for kind: PermissionKind) {
        let urlString: String
        switch kind {
        case .camera:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        case .accessibility:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .automation:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
