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
        let toolScopedEvents: Set<String> = ["PreToolUse", "PostToolUse", "PermissionRequest"]
        for event in claudeEvents {
            var entries = Self.removingNotchCoreHooks(from: (hooks[event] as? [[String: Any]]) ?? [])
            var entry: [String: Any] = [
                "hooks": [
                    [
                        "type": "command",
                        "command": "\(quoted(hookBinaryPath)) claude --event \(event)"
                    ]
                ]
            ]
            if toolScopedEvents.contains(event) {
                entry["matcher"] = ".*"
            }
            entries.append(entry)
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
            guard let existingEntries = rawValue as? [[String: Any]] else { continue }
            let entries = Self.removingNotchCoreHooks(from: existingEntries)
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

        // Insert at TOML root scope (before the first [table] section) so Codex parses `notify` at top level.
        let updated = insertCodexBlockAtRoot(block, into: content)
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

    /// Re-points any already-installed hook configs to `hookBinaryPath` (e.g. after moving NotchCore to `/Applications`).
    /// Never installs hooks that were not already enabled by the user.
    @discardableResult
    public static func syncInstalledHooksIfNeeded(
        antigravityURL: URL,
        claudeURL: URL,
        codexURL: URL,
        hookBinaryPath: String
    ) -> [String] {
        var updated: [String] = []
        let expectedQuoted = quoted(hookBinaryPath)
        let expectedToml = tomlString(hookBinaryPath)

        if isAntigravityInstalled(hooksURL: antigravityURL),
           let content = try? String(contentsOf: antigravityURL, encoding: .utf8),
           !content.contains(expectedQuoted) {
            if (try? installAntigravityHooks(hooksURL: antigravityURL, hookBinaryPath: hookBinaryPath)) != nil {
                updated.append("antigravity")
            }
        }

        if isClaudeInstalled(settingsURL: claudeURL),
           let content = try? String(contentsOf: claudeURL, encoding: .utf8),
           !content.contains(expectedQuoted) {
            if (try? installClaudeHooks(settingsURL: claudeURL, hookBinaryPath: hookBinaryPath)) != nil {
                updated.append("claude")
            }
        }

        if isCodexInstalled(configURL: codexURL),
           let content = try? String(contentsOf: codexURL, encoding: .utf8),
           !content.contains(expectedToml) {
            if (try? installCodexHooks(configURL: codexURL, hookBinaryPath: hookBinaryPath)) != nil {
                updated.append("codex")
            }
        }

        return updated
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

    private static func insertCodexBlockAtRoot(_ block: String, into content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return block + "\n" }

        let lines = content.components(separatedBy: "\n")
        if let firstTableIndex = lines.firstIndex(where: { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("[") && !t.hasPrefix("#")
        }) {
            let before = lines[..<firstTableIndex].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let after = lines[firstTableIndex...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if before.isEmpty {
                return block + "\n\n" + after + "\n"
            }
            return before + "\n\n" + block + "\n\n" + after + "\n"
        }
        return trimmed + "\n\n" + block + "\n"
    }

    private static func removingNotchCoreHooks(from entries: [[String: Any]]) -> [[String: Any]] {
        var result: [[String: Any]] = []
        for var entry in entries {
            if let subHooks = entry["hooks"] as? [[String: Any]] {
                let kept = subHooks.filter { ($0["command"] as? String)?.contains(claudeMarker) != true }
                if !kept.isEmpty {
                    entry["hooks"] = kept
                    result.append(entry)
                }
            } else if (entry["command"] as? String)?.contains(claudeMarker) != true {
                result.append(entry)
            }
        }
        return result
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
        let safeCharset = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-@:+")
        if path.unicodeScalars.allSatisfy({ safeCharset.contains($0) }) && !path.isEmpty {
            return path
        }
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    private static func tomlString(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
