import Foundation

/// Centralized branding & identifiers so the codename can be rebranded from one place.
public enum AppBranding {
    public static let displayName = "NotchCore"
    public static let bundleIdentifier = "com.notchcore.app"
    public static let keychainService = "com.notchcore.app"
    public static let appSupportSubdirectory = "NotchCore"
    public static let ipcSocketFilename = "ipc.sock"
    public static let githubRepositoryURL = URL(string: "https://github.com/tqchagas/notchcore")!
    public static let githubReleasesURL = URL(string: "https://github.com/tqchagas/notchcore/releases")!

    public static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    public static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    public static var versionDisplayString: String {
        "v\(appVersion) (\(buildNumber))"
    }

    /// Returns the path to the bundled `notchcore-hook` CLI helper when running from a packaged `.app`.
    public static var bundledHookBinaryPath: String? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/notchcore-hook")
            .standardizedFileURL.path
        return FileManager.default.isExecutableFile(atPath: bundled) ? bundled : nil
    }

    public static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(appSupportSubdirectory, isDirectory: true)
    }

    public static var ipcSocketURL: URL {
        appSupportDirectory.appendingPathComponent(ipcSocketFilename)
    }
}
