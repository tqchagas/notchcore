import Foundation

public enum HookConfigInstaller {
    private static let claudeMarker = "notchcore-hook"
    private static let codexStartMarker = "# >>> NotchCore Codex Notify >>>"
    private static let codexEndMarker = "# <<< NotchCore Codex Notify <<<"
    private static let codexSavedNotifyPrefix = "# notchcore-original-notify-b64: "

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
        let hooksURL = codexHooksURL(forConfigURL: configURL)
        if isCodexHooksJSONInstalled(hooksURL: hooksURL) {
            return true
        }
        guard let content = try? String(contentsOf: configURL, encoding: .utf8) else {
            return false
        }
        return content.contains(codexStartMarker)
    }

    public static func codexHooksURL(forConfigURL configURL: URL) -> URL {
        configURL.deletingLastPathComponent().appendingPathComponent("hooks.json")
    }

    public static func isCodexHooksJSONInstalled(hooksURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: hooksURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else {
            return false
        }
        return claudeEvents.contains { event in
            guard let list = hooks[event] as? [[String: Any]] else { return false }
            return containsNotchCoreHook(in: list)
        }
    }

    public static func installCodexHooks(configURL: URL, hookBinaryPath: String) throws {
        try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var content = ""
        if FileManager.default.fileExists(atPath: configURL.path) {
            try createBackupIfNeeded(for: configURL)
            content = try String(contentsOf: configURL, encoding: .utf8)
        }

        // Preserve any previously saved original notify line before stripping our fenced block.
        var originalNotifySnippet = extractSavedOriginalCodexNotify(from: content)
        content = removeCodexBlock(from: content)

        // Check for any existing root-level `notify = [...]` so we never emit duplicate TOML keys.
        let extracted = extractAndRemoveRootCodexNotify(from: content)
        content = extracted.remainingContent
        if let found = extracted.removedNotifyBlock, !found.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            originalNotifySnippet = found
        }

        var notifyArgs = [hookBinaryPath, "codex", "--event", "notify"]
        if let originalNotifySnippet {
            let chained = parseTomlStringArray(from: originalNotifySnippet)
            for item in chained {
                notifyArgs.append("--chain-arg")
                notifyArgs.append(item)
            }
        }

        var blockLines: [String] = [codexStartMarker]
        if let originalNotifySnippet, let b64 = originalNotifySnippet.data(using: .utf8)?.base64EncodedString() {
            blockLines.append("\(codexSavedNotifyPrefix)\(b64)")
        }
        let serializedArgs = notifyArgs.map { tomlString($0) }.joined(separator: ", ")
        blockLines.append("notify = [\(serializedArgs)]")
        blockLines.append(codexEndMarker)
        let block = blockLines.joined(separator: "\n")

        // Insert at TOML root scope (before the first [table] section) so Codex parses `notify` at top level.
        let updated = insertCodexBlockAtRoot(block, into: content)
        try updated.write(to: configURL, atomically: true, encoding: .utf8)

        // Also install full lifecycle & approval hooks in ~/.codex/hooks.json (Codex CLI hooks framework).
        let hooksURL = codexHooksURL(forConfigURL: configURL)
        try installCodexHooksJSON(hooksURL: hooksURL, hookBinaryPath: hookBinaryPath)
    }

    public static func installCodexHooksJSON(hooksURL: URL, hookBinaryPath: String) throws {
        try FileManager.default.createDirectory(at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: hooksURL.path) {
            try createBackupIfNeeded(for: hooksURL)
            let data = try Data(contentsOf: hooksURL)
            if let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                root = existing
            }
        }

        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        let toolScopedEvents: Set<String> = ["PreToolUse", "PostToolUse", "PermissionRequest"]
        for event in claudeEvents {
            var entries = Self.removingNotchCoreHooks(from: (hooks[event] as? [[String: Any]]) ?? [])
            var hookCmd: [String: Any] = [
                "type": "command",
                "command": "\(quoted(hookBinaryPath)) codex --event \(event)"
            ]
            if event == "PermissionRequest" {
                hookCmd["timeout"] = 120
            } else {
                hookCmd["timeout"] = 10
            }
            var entry: [String: Any] = [
                "hooks": [hookCmd]
            ]
            if toolScopedEvents.contains(event) {
                entry["matcher"] = ".*"
            }
            entries.append(entry)
            hooks[event] = entries
        }

        root["hooks"] = hooks
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: hooksURL, options: .atomic)
    }

    public static func uninstallCodexHooks(configURL: URL) throws {
        if FileManager.default.fileExists(atPath: configURL.path) {
            let content = try String(contentsOf: configURL, encoding: .utf8)
            let savedOriginal = extractSavedOriginalCodexNotify(from: content)
            var updated = removeCodexBlock(from: content)
            if let savedOriginal, !savedOriginal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Only restore if no root notify already exists.
                if extractAndRemoveRootCodexNotify(from: updated).removedNotifyBlock == nil {
                    updated = insertCodexBlockAtRoot(savedOriginal, into: updated)
                }
            }
            try updated.write(to: configURL, atomically: true, encoding: .utf8)
        }

        let hooksURL = codexHooksURL(forConfigURL: configURL)
        try uninstallCodexHooksJSON(hooksURL: hooksURL)
    }

    public static func uninstallCodexHooksJSON(hooksURL: URL) throws {
        guard FileManager.default.fileExists(atPath: hooksURL.path) else { return }
        let data = try Data(contentsOf: hooksURL)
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

        if root.isEmpty {
            try? FileManager.default.removeItem(at: hooksURL)
        } else {
            let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try out.write(to: hooksURL, options: .atomic)
        }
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

        if isCodexInstalled(configURL: codexURL) {
            let tomlContent = (try? String(contentsOf: codexURL, encoding: .utf8)) ?? ""
            let hooksURL = codexHooksURL(forConfigURL: codexURL)
            let hooksContent = (try? String(contentsOf: hooksURL, encoding: .utf8)) ?? ""
            let needsTomlSync = !tomlContent.contains(expectedToml) || hasDuplicateRootCodexNotify(in: tomlContent)
            let needsHooksSync = !isCodexHooksJSONInstalled(hooksURL: hooksURL) || !hooksContent.contains(expectedQuoted)
            if needsTomlSync || needsHooksSync {
                if (try? installCodexHooks(configURL: codexURL, hookBinaryPath: hookBinaryPath)) != nil {
                    updated.append("codex")
                }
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

    private static func extractSavedOriginalCodexNotify(from content: String) -> String? {
        guard let startRange = content.range(of: codexStartMarker),
              let endRange = content.range(of: codexEndMarker, range: startRange.upperBound..<content.endIndex) else {
            return nil
        }
        let block = String(content[startRange.lowerBound..<endRange.upperBound])
        for line in block.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(codexSavedNotifyPrefix) {
                let b64 = String(trimmed.dropFirst(codexSavedNotifyPrefix.count)).trimmingCharacters(in: .whitespaces)
                if let data = Data(base64Encoded: b64),
                   let decoded = String(data: data, encoding: .utf8) {
                    return decoded
                }
            }
        }
        return nil
    }

    private static func hasDuplicateRootCodexNotify(in content: String) -> Bool {
        let lines = content.components(separatedBy: "\n")
        var count = 0
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") && !t.hasPrefix("#") { break }
            if isRootNotifyAssignmentLine(t) {
                count += 1
            }
        }
        return count > 1
    }

    private static func isRootNotifyAssignmentLine(_ trimmedLine: String) -> Bool {
        guard trimmedLine.hasPrefix("notify") else { return false }
        let rest = trimmedLine.dropFirst("notify".count).drop(while: { $0 == " " || $0 == "\t" })
        return rest.first == "="
    }

    /// Removes any top-level `notify = ...` assignment (single-line or multi-line array) in TOML root scope.
    private static func extractAndRemoveRootCodexNotify(from content: String) -> (remainingContent: String, removedNotifyBlock: String?) {
        let lines = content.components(separatedBy: "\n")
        var keptLines: [String] = []
        var removedBlocks: [String] = []
        var inTableSection = false
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)

            if !inTableSection && t.hasPrefix("[") && !t.hasPrefix("#") {
                inTableSection = true
            }

            if !inTableSection && isRootNotifyAssignmentLine(t) {
                var captured = [line]
                var depth = bracketBalance(in: line)
                while depth > 0 && (i + 1) < lines.count {
                    i += 1
                    captured.append(lines[i])
                    depth += bracketBalance(in: lines[i])
                }
                removedBlocks.append(captured.joined(separator: "\n"))
                i += 1
                continue
            }

            keptLines.append(line)
            i += 1
        }

        let remaining = keptLines.joined(separator: "\n")
        return (remaining, removedBlocks.first)
    }

    private static func bracketBalance(in line: String) -> Int {
        var inDoubleQuotes = false
        var inSingleQuotes = false
        var escaped = false
        var balance = 0

        for ch in line {
            if escaped {
                escaped = false
                continue
            }
            if inDoubleQuotes {
                if ch == "\\" { escaped = true }
                else if ch == "\"" { inDoubleQuotes = false }
                continue
            }
            if inSingleQuotes {
                if ch == "'" { inSingleQuotes = false }
                continue
            }
            if ch == "#" { break }
            if ch == "\"" { inDoubleQuotes = true }
            else if ch == "'" { inSingleQuotes = true }
            else if ch == "[" { balance += 1 }
            else if ch == "]" { balance -= 1 }
        }
        return balance
    }

    /// Extracts string elements from a TOML string array assignment like `notify = ["/path/app", "turn-ended"]`.
    private static func parseTomlStringArray(from assignment: String) -> [String] {
        guard let openIdx = assignment.firstIndex(of: "[") else { return [] }
        var items: [String] = []
        var i = assignment.index(after: openIdx)

        while i < assignment.endIndex {
            let ch = assignment[i]
            if ch == "]" { break }
            if ch == "#" {
                while i < assignment.endIndex && assignment[i] != "\n" {
                    i = assignment.index(after: i)
                }
                continue
            }
            if ch == "\"" {
                i = assignment.index(after: i)
                var value = ""
                var escaped = false
                while i < assignment.endIndex {
                    let c = assignment[i]
                    if escaped {
                        switch c {
                        case "n": value.append("\n")
                        case "t": value.append("\t")
                        case "r": value.append("\r")
                        case "\\": value.append("\\")
                        case "\"": value.append("\"")
                        default: value.append(c)
                        }
                        escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == "\"" {
                        break
                    } else {
                        value.append(c)
                    }
                    i = assignment.index(after: i)
                }
                items.append(value)
            } else if ch == "'" {
                i = assignment.index(after: i)
                var value = ""
                while i < assignment.endIndex && assignment[i] != "'" {
                    value.append(assignment[i])
                    i = assignment.index(after: i)
                }
                items.append(value)
            }
            if i < assignment.endIndex {
                i = assignment.index(after: i)
            }
        }
        return items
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
