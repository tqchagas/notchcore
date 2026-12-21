import Foundation

public enum ZshHookInstaller {
    private static let startMarker = "# >>> NotchCore Shell Activity >>>"
    private static let endMarker = "# <<< NotchCore Shell Activity <<<"

    public static func isInstalled(zshrcURL: URL) -> Bool {
        guard let content = try? String(contentsOf: zshrcURL, encoding: .utf8) else {
            return false
        }
        return content.contains(startMarker)
    }

    public static func install(zshrcURL: URL, hookBinaryPath: String) throws {
        var content = ""
        if FileManager.default.fileExists(atPath: zshrcURL.path) {
            let backupURL = zshrcURL.appendingPathExtension("notchcore.bak")
            if !FileManager.default.fileExists(atPath: backupURL.path) {
                try FileManager.default.copyItem(at: zshrcURL, to: backupURL)
            }
            content = try String(contentsOf: zshrcURL, encoding: .utf8)
        }

        content = removeBlock(from: content)
        let quotedBin = "'" + hookBinaryPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let block = """
        \(startMarker)
        _notchcore_preexec() {
          _notchcore_cmd="$1"
          _notchcore_seq=$(( ${_notchcore_seq:-0} + 1 ))
          _notchcore_active=1
          (\(quotedBin) shell --event start --cmd "$_notchcore_cmd" --pid "$$" --seq "$_notchcore_seq" >/dev/null 2>&1 &)
        }
        _notchcore_precmd() {
          local rc=$?
          if [[ -n "$_notchcore_active" ]]; then
            unset _notchcore_active
            (\(quotedBin) shell --event end --cmd "$_notchcore_cmd" --exit "$rc" --pid "$$" --seq "$_notchcore_seq" >/dev/null 2>&1 &)
          fi
        }
        autoload -Uz add-zsh-hook
        add-zsh-hook preexec _notchcore_preexec
        add-zsh-hook precmd _notchcore_precmd
        \(endMarker)
        """

        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = trimmed.isEmpty ? block + "\n" : trimmed + "\n\n" + block + "\n"
        try updated.write(to: zshrcURL, atomically: true, encoding: .utf8)
    }

    public static func uninstall(zshrcURL: URL) throws {
        guard FileManager.default.fileExists(atPath: zshrcURL.path) else { return }
        let content = try String(contentsOf: zshrcURL, encoding: .utf8)
        let updated = removeBlock(from: content)
        try updated.write(to: zshrcURL, atomically: true, encoding: .utf8)
    }

    /// Re-points an already-installed zsh hook block to `hookBinaryPath` if NotchCore moved (e.g. into `/Applications`).
    @discardableResult
    public static func syncIfInstalled(zshrcURL: URL, hookBinaryPath: String) -> Bool {
        guard isInstalled(zshrcURL: zshrcURL),
              let content = try? String(contentsOf: zshrcURL, encoding: .utf8) else {
            return false
        }
        let expectedQuoted = "'" + hookBinaryPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let needsUpdate = !content.contains(expectedQuoted) || !content.contains("--seq")
        guard needsUpdate else { return false }
        return (try? install(zshrcURL: zshrcURL, hookBinaryPath: hookBinaryPath)) != nil
    }

    private static func removeBlock(from content: String) -> String {
        guard let startRange = content.range(of: startMarker),
              let endRange = content.range(of: endMarker, range: startRange.upperBound..<content.endIndex) else {
            return content
        }
        var mutable = content
        mutable.removeSubrange(startRange.lowerBound..<endRange.upperBound)
        let trimmed = mutable.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "" : trimmed + "\n"
    }
}
