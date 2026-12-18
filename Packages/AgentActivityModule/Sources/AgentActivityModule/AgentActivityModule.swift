import Foundation
import NotchCoreKit
import SwiftUI

public struct AgentTurnEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: String
    public let event: String
    public let toolName: String?
    public let summary: String
    public let turnCostUSD: Double
    public let timestamp: Date

    public init(
        id: String = UUID().uuidString,
        source: String,
        event: String,
        toolName: String? = nil,
        summary: String,
        turnCostUSD: Double = 0,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.source = source
        self.event = event
        self.toolName = toolName
        self.summary = summary
        self.turnCostUSD = turnCostUSD
        self.timestamp = timestamp
    }
}

public struct PendingAgentApproval: Identifiable, Equatable, Sendable {
    public let id: String // correlationId
    public let source: String
    public let event: String
    public let toolName: String
    public let detail: String
    public let isQuestion: Bool

    public init(
        id: String,
        source: String,
        event: String,
        toolName: String,
        detail: String,
        isQuestion: Bool
    ) {
        self.id = id
        self.source = source
        self.event = event
        self.toolName = toolName
        self.detail = detail
        self.isQuestion = isQuestion
    }
}

@MainActor
@Observable
public final class AgentActivityModule: LiveActivityProvider, PeekContentProvider, InteractiveOverlayProvider, HomeCardProvider, NotchTabSectionProvider, SettingsSectionProvider {
    public let id = "agent-activity"
    public let displayName = "Agent Activity"
    public let iconSystemName = "cpu"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 20
    public let cardSize: HomeCardSize = .compact
    public let targetTab: SharedTabHost = .ai
    public let defaultSectionOrder = 20
    public let settingsOrder = 20

    public private(set) var recentEntries: [AgentTurnEntry] = []
    public private(set) var activeTool: String?
    public private(set) var latestTurnCostUSD: Double = 0
    public private(set) var pendingApproval: PendingAgentApproval?

    private let ipcBroker: LocalIPCBroker
    private let pricingCatalog = ModelPricingCatalog.default
    private var listenTask: Task<Void, Never>?

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>

    @ObservationIgnored private var overlayContinuation: AsyncStream<OverlayRequest?>.Continuation?
    @ObservationIgnored public let overlayStream: AsyncStream<OverlayRequest?>

    public init(ipcBroker: LocalIPCBroker) {
        self.ipcBroker = ipcBroker
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        let ov = AsyncStream.makeStream(of: OverlayRequest?.self)
        self.overlayStream = ov.stream
        self.overlayContinuation = ov.continuation
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        let events = await ipcBroker.events()
        listenTask = Task { [weak self] in
            guard let self else { return }
            for await event in events {
                await self.handleBrokerEvent(event)
            }
        }
    }

    public func stop() async {
        listenTask?.cancel()
        listenTask = nil
        activeTool = nil
        pendingApproval = nil
        state = .stopped
        activitiesContinuation?.yield([])
        overlayContinuation?.yield(nil)
    }

    public func handleBrokerEvent(_ brokerEvent: IPCBrokerEvent) async {
        switch brokerEvent {
        case .clientDisconnected(let cid):
            if pendingApproval?.id == cid {
                pendingApproval = nil
                overlayContinuation?.yield(nil)
                publishActivities()
            }
        case .envelope(let env):
            guard env.source == "claude" || env.source == "codex" else { return }
            await processEnvelope(env)
        }
    }

    private func processEnvelope(_ env: IPCEnvelope) async {
        let rawJSON = Self.parseRawJSON(env.payload["raw"])
        let toolName = (rawJSON?["tool_name"] as? String)
            ?? (rawJSON?["tool"] as? String)
            ?? env.event

        var turnCost = latestTurnCostUSD
        if let transcriptPath = rawJSON?["transcript_path"] as? String {
            turnCost = Self.computeLatestTurnCost(transcriptPath: transcriptPath, catalog: pricingCatalog)
            latestTurnCostUSD = turnCost
        }

        if env.mode == .request, let cid = env.correlationId {
            let detail = Self.extractDetail(from: rawJSON) ?? env.payload["raw"] ?? env.event
            let approval = PendingAgentApproval(
                id: cid,
                source: env.source,
                event: env.event,
                toolName: toolName,
                detail: detail,
                isQuestion: env.event == "AskUserQuestion"
            )
            pendingApproval = approval
            publishApprovalOverlay(approval)
            publishActivities()
            return
        }

        switch env.event {
        case "PreToolUse", "SessionStart":
            activeTool = toolName
        case "Stop", "notify":
            activeTool = nil
        default:
            break
        }

        let summary = Self.extractDetail(from: rawJSON) ?? env.event
        let entry = AgentTurnEntry(
            source: env.source,
            event: env.event,
            toolName: toolName,
            summary: summary,
            turnCostUSD: turnCost
        )
        recentEntries.insert(entry, at: 0)
        if recentEntries.count > 30 {
            recentEntries.removeLast(recentEntries.count - 30)
        }
        publishActivities()
    }

