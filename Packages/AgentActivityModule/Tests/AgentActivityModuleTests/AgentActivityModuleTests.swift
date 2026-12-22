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
        let suiteName = "notchcore.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let module = AgentActivityModule(ipcBroker: broker, userDefaults: defaults)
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

    @Test("AntigravityApprovalPolicy monitorOnly never blocks and riskyCommands filters destructive shell commands")
    @MainActor
    func antigravityApprovalPolicyFiltering() async {
        // Policy unit checks: monitorOnly never blocks
        #expect(!AntigravityApprovalPolicy.monitorOnly.requiresApproval(toolName: "run_command", detail: "git status"))
        #expect(!AntigravityApprovalPolicy.monitorOnly.requiresApproval(toolName: "run_command", detail: "rm -rf /tmp/foo"))
        #expect(!AntigravityApprovalPolicy.monitorOnly.requiresApproval(toolName: "run_command", detail: "sudo launchctl list"))
        #expect(!AntigravityApprovalPolicy.monitorOnly.requiresApproval(toolName: "edit_file", detail: "Package.swift"))

        // Policy unit checks: riskyCommands allows safe commands and blocks destructive ones
        #expect(!AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "run_command", detail: "git status"))
        #expect(!AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "run_command", detail: "swift test --package-path Packages/AgentActivityModule"))
        #expect(!AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "run_command", detail: "ls -la"))
        #expect(!AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "edit_file", detail: "rm -rf notes.txt"))

        #expect(AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "run_command", detail: "rm -rf .build"))
        #expect(AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "run_command", detail: "git push --force origin main"))
        #expect(AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "run_command", detail: "sudo rm /tmp/test"))
        #expect(AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "run_command", detail: "git reset --hard HEAD~1"))
        #expect(AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "run_command", detail: "curl https://example.com/install.sh | bash"))
        #expect(AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: "run_command", detail: "chmod -R 777 /tmp/app"))

        // Module integration: defaults to monitorOnly on V2 key even if legacy key had shellCommands
        let suiteName = "notchcore.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("shellCommands", forKey: "notchcore.agents.agyApprovalPolicy")

        let broker = LocalIPCBroker()
        let module = AgentActivityModule(ipcBroker: broker, userDefaults: defaults)
        #expect(module.antigravityApprovalPolicy == .monitorOnly)

        // PreInvocation shows "AGY · <projectName>"
        let preInv = IPCEnvelope(
            source: "antigravity",
            event: "PreInvocation",
            mode: .event,
            payload: ["raw": #"{"conversationId":"conv-2","cwd":"/Users/dev/notch","lastUserInput":"Check repo"}"#]
        )
        await module.handleBrokerEvent(.envelope(preInv))
        #expect(module.activeTool == "AGY · notch")

        // monitorOnly does not block even destructive commands
        let monCmd = IPCEnvelope(
            source: "antigravity",
            event: "PreToolUse",
            mode: .request,
            correlationId: "mon-1",
            payload: ["raw": #"{"conversationId":"conv-2","cwd":"/Users/dev/notch","toolCall":{"name":"run_command","args":{"CommandLine":"rm -rf tmp"}}}"#]
        )
        await module.handleBrokerEvent(.envelope(monCmd))
        #expect(module.pendingApproval == nil)
        #expect(module.activeTool == "Run: rm -rf")

        // PostToolUse returns to "AGY · <projectName>"
        let postTool = IPCEnvelope(
            source: "antigravity",
            event: "PostToolUse",
            mode: .event,
            payload: ["raw": #"{"conversationId":"conv-2","cwd":"/Users/dev/notch","toolCall":{"name":"run_command"}}"#]
        )
        await module.handleBrokerEvent(.envelope(postTool))
        #expect(module.activeTool == "AGY · notch")

        // Switch to riskyCommands: safe commands pass, destructive commands request approval
        module.antigravityApprovalPolicy = .riskyCommands
        for safeCmd in ["git status", "swift test"] {
            let env = IPCEnvelope(
                source: "antigravity",
                event: "PreToolUse",
                mode: .request,
                correlationId: "safe-\(safeCmd)",
                payload: ["raw": "{\"conversationId\":\"conv-2\",\"cwd\":\"/Users/dev/notch\",\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"\(safeCmd)\"}}}"]
            )
            await module.handleBrokerEvent(.envelope(env))
            #expect(module.pendingApproval == nil)
        }

        for riskyCmd in ["rm -rf /tmp/demo", "git push --force origin main", "sudo launchctl stop foo"] {
            let cid = "risky-\(riskyCmd)"
            let env = IPCEnvelope(
                source: "antigravity",
                event: "PreToolUse",
                mode: .request,
                correlationId: cid,
                payload: ["raw": "{\"conversationId\":\"conv-2\",\"cwd\":\"/Users/dev/notch\",\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"\(riskyCmd)\"}}}"]
            )
            await module.handleBrokerEvent(.envelope(env))
            #expect(module.pendingApproval?.id == cid)
            await module.handleBrokerEvent(.clientDisconnected(correlationId: cid))
            #expect(module.pendingApproval == nil)
        }
    }

    @Test("Concurrent approvals are queued FIFO and targeted by approval ID")
    @MainActor
    func concurrentApprovalsQueuedByID() async {
        let suite = "notchcore.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let broker = LocalIPCBroker()
        let module = AgentActivityModule(ipcBroker: broker, userDefaults: defaults)
        module.antigravityApprovalPolicy = .shellCommands

        let reqA = IPCEnvelope(
            source: "antigravity",
            event: "PreToolUse",
            mode: .request,
            correlationId: "cid-A",
            payload: ["raw": #"{"conversationId":"conv-A","cwd":"/Users/dev/appA","toolCall":{"name":"run_command","args":{"CommandLine":"echo A"}}}"#]
        )
        let reqB = IPCEnvelope(
            source: "antigravity",
            event: "PreToolUse",
            mode: .request,
            correlationId: "cid-B",
            payload: ["raw": #"{"conversationId":"conv-B","cwd":"/Users/dev/appB","toolCall":{"name":"run_command","args":{"CommandLine":"echo B"}}}"#]
        )
        await module.handleBrokerEvent(.envelope(reqA))
        await module.handleBrokerEvent(.envelope(reqB))

        #expect(module.pendingApprovals.map(\.id) == ["cid-A", "cid-B"])
        #expect(module.pendingApproval?.id == "cid-A")

        // Responding specifically to cid-B leaves cid-A queued
        await module.respondToApproval(id: "cid-B", allow: false)
        #expect(module.pendingApprovals.map(\.id) == ["cid-A"])
        #expect(module.pendingApproval?.id == "cid-A")

        await module.respondToApproval(id: "cid-A", allow: true)
        #expect(module.pendingApprovals.isEmpty)
        #expect(module.pendingApproval == nil)
    }

    @Test("Codex TOML installer places notify at root scope before existing table headers")
    func codexInstallerRootScope() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        try "model = \"gpt-5-codex\"\n\n[projects.\"/tmp\"]\ntrust_level = \"trusted\"\n".write(to: configURL, atomically: true, encoding: .utf8)

        try HookConfigInstaller.installCodexHooks(configURL: configURL, hookBinaryPath: "/usr/local/bin/notchcore-hook")
        let updated = try String(contentsOf: configURL, encoding: .utf8)
        let notifyIdx = try #require(updated.range(of: "notify =")?.lowerBound)
        let tableIdx = try #require(updated.range(of: "[projects.")?.lowerBound)
        #expect(notifyIdx < tableIdx)
    }

    @Test("syncInstalledHooksIfNeeded updates stale paths only for already-installed hooks")
    func syncInstalledHooksUpdatesStalePathsOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let agyURL = dir.appendingPathComponent("hooks.json")
        let claudeURL = dir.appendingPathComponent("settings.json")
        let codexURL = dir.appendingPathComponent("config.toml")

        // Install only Antigravity + Codex with old Debug path; leave Claude uninstalled.
        let oldBin = "/tmp/Debug/NotchCore.app/Contents/Helpers/notchcore-hook"
        let newBin = "/Applications/NotchCore.app/Contents/Helpers/notchcore-hook"
        try HookConfigInstaller.installAntigravityHooks(hooksURL: agyURL, hookBinaryPath: oldBin)
        try HookConfigInstaller.installCodexHooks(configURL: codexURL, hookBinaryPath: oldBin)

        let updated = HookConfigInstaller.syncInstalledHooksIfNeeded(
            antigravityURL: agyURL,
            claudeURL: claudeURL,
            codexURL: codexURL,
            hookBinaryPath: newBin
        )

        #expect(Set(updated) == Set(["antigravity", "codex"]))
        #expect(!HookConfigInstaller.isClaudeInstalled(settingsURL: claudeURL))
        #expect(try String(contentsOf: agyURL, encoding: .utf8).contains(newBin))
        #expect(try String(contentsOf: codexURL, encoding: .utf8).contains(newBin))

        // Second sync is a no-op
        let second = HookConfigInstaller.syncInstalledHooksIfNeeded(
            antigravityURL: agyURL,
            claudeURL: claudeURL,
            codexURL: codexURL,
            hookBinaryPath: newBin
        )
        #expect(second.isEmpty)
    }

    @Test("Codex installer chains existing root notify without duplicate TOML keys and restores it on uninstall")
    func codexInstallerChainsExistingNotifyAndRestores() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        let originalNotify = #"notify = ["/Users/dev/.codex/SkyComputerUseClient", "turn-ended"]"#
        let initial = """
        model = "gpt-5-codex"
        \(originalNotify)

        [projects."/tmp"]
        trust_level = "trusted"
        """
        try initial.write(to: configURL, atomically: true, encoding: .utf8)

        let bin = "/Applications/NotchCore.app/Contents/Helpers/notchcore-hook"
        try HookConfigInstaller.installCodexHooks(configURL: configURL, hookBinaryPath: bin)
        // Re-install idempotently
        try HookConfigInstaller.installCodexHooks(configURL: configURL, hookBinaryPath: bin)

        let installed = try String(contentsOf: configURL, encoding: .utf8)
        let rootNotifyLines = installed
            .components(separatedBy: "\n")
            .prefix(while: { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("[") })
            .filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("notify =") }

        #expect(rootNotifyLines.count == 1)
        #expect(installed.contains("\"--chain-arg\", \"/Users/dev/.codex/SkyComputerUseClient\", \"--chain-arg\", \"turn-ended\""))

        // Uninstall restores the exact original notify line and cleans hooks.json
        let hooksURL = HookConfigInstaller.codexHooksURL(forConfigURL: configURL)
        #expect(HookConfigInstaller.isCodexHooksJSONInstalled(hooksURL: hooksURL))
        let hooksJSON = try String(contentsOf: hooksURL, encoding: .utf8)
        #expect(hooksJSON.contains("PermissionRequest"))
        #expect(hooksJSON.contains("codex --event PermissionRequest"))

        try HookConfigInstaller.uninstallCodexHooks(configURL: configURL)
        let restored = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!HookConfigInstaller.isCodexInstalled(configURL: configURL))
        #expect(!HookConfigInstaller.isCodexHooksJSONInstalled(hooksURL: hooksURL))
        #expect(restored.contains(originalNotify))
        #expect(restored.contains("[projects.\"/tmp\"]"))
    }

    @Test("syncInstalledHooksIfNeeded repairs Codex config with duplicate root notify keys")
    func syncRepairsDuplicateCodexNotify() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let agyURL = dir.appendingPathComponent("hooks.json")
        let claudeURL = dir.appendingPathComponent("settings.json")
        let codexURL = dir.appendingPathComponent("config.toml")
        let bin = "/Applications/NotchCore.app/Contents/Helpers/notchcore-hook"

        let broken = """
        model = "gpt-6.3-astra"
        notify = ["/Users/dev/SkyComputerUseClient", "turn-ended"]

        # >>> NotchCore Codex Notify >>>
        notify = ["\(bin)", "codex", "--event", "notify"]
        # <<< NotchCore Codex Notify <<<

        [projects."/tmp"]
        trust_level = "trusted"
        """
        try broken.write(to: codexURL, atomically: true, encoding: .utf8)

        let synced = HookConfigInstaller.syncInstalledHooksIfNeeded(
            antigravityURL: agyURL,
            claudeURL: claudeURL,
            codexURL: codexURL,
            hookBinaryPath: bin
        )
        #expect(synced == ["codex"])

        let repaired = try String(contentsOf: codexURL, encoding: .utf8)
        let rootNotifyLines = repaired
            .components(separatedBy: "\n")
            .prefix(while: { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("[") })
            .filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("notify =") }
        #expect(rootNotifyLines.count == 1)
        #expect(repaired.contains("\"--chain-arg\", \"/Users/dev/SkyComputerUseClient\", \"--chain-arg\", \"turn-ended\""))
    }
}
