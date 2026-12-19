import Foundation

public enum HookConfigInstaller {
    private static let claudeMarker = "notchcore-hook"
    private static let codexStartMarker = "# >>> NotchCore Codex Notify >>>"
    private static let codexEndMarker = "# <<< NotchCore Codex Notify <<<"

    private static let claudeEvents = [
        "SessionStart",
        "PreToolUse",
        "PostToolUse",
        "Stop",
        "PermissionRequest"
    ]

    public static func isClaudeInstalled(settingsURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: settingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else {
            return false
        }
        return claudeEvents.contains { event in
            guard let list = hooks[event] as? [[String: Any]] else { return false }
            return containsNotchCoreHook(in: list)
        }
    }

    public static func installClaudeHooks(settingsURL: URL, hookBinaryPath: String) throws {
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            try createBackupIfNeeded(for: settingsURL)
            let data = try Data(contentsOf: settingsURL)
            if let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                root = existing
            }
        }

        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        for event in claudeEvents {
            var entries = (hooks[event] as? [[String: Any]]) ?? []
            entries.removeAll { entryContainsNotchCore($0) }
            entries.append([
                "matcher": "*",
                "hooks": [
                    [
                        "type": "command",
                        "command": "\(quoted(hookBinaryPath)) claude --event \(event)"
                    ]
                ]
            ])
            hooks[event] = entries
        }

        root["hooks"] = hooks
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: settingsURL, options: .atomic)
    }

    public static func uninstallClaudeHooks(settingsURL: URL) throws {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return }
        let data = try Data(contentsOf: settingsURL)
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = root["hooks"] as? [String: Any] else {
            return
        }

        for (event, rawValue) in hooks {
            guard var entries = rawValue as? [[String: Any]] else { continue }
            entries.removeAll { entryContainsNotchCore($0) }
            if entries.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = entries
            }
        }

        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }

        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: settingsURL, options: .atomic)
    }

    public static func isCodexInstalled(configURL: URL) -> Bool {
        guard let content = try? String(contentsOf: configURL, encoding: .utf8) else {
            return false
        }
        return content.contains(codexStartMarker)
    }

    public static func installCodexHooks(configURL: URL, hookBinaryPath: String) throws {
        try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var content = ""
        if FileManager.default.fileExists(atPath: configURL.path) {
            try createBackupIfNeeded(for: configURL)
            content = try String(contentsOf: configURL, encoding: .utf8)
        }

        content = removeCodexBlock(from: content)
        let block = """
        \(codexStartMarker)
        notify = [\(tomlString(hookBinaryPath)), "codex", "--event", "notify"]
        \(codexEndMarker)
        """

        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = trimmed.isEmpty ? block + "\n" : trimmed + "\n\n" + block + "\n"
        try updated.write(to: configURL, atomically: true, encoding: .utf8)
    }

    public static func uninstallCodexHooks(configURL: URL) throws {
        guard FileManager.default.fileExists(atPath: configURL.path) else { return }
        let content = try String(contentsOf: configURL, encoding: .utf8)
        let updated = removeCodexBlock(from: content)
        try updated.write(to: configURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Antigravity (~/.gemini/config/hooks.json)

    private static let antigravityHookKey = "notchcore"

    public static func isAntigravityInstalled(hooksURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: hooksURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return root[antigravityHookKey] != nil
    }

    public static func installAntigravityHooks(hooksURL: URL, hookBinaryPath: String) throws {
        try FileManager.default.createDirectory(at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: hooksURL.path) {
            try createBackupIfNeeded(for: hooksURL)
            let data = try Data(contentsOf: hooksURL)
            if let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                root = existing
            }
        }

        let bin = quoted(hookBinaryPath)
        let notchCoreHook: [String: Any] = [
            "enabled": true,
            "SessionStart": [
                [
                    "type": "command",
                    "command": "\(bin) antigravity --event SessionStart",
                    "timeout": 10
                ]
            ],
            "PreInvocation": [
                [
                    "type": "command",
                    "command": "\(bin) antigravity --event PreInvocation",
                    "timeout": 10
                ]
            ],
            "PreToolUse": [
                [
                    "matcher": "*",
                    "hooks": [
                        [
                            "type": "command",
                            "command": "\(bin) antigravity --event PreToolUse",
                            "timeout": 120
                        ]
                    ]
                ]
            ],
            "PostToolUse": [
                [
                    "matcher": "*",
                    "hooks": [
                        [
                            "type": "command",
                            "command": "\(bin) antigravity --event PostToolUse",
                            "timeout": 10
                        ]
                    ]
                ]
            ],
            "Stop": [
                [
                    "type": "command",
                    "command": "\(bin) antigravity --event Stop",
                    "timeout": 10
                ]
            ]
        ]

        root[antigravityHookKey] = notchCoreHook
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: hooksURL, options: .atomic)
    }

    public static func uninstallAntigravityHooks(hooksURL: URL) throws {
        guard FileManager.default.fileExists(atPath: hooksURL.path) else { return }
        let data = try Data(contentsOf: hooksURL)
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        root.removeValue(forKey: antigravityHookKey)
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: hooksURL, options: .atomic)
    }

    private static func removeCodexBlock(from content: String) -> String {
        guard let startRange = content.range(of: codexStartMarker),
              let endRange = content.range(of: codexEndMarker, range: startRange.upperBound..<content.endIndex) else {
            return content
        }
        var mutable = content
        let fullRange = startRange.lowerBound..<endRange.upperBound
        mutable.removeSubrange(fullRange)
        return mutable.trimmingCharacters(in: .whitespacesAndNewlines) + (mutable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n")
    }

    private static func containsNotchCoreHook(in entries: [[String: Any]]) -> Bool {
        entries.contains { entryContainsNotchCore($0) }
    }

    private static func entryContainsNotchCore(_ entry: [String: Any]) -> Bool {
        if let hooks = entry["hooks"] as? [[String: Any]] {
            return hooks.contains { ($0["command"] as? String)?.contains(claudeMarker) == true }
        }
        return (entry["command"] as? String)?.contains(claudeMarker) == true
    }

    private static func createBackupIfNeeded(for url: URL) throws {
        let backupURL = url.appendingPathExtension("bak")
        if !FileManager.default.fileExists(atPath: backupURL.path) {
            try FileManager.default.copyItem(at: url, to: backupURL)
        }
    }

    private static func quoted(_ path: String) -> String {
        if path.contains(" ") {
            return "\"\(path)\""
        }
        return path
    }

    private static func tomlString(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
