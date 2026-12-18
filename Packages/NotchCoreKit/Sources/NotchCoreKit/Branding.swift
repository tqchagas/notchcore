import Foundation

/// Centralized branding & identifiers so the codename can be rebranded from one place.
public enum AppBranding {
    public static let displayName = "NotchCore"
    public static let bundleIdentifier = "com.notchcore.app"
    public static let keychainService = "com.notchcore.app"
    public static let appSupportSubdirectory = "NotchCore"
    public static let ipcSocketFilename = "ipc.sock"

    public static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(appSupportSubdirectory, isDirectory: true)
    }

    public static var ipcSocketURL: URL {
        appSupportDirectory.appendingPathComponent(ipcSocketFilename)
    }
}
