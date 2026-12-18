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
}
