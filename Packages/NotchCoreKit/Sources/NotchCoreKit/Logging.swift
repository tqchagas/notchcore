import OSLog

public enum NotchLogger {
    public static let subsystem = AppBranding.bundleIdentifier

    public static let shell = Logger(subsystem: subsystem, category: "shell")
    public static let ipc = Logger(subsystem: subsystem, category: "ipc")
    public static let aiUsage = Logger(subsystem: subsystem, category: "aiusage")
    public static let agent = Logger(subsystem: subsystem, category: "agent")
    public static let shellActivity = Logger(subsystem: subsystem, category: "shellactivity")
    public static let terminal = Logger(subsystem: subsystem, category: "terminal")
    public static let nowPlaying = Logger(subsystem: subsystem, category: "nowplaying")
    public static let clipboard = Logger(subsystem: subsystem, category: "clipboard")
    public static let faceUnlock = Logger(subsystem: subsystem, category: "faceunlock")
    public static let keychain = Logger(subsystem: subsystem, category: "keychain")
}