    public func respondToApproval(allow: Bool, answerText: String? = nil) async {
        guard let approval = pendingApproval else { return }
        pendingApproval = nil
        overlayContinuation?.yield(nil)
        publishActivities()

        let responseObj: [String: Any]
        if approval.isQuestion {
            responseObj = [
                "hookSpecificOutput": [
                    "hookEventName": approval.event,
                    "answer": answerText ?? ""
                ]
            ]
        } else {
            responseObj = [
                "hookSpecificOutput": [
                    "hookEventName": "PermissionRequest",
                    "decision": [
                        "behavior": allow ? "allow" : "deny"
                    ]
                ]
            ]
        }

        if let data = try? JSONSerialization.data(withJSONObject: responseObj) {
            await ipcBroker.sendResponse(data, for: approval.id)
        }
    }

    private func publishActivities() {
        var items: [LiveActivityItem] = []
        if let approval = pendingApproval {
            items.append(LiveActivityItem(
                id: "agent-approval-\(approval.id)",
                moduleID: id,
                title: "\(approval.source.capitalized): \(approval.toolName)",
                subtitle: "Approval",
                iconSystemName: "exclamationmark.shield.fill",
                accentColorName: "orange",
                priority: .criticalApproval,
                isAnimated: true
            ))
        } else if let tool = activeTool {
            let costStr = latestTurnCostUSD > 0 ? String(format: "$%.3f", latestTurnCostUSD) : nil
            items.append(LiveActivityItem(
                id: "agent-active",
                moduleID: id,
                title: tool,
                subtitle: costStr,
                iconSystemName: "sparkles",
                accentColorName: "purple",
                priority: .activeAgent,
                isAnimated: true
            ))
        }
        activitiesContinuation?.yield(items)
    }

    private func publishApprovalOverlay(_ approval: PendingAgentApproval) {
        let request = OverlayRequest(
            id: approval.id,
            moduleID: id,
            priority: .criticalApproval,
            requiresKeyFocus: approval.isQuestion
        ) { [weak self] in
            AnyView(AgentApprovalOverlayView(approval: approval) { allow, answer in
                Task { await self?.respondToApproval(allow: allow, answerText: answer) }
            })
        }
        overlayContinuation?.yield(request)
    }

