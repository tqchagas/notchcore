import Darwin
import Foundation
import NotchCoreKit
import SwiftUI

public struct ShellCommandRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let command: String
    public let startedAt: Date
    public var endedAt: Date?
    public var exitCode: Int?

    public init(id: String, command: String, startedAt: Date = Date(), endedAt: Date? = nil, exitCode: Int? = nil) {
        self.id = id
        self.command = command
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.exitCode = exitCode
    }
}

@MainActor
@Observable
public final class ShellActivityModule: LiveActivityProvider, ToastProvider, HomeCardProvider, SettingsSectionProvider {
    public let id = "shell-activity"
    public let displayName = "Shell Activity"
    public let iconSystemName = "terminal.fill"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 30
    public let cardSize: HomeCardSize = .compact
    public let settingsOrder = 30

    public var minimumDurationSeconds: TimeInterval = 3.0
    public var interactiveDenylist: Set<String> = [
        "vim", "nvim", "nano", "less", "man", "top", "htop", "btop", "ssh", "tmux", "claude", "codex", "lazygit"
    ]

    public private(set) var activeCommands: [String: ShellCommandRecord] = [:]
    public private(set) var recentFinished: [ShellCommandRecord] = []

    private let ipcBroker: LocalIPCBroker
    @ObservationIgnored private nonisolated(unsafe) var listenTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var tickerTask: Task<Void, Never>?
    @ObservationIgnored private var completedSeqByPID: [String: Int] = [:]
    private var completionItem: LiveActivityItem?

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init(ipcBroker: LocalIPCBroker) {
        self.ipcBroker = ipcBroker
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
    }

