import Foundation
import NotchCoreKit
import Testing
@testable import AgentActivityModule

@Suite("AgentActivityModule Tests")
struct AgentActivityModuleTests {
    @Test("Claude hook installer is idempotent and preserves existing hooks")
    func claudeInstallerIdempotent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let initial = """
        {
          "hooks": {
            "PreToolUse": [
              { "matcher": "Bash", "hooks": [{ "type": "command", "command": "echo existing" }] }
            ]
          },
          "theme": "dark"
        }
        """
        try initial.write(to: settingsURL, atomically: true, encoding: .utf8)

        try HookConfigInstaller.installClaudeHooks(settingsURL: settingsURL, hookBinaryPath: "/usr/local/bin/notchcore-hook")
        try HookConfigInstaller.installClaudeHooks(settingsURL: settingsURL, hookBinaryPath: "/usr/local/bin/notchcore-hook")
        #expect(HookConfigInstaller.isClaudeInstalled(settingsURL: settingsURL))

        try HookConfigInstaller.uninstallClaudeHooks(settingsURL: settingsURL)
        #expect(!HookConfigInstaller.isClaudeInstalled(settingsURL: settingsURL))

        let after = try String(contentsOf: settingsURL, encoding: .utf8)
        #expect(after.contains("echo existing"))
        #expect(after.contains("\"theme\" : \"dark\""))
    }

    @Test("Codex TOML hook installer is idempotent and preserves existing config")
    func codexInstallerIdempotent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        try "model = \"gpt-5-codex\"\n".write(to: configURL, atomically: true, encoding: .utf8)

        try HookConfigInstaller.installCodexHooks(configURL: configURL, hookBinaryPath: "/usr/local/bin/notchcore-hook")
        #expect(HookConfigInstaller.isCodexInstalled(configURL: configURL))

        try HookConfigInstaller.uninstallCodexHooks(configURL: configURL)
        #expect(!HookConfigInstaller.isCodexInstalled(configURL: configURL))

        let after = try String(contentsOf: configURL, encoding: .utf8)
        #expect(after.contains("model = \"gpt-5-codex\""))
    }

    @Test("AgentActivityModule auto-dismisses pending approval on EOF disconnect")
    @MainActor
    func approvalDismissedOnEOF() async {
        let broker = LocalIPCBroker()
        let module = AgentActivityModule(ipcBroker: broker)

        let req = IPCEnvelope(
            source: "claude",
            event: "PermissionRequest",
            mode: .request,
            correlationId: "req-42",
            payload: ["raw": #"{"tool_name":"Bash","tool_input":{"command":"rm -rf tmp"}}"#]
        )
        await module.handleBrokerEvent(.envelope(req))
        #expect(module.pendingApproval?.id == "req-42")

        await module.handleBrokerEvent(.clientDisconnected(correlationId: "req-42"))
        #expect(module.pendingApproval == nil)
    }

    @Test("Antigravity hooks.json installer preserves other hooks and handles PreToolUse approval")
    @MainActor
    func antigravityHooksAndApproval() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let hooksURL = dir.appendingPathComponent("hooks.json")
        try #"{"lint-checker":{"enabled":true}}"#.write(to: hooksURL, atomically: true, encoding: .utf8)

        try HookConfigInstaller.installAntigravityHooks(hooksURL: hooksURL, hookBinaryPath: "/Applications/NotchCore.app/Contents/Helpers/notchcore-hook")
        #expect(HookConfigInstaller.isAntigravityInstalled(hooksURL: hooksURL))

        try HookConfigInstaller.uninstallAntigravityHooks(hooksURL: hooksURL)
        #expect(!HookConfigInstaller.isAntigravityInstalled(hooksURL: hooksURL))
        let remaining = try String(contentsOf: hooksURL, encoding: .utf8)
        #expect(remaining.contains("lint-checker"))

        let broker = LocalIPCBroker()
        let module = AgentActivityModule(ipcBroker: broker)
        module.antigravityApprovalPolicy = .shellCommands

        let agyPreTool = IPCEnvelope(
            source: "antigravity",
            event: "PreToolUse",
            mode: .request,
            correlationId: "agy-99",
            payload: ["raw": #"{"conversationId":"conv-1","cwd":"/Users/dev/notch","modelName":"Gemini 4 Neon","lastUserInput":"Run tests","toolCall":{"id":"t1","name":"run_command","args":{"CommandLine":"swift test"}}}"#]
        )
        await module.handleBrokerEvent(.envelope(agyPreTool))
        #expect(module.pendingApproval?.id == "agy-99")
        #expect(module.sessions.first?.source == "antigravity")
        #expect(module.sessions.first?.projectName == "notch")
        #expect(module.sessions.first?.status == .waitingApproval)
        #expect(module.hasAttentionNeeded)
    }

    @Test("friendlyToolDisplay produces concise human-readable actions for common tools")
    @MainActor
    func friendlyToolDisplayFormatting() {
        let run = AgentActivityModule.friendlyToolDisplay(toolName: "run_command", detail: "swift test --package-path Packages/NotchShell")
        #expect(run.title == "Run: swift test")
        #expect(run.shortTool == "Run")
        #expect(run.icon == "terminal.fill")

        let edit = AgentActivityModule.friendlyToolDisplay(toolName: "edit_file", detail: "/Users/dev/NotchRootView.swift")
        #expect(edit.title == "Edit NotchRootView.swift")
        #expect(edit.icon == "pencil.line")

        let read = AgentActivityModule.friendlyToolDisplay(toolName: "read_file", detail: "/Users/dev/SettingsStore.swift")
        #expect(read.title == "Read SettingsStore.swift")
        #expect(read.icon == "doc.text")

        let search = AgentActivityModule.friendlyToolDisplay(toolName: "search_web", detail: "macOS notch")
        #expect(search.title == "Searching web")
        #expect(search.icon == "globe")
    }
}
