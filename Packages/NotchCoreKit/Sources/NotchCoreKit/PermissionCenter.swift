import AppKit
import ApplicationServices
import AVFoundation

public extension Notification.Name {
    /// Posted before opening macOS TCC permission dialogs, System Settings, or external auth flows
    /// so the high-level Notch panel collapses cleanly out of the way.
    static let notchCoreRequestCollapse = Notification.Name("com.notchcore.requestCollapse")
}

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
            NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
            try? await Task.sleep(for: .milliseconds(180))
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            cameraAuthorized = granted
            return granted
        default:
            cameraAuthorized = false
            return false
        }
    }

    public func promptAccessibility() {
        NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            self?.accessibilityAuthorized = AXIsProcessTrustedWithOptions(options)
        }
    }

    public func openSystemSettings(for kind: PermissionKind) {
        NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
        let urlString: String
        switch kind {
        case .camera:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        case .accessibility:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .automation:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        case .calendar:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
        }
        if let url = URL(string: urlString) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