    deinit {
        listenTask?.cancel()
        tickerTask?.cancel()
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        if let hookBinary = AppBranding.bundledHookBinaryPath {
            let zshrcURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".zshrc")
            Task.detached(priority: .utility) {
                if ZshHookInstaller.syncIfInstalled(zshrcURL: zshrcURL, hookBinaryPath: hookBinary) {
                    NotchLogger.shell.info("Auto-synced ~/.zshrc hook binary path.")
                }
            }
        }
        let events = await ipcBroker.events()
        listenTask = Task { [weak self] in
            guard let self else { return }
            for await event in events {
                if case .envelope(let env) = event, env.source == "shell" {
                    await self.handleEnvelope(env)
                }
            }
        }
    }

    public func stop() async {
        listenTask?.cancel()
        listenTask = nil
        tickerTask?.cancel()
        tickerTask = nil
        activeCommands.removeAll()
        completedSeqByPID.removeAll()
        completionItem = nil
        state = .stopped
        activitiesContinuation?.yield([])
    }

    public func isIgnoredCommand(_ rawCommand: String) -> Bool {
        let firstToken = rawCommand
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? ""
        let binaryName = URL(fileURLWithPath: firstToken).lastPathComponent
        return interactiveDenylist.contains(binaryName)
    }

    public func handleEnvelope(_ env: IPCEnvelope, now: Date = Date()) async {
        let cmd = env.payload["cmd"] ?? ""
        let pid = env.payload["pid"] ?? "default"
        let seq = env.payload["seq"].flatMap(Int.init)
        guard !cmd.isEmpty, !isIgnoredCommand(cmd) else { return }

        if env.event == "start" {
            // Drop late-arriving `start` for a fast command whose `end` already completed.
            if let seq, let lastDone = completedSeqByPID[pid], seq <= lastDone {
                return
            }
            let record = ShellCommandRecord(id: pid, command: cmd, startedAt: now)
            activeCommands[pid] = record
            ensureTickerRunning()
        } else if env.event == "end" {
            if let seq {
                completedSeqByPID[pid] = max(completedSeqByPID[pid] ?? 0, seq)
            }
            guard var record = activeCommands.removeValue(forKey: pid) else { return }
            if activeCommands.isEmpty {
                tickerTask?.cancel()
                tickerTask = nil
            }
            let duration = now.timeIntervalSince(record.startedAt)
            let exitCode = Int(env.payload["exit"] ?? "0") ?? 0
            record.endedAt = now
            record.exitCode = exitCode

            if duration >= minimumDurationSeconds {
                recentFinished.insert(record, at: 0)
                if recentFinished.count > 10 {
                    recentFinished.removeLast(recentFinished.count - 10)
                }
                let formattedDuration = String(format: "%.1fs", duration)
                toastContinuation?.yield(NotchToast(
                    title: exitCode == 0 ? "Command finished" : "Command failed (exit \(exitCode))",
                    subtitle: "\(cmd) · \(formattedDuration)",
                    iconSystemName: exitCode == 0 ? "checkmark.circle.fill" : "xmark.circle.fill",
                    accentColorName: exitCode == 0 ? "green" : "red",
                    targetTabID: "home",
                    duration: 3.2
                ))
                completionItem = LiveActivityItem(
                    id: "shell-done-\(pid)",
                    moduleID: id,
                    title: cmd,
                    subtitle: exitCode == 0 ? formattedDuration : "exit \(exitCode)",
                    iconSystemName: exitCode == 0 ? "checkmark.circle.fill" : "xmark.circle.fill",
                    accentColorName: exitCode == 0 ? "green" : "red",
                    priority: .runningShell,
                    expiresAt: now.addingTimeInterval(4.0),
                    createdAt: now
                )
            }
            publishActivities(now: now)
        }
    }

    private func ensureTickerRunning() {
        guard tickerTask == nil else { return }
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { break }
                // Prune zombie entries whose parent shell tab exited via SIGHUP without precmd.
                let deadPIDs = self.activeCommands.keys.filter { key in
                    guard let pidNum = Int32(key), pidNum > 1 else { return false }
                    return Darwin.kill(pidNum, 0) == -1 && errno == ESRCH
                }
                for dead in deadPIDs {
                    self.activeCommands.removeValue(forKey: dead)
                }
                self.publishActivities(now: Date())
                if self.activeCommands.isEmpty {
                    self.tickerTask = nil
                    break
                }
            }
        }
    }

    private func publishActivities(now: Date) {
        var items: [LiveActivityItem] = []
        for (_, record) in activeCommands {
            let elapsed = now.timeIntervalSince(record.startedAt)
            if elapsed >= minimumDurationSeconds {
                items.append(LiveActivityItem(
                    id: "shell-run-\(record.id)",
                    moduleID: id,
                    title: record.command,
                    subtitle: String(format: "%.0fs", elapsed),
                    iconSystemName: "terminal",
                    accentColorName: "blue",
                    priority: .runningShell,
                    isAnimated: true,
                    createdAt: record.startedAt
                ))
            }
        }
        if let done = completionItem, (done.expiresAt ?? .distantPast) > now {
            items.append(done)
        } else {
            completionItem = nil
        }
        activitiesContinuation?.yield(items)
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 9) {
                NotchCardHeader("Shell", icon: "terminal.fill", tint: NotchTheme.cyan)
                Spacer(minLength: 2)
                if let active = activeCommands.values.first {
                    HStack(spacing: 6) {
                        Circle().fill(NotchTheme.cyan).frame(width: 6, height: 6)
                        Text(active.command)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(NotchTheme.cyan)
                            .lineLimit(1)
                    }
                } else if let recent = recentFinished.first {
                    HStack(spacing: 6) {
                        NotchMicroBadge(recent.exitCode == 0 ? "OK" : "exit \(recent.exitCode ?? 1)", tint: recent.exitCode == 0 ? NotchTheme.green : NotchTheme.red)
                        Text(recent.command)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                } else {
                    Text("Opt-in zsh hook ready for long commands.")
                        .font(.system(size: 11))
                        .foregroundStyle(NotchTheme.textSecondary)
                }
            }
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(ShellSettingsSectionView())
    }
}

private struct ShellSettingsSectionView: View {
    @State private var installed = false
    @State private var errorMessage: String?

    private var zshrcURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".zshrc")
    }

    private var hookBinaryPath: String? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/notchcore-hook").path
        if FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("Shell Activity (zsh)", icon: "terminal.fill", tint: NotchTheme.cyan)

            HStack {
                Text("~/.zshrc preexec/precmd hook")
                    .font(.system(size: 12))
                    .foregroundStyle(NotchTheme.textPrimary)
                Spacer()
                Button(installed ? "Uninstall" : "Install") {
                    do {
                        if installed {
                            try ZshHookInstaller.uninstall(zshrcURL: zshrcURL)
                        } else {
                            guard let bin = hookBinaryPath else {
                                errorMessage = "Bundled notchcore-hook helper not found in app bundle."
                                return
                            }
                            try ZshHookInstaller.install(zshrcURL: zshrcURL, hookBinaryPath: bin)
                        }
                        errorMessage = nil
                        installed = ZshHookInstaller.isInstalled(zshrcURL: zshrcURL)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(NotchPillButtonStyle(tint: installed ? nil : NotchTheme.cyan, isProminent: !installed))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(NotchTheme.amber)
            }
        }
        .onAppear {
            installed = ZshHookInstaller.isInstalled(zshrcURL: zshrcURL)
        }
    }
}
