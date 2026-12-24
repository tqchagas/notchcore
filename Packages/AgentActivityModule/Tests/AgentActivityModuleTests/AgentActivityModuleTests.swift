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

    @Test("CodexApprovalPolicy defaults to monitorOnly, filters risky commands, and skips auto_review or non-interactive modes")
    @MainActor
    func codexApprovalPolicyFilteringAndDefaults() throws {
        // Policy unit checks: monitorOnly never intercepts
        #expect(!CodexApprovalPolicy.monitorOnly.requiresApproval(toolName: "Bash", detail: "rm -rf /tmp/foo"))
        #expect(!CodexApprovalPolicy.monitorOnly.requiresApproval(toolName: "Bash", detail: "sudo launchctl list"))

        // Policy unit checks: riskyOnly passes benign escalations and intercepts destructive shell commands
        #expect(!CodexApprovalPolicy.riskyOnly.requiresApproval(toolName: "Bash", detail: "npm run build"))
        #expect(!CodexApprovalPolicy.riskyOnly.requiresApproval(toolName: "Bash", detail: "node /private/tmp/securo-preview.cjs"))
        #expect(!CodexApprovalPolicy.riskyOnly.requiresApproval(toolName: "Bash", detail: "cat src/app/actions/auth.ts; docker ps"))
        #expect(CodexApprovalPolicy.riskyOnly.requiresApproval(toolName: "Bash", detail: "rm -rf /tmp/demo"))
        #expect(CodexApprovalPolicy.riskyOnly.requiresApproval(toolName: "exec_command", detail: "git push --force origin main"))
        #expect(CodexApprovalPolicy.riskyOnly.requiresApproval(toolName: "Bash", detail: "sudo rm -f /etc/hosts"))

        // Policy unit checks: allEscalations intercepts normal escalations unless auto-review / bypass / dontAsk
        #expect(CodexApprovalPolicy.allEscalations.requiresApproval(toolName: "Bash", detail: "npm run build", permissionMode: "default", autoReviewEnabled: false))
        #expect(CodexApprovalPolicy.allEscalations.requiresApproval(toolName: "apply_patch", detail: "App.swift", permissionMode: "default", autoReviewEnabled: false))
        #expect(!CodexApprovalPolicy.allEscalations.requiresApproval(toolName: "Bash", detail: "rm -rf /tmp/demo", permissionMode: "bypassPermissions", autoReviewEnabled: false))
        #expect(!CodexApprovalPolicy.allEscalations.requiresApproval(toolName: "Bash", detail: "rm -rf /tmp/demo", permissionMode: "dontAsk", autoReviewEnabled: false))
        #expect(!CodexApprovalPolicy.allEscalations.requiresApproval(toolName: "Bash", detail: "rm -rf /tmp/demo", permissionMode: "default", autoReviewEnabled: true))
        #expect(!CodexApprovalPolicy.riskyOnly.requiresApproval(toolName: "Bash", detail: "rm -rf /tmp/demo", permissionMode: "default", autoReviewEnabled: true))

        // TOML auto_review detection
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let userConfig = dir.appendingPathComponent("user.toml")
        try "model = \"gpt-6.3-astra\"\napprovals_reviewer = \"user\"\n".write(to: userConfig, atomically: true, encoding: .utf8)
        #expect(!AgentActivityModule.isCodexAutoReviewEnabled(configURL: userConfig))

        let autoConfig = dir.appendingPathComponent("auto.toml")
        try "model = \"gpt-6.3-astra\"\napprovals_reviewer = \"auto_review\"\n\n[tui]\napprovals_reviewer = \"user\"\n".write(to: autoConfig, atomically: true, encoding: .utf8)
        #expect(AgentActivityModule.isCodexAutoReviewEnabled(configURL: autoConfig))

        let guardianConfig = dir.appendingPathComponent("guardian.toml")
        try "approvals_reviewer = 'guardian_subagent'\n".write(to: guardianConfig, atomically: true, encoding: .utf8)
        #expect(AgentActivityModule.isCodexAutoReviewEnabled(configURL: guardianConfig))

        // Module default & UserDefaults persistence
        let suite = "notchcore.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let broker = LocalIPCBroker()
        let module = AgentActivityModule(ipcBroker: broker, userDefaults: defaults, codexConfigURL: userConfig)
        #expect(module.codexApprovalPolicy == .monitorOnly)

        module.codexApprovalPolicy = .riskyOnly
        let reloaded = AgentActivityModule(ipcBroker: broker, userDefaults: defaults, codexConfigURL: userConfig)
        #expect(reloaded.codexApprovalPolicy == .riskyOnly)
    }

    @Test("Codex PermissionRequest passes through {} in monitorOnly/auto_review, extracts justification, and supports Decide in Codex")
    @MainActor
    func codexPermissionRequestIPCRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sockURL = dir.appendingPathComponent("ipc.sock")
        let codexConfigURL = dir.appendingPathComponent("config.toml")
        try "approvals_reviewer = \"user\"\n".write(to: codexConfigURL, atomically: true, encoding: .utf8)

        let suite = "notchcore.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let broker = LocalIPCBroker(socketURL: sockURL)
        let module = AgentActivityModule(ipcBroker: broker, userDefaults: defaults, codexConfigURL: codexConfigURL)
        await module.start()
        try await broker.start()
        defer {
            Task {
                await module.stop()
                await broker.stop()
            }
        }

        func sendRequestAndReadReply(_ envelope: IPCEnvelope) async throws -> String {
            let task = Task.detached(priority: .userInitiated) {
                let fd = socket(AF_UNIX, SOCK_STREAM, 0)
                guard fd >= 0 else { throw POSIXError(.EIO) }
                defer { close(fd) }

                var addr = sockaddr_un()
                addr.sun_family = sa_family_t(AF_UNIX)
                let bytes = sockURL.path.utf8CString
                withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
                    bytes.withUnsafeBytes { srcPtr in
                        rawPtr.copyMemory(from: srcPtr)
                    }
                }
                let rc = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                guard rc == 0 else { throw POSIXError(.ECONNREFUSED) }

                var encoded = try JSONEncoder().encode(envelope)
                encoded.append(UInt8(ascii: "\n"))
                _ = encoded.withUnsafeBytes { raw in
                    Darwin.write(fd, raw.baseAddress!, raw.count)
                }

                var data = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                while poll(&pfd, 1, 2000) > 0 {
                    let n = Darwin.read(fd, &buf, buf.count)
                    if n <= 0 { break }
                    data.append(contentsOf: buf[0..<n])
                    if data.contains(UInt8(ascii: "\n")) { break }
                }
                return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return try await task.value
        }

        let benignRaw = #"{"session_id":"codex-s1","cwd":"/Users/dev/mc-securo","model":"gpt-6.3-astra","permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"cat src/app/actions/auth.ts; docker ps","description":"Posso verificar se o PostgreSQL local está rodando no Docker?","sandbox_permissions":"require_escalated"}}"#

        // Capture live toasts and activities emitted by AgentActivityModule
        final class StreamCollector<T: Sendable>: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [T] = []
            func append(_ item: T) {
                lock.lock()
                items.append(item)
                lock.unlock()
            }
            var snapshot: [T] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }
        let capturedToasts = StreamCollector<NotchToast>()
        let capturedActivities = StreamCollector<[LiveActivityItem]>()
        let toastTask = Task {
            for await toast in module.toastStream {
                capturedToasts.append(toast)
            }
        }
        let activityTask = Task {
            for await items in module.activitiesStream {
                capturedActivities.append(items)
            }
        }
        defer {
            toastTask.cancel()
            activityTask.cancel()
        }

        // 1. Default monitorOnly (Notify Only) -> immediate {} pass-through, NO blocking Allow overlay,
        //    AND notifies user via amber toast + persistent amber "Approve" pill!
        let monitorReply = try await sendRequestAndReadReply(IPCEnvelope(
            source: "codex",
            event: "PermissionRequest",
            mode: .request,
            correlationId: "codex-mon-1",
            payload: ["raw": benignRaw]
        ))
        #expect(monitorReply == "{}")
        #expect(module.pendingApproval == nil)
        #expect(module.sessions.first(where: { $0.id == "codex-s1" })?.status == .waitingForUser)
        #expect(module.hasAttentionNeeded)

        for _ in 0..<40 where capturedToasts.snapshot.isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let alertToast = try #require(capturedToasts.snapshot.last)
        #expect(alertToast.title.contains("Codex"))
        #expect(alertToast.title.contains("mc-securo"))
        #expect(alertToast.subtitle == "Posso verificar se o PostgreSQL local está rodando no Docker?")
        #expect(alertToast.accentColorName == "orange")

        let latestActivity = capturedActivities.snapshot.last?.first
        #expect(latestActivity?.accentColorName == "orange")
        #expect(latestActivity?.subtitle == "Approve")
        #expect(latestActivity?.priority == .criticalApproval)

        // PostToolUse clears the waiting-for-approval pill once user approves in terminal
        await module.handleBrokerEvent(.envelope(IPCEnvelope(
            source: "codex",
            event: "PostToolUse",
            mode: .event,
            payload: ["raw": #"{"session_id":"codex-s1","cwd":"/Users/dev/mc-securo","tool_name":"Bash"}"#]
        )))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(capturedActivities.snapshot.last?.first?.subtitle != "Approve")

        // 2. riskyOnly with benign command -> immediate {} pass-through + still notifies user
        let toastCountBeforeRiskyBenign = capturedToasts.snapshot.count
        module.codexApprovalPolicy = .riskyOnly
        let riskyBenignReply = try await sendRequestAndReadReply(IPCEnvelope(
            source: "codex",
            event: "PermissionRequest",
            mode: .request,
            correlationId: "codex-risky-benign",
            payload: ["raw": benignRaw]
        ))
        #expect(riskyBenignReply == "{}")
        #expect(module.pendingApproval == nil)
        for _ in 0..<40 where capturedToasts.snapshot.count == toastCountBeforeRiskyBenign {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(capturedToasts.snapshot.count == toastCountBeforeRiskyBenign + 1)

        // 3. riskyOnly with destructive command -> prompts with justification, Decide in Codex sends {}
        let riskyRaw = #"{"session_id":"codex-s1","cwd":"/Users/dev/mc-securo","model":"gpt-6.3-astra","permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf /private/tmp/mcsecuro-pg","description":"Posso remover o diretório temporário do Postgres?","sandbox_permissions":"require_escalated"}}"#
        let deferReplyTask = Task {
            try await sendRequestAndReadReply(IPCEnvelope(
                source: "codex",
                event: "PermissionRequest",
                mode: .request,
                correlationId: "codex-risky-defer",
                payload: ["raw": riskyRaw]
            ))
        }
        for _ in 0..<40 where module.pendingApproval?.id != "codex-risky-defer" {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(module.pendingApproval?.id == "codex-risky-defer")
        #expect(module.pendingApproval?.justification == "Posso remover o diretório temporário do Postgres?")
        #expect(module.pendingApproval?.detail == "rm -rf /private/tmp/mcsecuro-pg")

        await module.deferApprovalToClient(id: "codex-risky-defer")
        let deferReply = try await deferReplyTask.value
        #expect(deferReply == "{}")
        #expect(module.pendingApproval == nil)
        #expect(module.sessions.first(where: { $0.id == "codex-s1" })?.status == .waitingForUser)

        // 4. allEscalations with auto_review in config.toml -> immediate {} pass-through AND silent (no toast!)
        let toastCountBeforeAutoReview = capturedToasts.snapshot.count
        module.codexApprovalPolicy = .allEscalations
        try "approvals_reviewer = \"auto_review\"\n".write(to: codexConfigURL, atomically: true, encoding: .utf8)
        let autoReviewReply = try await sendRequestAndReadReply(IPCEnvelope(
            source: "codex",
            event: "PermissionRequest",
            mode: .request,
            correlationId: "codex-auto-review",
            payload: ["raw": benignRaw]
        ))
        #expect(autoReviewReply == "{}")
        #expect(module.pendingApproval == nil)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(capturedToasts.snapshot.count == toastCountBeforeAutoReview)

        // 5. allEscalations with user reviewer -> prompts with justification and returns allow JSON
        try "approvals_reviewer = \"user\"\n".write(to: codexConfigURL, atomically: true, encoding: .utf8)
        let allowReplyTask = Task {
            try await sendRequestAndReadReply(IPCEnvelope(
                source: "codex",
                event: "PermissionRequest",
                mode: .request,
                correlationId: "codex-all-allow",
                payload: ["raw": benignRaw]
            ))
        }
        for _ in 0..<40 where module.pendingApproval?.id != "codex-all-allow" {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(module.pendingApproval?.id == "codex-all-allow")
        #expect(module.pendingApproval?.justification == "Posso verificar se o PostgreSQL local está rodando no Docker?")

        await module.respondToApproval(id: "codex-all-allow", allow: true)
        let allowReply = try await allowReplyTask.value
        let allowJSON = try #require(JSONSerialization.jsonObject(with: Data(allowReply.utf8)) as? [String: Any])
        let hookOut = try #require(allowJSON["hookSpecificOutput"] as? [String: Any])
        let decision = try #require(hookOut["decision"] as? [String: Any])
        #expect(hookOut["hookEventName"] as? String == "PermissionRequest")
        #expect(decision["behavior"] as? String == "allow")
        #expect(module.pendingApproval == nil)
    }
}
