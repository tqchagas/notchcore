import Foundation
import NotchCoreKit
import Testing
@testable import ShellActivityModule

@Suite("ShellActivityModule Tests")
struct ShellActivityModuleTests {
    @Test("Denylist ignores interactive CLI programs")
    @MainActor
    func denylistFiltersInteractiveCommands() {
        let module = ShellActivityModule(ipcBroker: LocalIPCBroker())
        #expect(module.isIgnoredCommand("nvim Package.swift"))
        #expect(module.isIgnoredCommand("/usr/bin/ssh prod"))
        #expect(!module.isIgnoredCommand("swift test"))
    }

    @Test("Long-running shell command records completion only after threshold")
    @MainActor
    func durationThreshold() async {
        let module = ShellActivityModule(ipcBroker: LocalIPCBroker())
        module.minimumDurationSeconds = 3.0
        let t0 = Date()

        await module.handleEnvelope(IPCEnvelope(source: "shell", event: "start", payload: ["cmd": "echo hi", "pid": "1"]), now: t0)
        await module.handleEnvelope(IPCEnvelope(source: "shell", event: "end", payload: ["cmd": "echo hi", "pid": "1", "exit": "0"]), now: t0.addingTimeInterval(0.5))
        #expect(module.recentFinished.isEmpty)

        await module.handleEnvelope(IPCEnvelope(source: "shell", event: "start", payload: ["cmd": "xcodebuild", "pid": "2"]), now: t0)
        await module.handleEnvelope(IPCEnvelope(source: "shell", event: "end", payload: ["cmd": "xcodebuild", "pid": "2", "exit": "0"]), now: t0.addingTimeInterval(5.2))
        #expect(module.recentFinished.count == 1)
        #expect(module.recentFinished.first?.command == "xcodebuild")
    }

    @Test("ZshHookInstaller installs and uninstalls cleanly without touching existing zshrc")
    func zshInstallerIdempotent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let zshrc = dir.appendingPathComponent(".zshrc")
        try "export PATH=\"/opt/homebrew/bin:$PATH\"\n".write(to: zshrc, atomically: true, encoding: .utf8)

        try ZshHookInstaller.install(zshrcURL: zshrc, hookBinaryPath: "/Applications/NotchCore.app/Contents/Helpers/notchcore-hook")
        try ZshHookInstaller.install(zshrcURL: zshrc, hookBinaryPath: "/Applications/NotchCore.app/Contents/Helpers/notchcore-hook")
        #expect(ZshHookInstaller.isInstalled(zshrcURL: zshrc))

        try ZshHookInstaller.uninstall(zshrcURL: zshrc)
        #expect(!ZshHookInstaller.isInstalled(zshrcURL: zshrc))
        let after = try String(contentsOf: zshrc, encoding: .utf8)
        #expect(after.contains("export PATH=\"/opt/homebrew/bin:$PATH\""))
    }

    @Test("Out-of-order end before start with matching seq does not create phantom active command")
    @MainActor
    func outOfOrderStartEndIgnored() async {
        let module = ShellActivityModule(ipcBroker: LocalIPCBroker())
        let now = Date()

        await module.handleEnvelope(IPCEnvelope(source: "shell", event: "end", payload: ["cmd": "ls", "pid": "999", "seq": "7", "exit": "0"]), now: now)
        await module.handleEnvelope(IPCEnvelope(source: "shell", event: "start", payload: ["cmd": "ls", "pid": "999", "seq": "7"]), now: now)
        #expect(module.activeCommands.isEmpty)
    }

    @Test("ZshHookInstaller syncIfInstalled updates stale binary path without touching uninstalled zshrc")
    func zshSyncUpdatesStalePathOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let zshrc = dir.appendingPathComponent(".zshrc")
        try "export FOO=1\n".write(to: zshrc, atomically: true, encoding: .utf8)

        let newBin = "/Applications/NotchCore.app/Contents/Helpers/notchcore-hook"
        #expect(!ZshHookInstaller.syncIfInstalled(zshrcURL: zshrc, hookBinaryPath: newBin))
        #expect(!ZshHookInstaller.isInstalled(zshrcURL: zshrc))

        try ZshHookInstaller.install(zshrcURL: zshrc, hookBinaryPath: "/tmp/Debug/notchcore-hook")
        #expect(ZshHookInstaller.syncIfInstalled(zshrcURL: zshrc, hookBinaryPath: newBin))
        let content = try String(contentsOf: zshrc, encoding: .utf8)
        #expect(content.contains(newBin))
        #expect(!ZshHookInstaller.syncIfInstalled(zshrcURL: zshrc, hookBinaryPath: newBin))
    }
}