    public func makePeekView(for activityID: String) -> AnyView? {
        AnyView(
            HStack(spacing: 8) {
                Image(systemName: "cpu")
                    .foregroundStyle(.purple)
                Text(activeTool ?? "Agent active")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                Spacer()
                if latestTurnCostUSD > 0 {
                    Text(String(format: "$%.4f", latestTurnCostUSD))
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        )
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(AgentHomeCardView(module: self))
    }

    public func makeSectionView() -> AnyView {
        AnyView(AgentTabSectionView(module: self))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(AgentSettingsSectionView())
    }

    private static func parseRawJSON(_ raw: String?) -> [String: Any]? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func extractDetail(from json: [String: Any]?) -> String? {
        guard let json else { return nil }
        if let input = json["tool_input"] as? [String: Any] {
            if let cmd = input["command"] as? String { return cmd }
            if let path = input["file_path"] as? String { return path }
            if let q = input["question"] as? String { return q }
        }
        return json["message"] as? String
    }

    private static func computeLatestTurnCost(transcriptPath: String, catalog: ModelPricingCatalog) -> Double {
        guard let content = try? String(contentsOfFile: transcriptPath, encoding: .utf8) else { return 0 }
        let lines = content.split(separator: "\n").suffix(40)
        var total = 0.0
        for line in lines {
            if let record = JSONLUsageParser.parseLine(String(line)) {
                total += catalog.costUSD(for: record)
            }
        }
        return total
    }
}

private struct AgentApprovalOverlayView: View {
    let approval: PendingAgentApproval
    let onRespond: (Bool, String?) -> Void
    @State private var answerText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
                Text("\(approval.source.capitalized) • \(approval.toolName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
            }

            Text(approval.detail)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)

            if approval.isQuestion {
                HStack {
                    TextField("Type your answer...", text: $answerText)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Button("Send") {
                        onRespond(true, answerText)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            } else {
                HStack(spacing: 8) {
                    Spacer()
                    Button("Deny") {
                        onRespond(false, nil)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Allow") {
                        onRespond(true, nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct AgentHomeCardView: View {
    let module: AgentActivityModule

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            NotchCardHeader("Agents", icon: "cpu", tint: NotchTheme.purple) {
                if module.latestTurnCostUSD > 0 {
                    NotchMicroBadge(String(format: "$%.3f", module.latestTurnCostUSD), tint: NotchTheme.purple)
                }
            }

            Spacer(minLength: 2)

            if let tool = module.activeTool {
                HStack(spacing: 6) {
                    Circle().fill(NotchTheme.green).frame(width: 6, height: 6)
                    Text("Running: \(tool)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(NotchTheme.green)
                }
            } else if let latest = module.recentEntries.first {
                Text("\(latest.source.capitalized): \(latest.summary)")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(2)
            } else {
                Text("Waiting for Claude Code or Codex hooks.")
                    .font(.system(size: 11))
                    .foregroundStyle(NotchTheme.textSecondary)
            }
        }
    }
}

private struct AgentTabSectionView: View {
    let module: AgentActivityModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Agent Activity Feed")
                .font(.headline)
                .foregroundStyle(.white)

            if module.recentEntries.isEmpty {
                Text("No hook events received yet. Install hooks in Settings.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            } else {
                ForEach(module.recentEntries.prefix(10)) { entry in
                    HStack {
                        Text(entry.source.uppercased())
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.purple.opacity(0.3), in: Capsule())
                        Text(entry.toolName ?? entry.event)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                        Text(entry.summary)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                        Spacer()
                        if entry.turnCostUSD > 0 {
                            Text(String(format: "$%.3f", entry.turnCostUSD))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                }
            }
        }
    }
}

private struct AgentSettingsSectionView: View {
    @State private var claudeInstalled = false
    @State private var codexInstalled = false
    @State private var statusMessage: String?

    private var claudeSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    private var codexConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml")
    }

    private var hookBinaryPath: String {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/notchcore-hook").path
        if FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        return "notchcore-hook"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("Agent Hooks (Claude Code & Codex)", icon: "cpu", tint: NotchTheme.purple)

            HStack {
                Text("Claude Code (~/.claude/settings.json)")
                    .font(.system(size: 12))
                    .foregroundStyle(NotchTheme.textPrimary)
                Spacer()
                Button(claudeInstalled ? "Uninstall" : "Install") {
                    do {
                        if claudeInstalled {
                            try HookConfigInstaller.uninstallClaudeHooks(settingsURL: claudeSettingsURL)
                        } else {
                            try HookConfigInstaller.installClaudeHooks(settingsURL: claudeSettingsURL, hookBinaryPath: hookBinaryPath)
                        }
                        refresh()
                    } catch {
                        statusMessage = error.localizedDescription
                    }
                }
                .buttonStyle(NotchPillButtonStyle(tint: claudeInstalled ? nil : NotchTheme.purple, isProminent: !claudeInstalled))
            }

            HStack {
                Text("Codex CLI (~/.codex/config.toml)")
                    .font(.system(size: 12))
                    .foregroundStyle(NotchTheme.textPrimary)
                Spacer()
                Button(codexInstalled ? "Uninstall" : "Install") {
                    do {
                        if codexInstalled {
                            try HookConfigInstaller.uninstallCodexHooks(configURL: codexConfigURL)
                        } else {
                            try HookConfigInstaller.installCodexHooks(configURL: codexConfigURL, hookBinaryPath: hookBinaryPath)
                        }
                        refresh()
                    } catch {
                        statusMessage = error.localizedDescription
                    }
                }
                .buttonStyle(NotchPillButtonStyle(tint: codexInstalled ? nil : NotchTheme.purple, isProminent: !codexInstalled))
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(NotchTheme.amber)
            }
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        claudeInstalled = HookConfigInstaller.isClaudeInstalled(settingsURL: claudeSettingsURL)
        codexInstalled = HookConfigInstaller.isCodexInstalled(configURL: codexConfigURL)
    }
}
