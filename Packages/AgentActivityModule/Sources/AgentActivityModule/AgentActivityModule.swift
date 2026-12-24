import AppKit
import Foundation
import NotchCoreKit
import SwiftUI

public enum AgentSessionStatus: String, Equatable, Sendable {
    case waitingApproval
    case waitingForUser
    case running
    case finished

    public var label: String {
        switch self {
        case .waitingApproval: return "is waiting for approval"
        case .waitingForUser: return "is waiting for you"
        case .running: return "running"
        case .finished: return "Finished"
        }
    }
}

public enum AgentStepState: String, Equatable, Sendable {
    case running
    case done
    case failed
}

public struct AgentSessionStep: Identifiable, Equatable, Sendable {
    public let id: String
    public let toolName: String
    public let detail: String
    public var state: AgentStepState
    public let timestamp: Date

    public init(
        id: String = UUID().uuidString,
        toolName: String,
        detail: String,
        state: AgentStepState = .running,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.toolName = toolName
        self.detail = detail
        self.state = state
        self.timestamp = timestamp
    }
}

public struct AgentSession: Identifiable, Equatable, Sendable {
    public let id: String
    public var source: String // "antigravity", "claude", "codex"
    public var projectName: String
    public var title: String
    public var modelName: String?
    public var status: AgentSessionStatus
    public var steps: [AgentSessionStep]
    public var startedAt: Date
    public var updatedAt: Date
    public var turnCostUSD: Double
    public var pendingApproval: PendingAgentApproval?

    public init(
        id: String,
        source: String,
        projectName: String,
        title: String,
        modelName: String? = nil,
        status: AgentSessionStatus = .running,
        steps: [AgentSessionStep] = [],
        startedAt: Date = Date(),
        updatedAt: Date = Date(),
        turnCostUSD: Double = 0,
        pendingApproval: PendingAgentApproval? = nil
    ) {
        self.id = id
        self.source = source
        self.projectName = projectName
        self.title = title
        self.modelName = modelName
        self.status = status
        self.steps = steps
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.turnCostUSD = turnCostUSD
        self.pendingApproval = pendingApproval
    }
}

public enum AntigravityApprovalPolicy: String, CaseIterable, Identifiable, Sendable {
    case monitorOnly
    case riskyCommands
    case shellCommands
    case writesAndCommands

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .monitorOnly: return "Monitor Only"
        case .riskyCommands: return "Risky Only"
        case .shellCommands: return "All Shell"
        case .writesAndCommands: return "Shell & Edits"
        }
    }

    private static let riskyShellPatterns: [String] = [
        "rm -rf",
        "rm -fr",
        "rm -r ",
        "sudo ",
        "git reset --hard",
        "git push --force",
        "git push -f",
        "git clean -f",
        "drop table",
        "drop database",
        "truncate table",
        "chmod -r",
        "chmod 777",
        "chown -r",
        "dd if=",
        "mkfs",
        "diskutil erase",
        "| sh",
        "| bash",
        "| zsh",
        "kill -9",
        "killall -9"
    ]

    public func requiresApproval(toolName: String, detail: String = "") -> Bool {
        let lower = toolName.lowercased()
        let isShell = lower == "run_command" || lower == "bash" || lower == "shell"
            || lower == "exec_command" || lower == "shell_command" || lower == "local_shell"
        let isWrite = lower == "write_file" || lower == "write_to_file" || lower == "edit_file"
            || lower == "replace_file_content" || lower == "multi_replace_file_content" || lower == "apply_patch"
        switch self {
        case .monitorOnly:
            return false
        case .riskyCommands:
            guard isShell else { return false }
            let normalized = detail
                .lowercased()
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if normalized == "sudo" {
                return true
            }
            return Self.riskyShellPatterns.contains { normalized.contains($0) }
        case .shellCommands:
            return isShell
        case .writesAndCommands:
            return isShell || isWrite
        }
    }
}

public enum CodexApprovalPolicy: String, CaseIterable, Identifiable, Sendable {
    case monitorOnly
    case riskyOnly
    case allEscalations

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .monitorOnly: return "Notify Only"
        case .riskyOnly: return "Risky Only"
        case .allEscalations: return "All Escalations"
        }
    }

    public func requiresApproval(
        toolName: String,
        detail: String = "",
        permissionMode: String? = nil,
        autoReviewEnabled: Bool = false
    ) -> Bool {
        if autoReviewEnabled {
            return false
        }
        if let mode = permissionMode?.lowercased(),
           mode == "dontask" || mode == "bypasspermissions" {
            return false
        }
        switch self {
        case .monitorOnly:
            return false
        case .riskyOnly:
            return AntigravityApprovalPolicy.riskyCommands.requiresApproval(toolName: toolName, detail: detail)
        case .allEscalations:
            return true
        }
    }
}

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
    public let justification: String?
    public let isQuestion: Bool

    public init(
        id: String,
        source: String,
        event: String,
        toolName: String,
        detail: String,
        justification: String? = nil,
        isQuestion: Bool
    ) {
        self.id = id
        self.source = source
        self.event = event
        self.toolName = toolName
        self.detail = detail
        self.justification = justification
        self.isQuestion = isQuestion
    }
}

@MainActor
@Observable
public final class AgentActivityModule: LiveActivityProvider, PeekContentProvider, InteractiveOverlayProvider, ToastProvider, NotchTabSectionProvider, SettingsSectionProvider, TabAttentionProvider {
    public let id = "agent-activity"
    public let displayName = "Agent Activity"
    public let iconSystemName = "cpu"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let targetTab: SharedTabHost = .ai
    public let defaultSectionOrder = 5
    public let settingsOrder = 20

    public private(set) var sessions: [AgentSession] = []
    public var selectedSessionID: String?
    public private(set) var recentEntries: [AgentTurnEntry] = []
    public private(set) var activeTool: String?
    public private(set) var activeToolIcon: String = "brand:antigravity"
    public private(set) var activeSource: String = "antigravity"
    public private(set) var activeSourceName: String = "Antigravity"
    public private(set) var activeElapsedSeconds: Int = 0
    public private(set) var latestTurnCostUSD: Double = 0
    public private(set) var pendingApprovals: [PendingAgentApproval] = []
    public var pendingApproval: PendingAgentApproval? { pendingApprovals.first }

    private static let agyApprovalPolicyKey = "notchcore.agents.agyApprovalPolicyV2"
    private static let codexApprovalPolicyKey = "notchcore.agents.codexApprovalPolicyV1"

    public var antigravityApprovalPolicy: AntigravityApprovalPolicy = .monitorOnly {
        didSet {
            userDefaults.set(antigravityApprovalPolicy.rawValue, forKey: Self.agyApprovalPolicyKey)
        }
    }

    public var codexApprovalPolicy: CodexApprovalPolicy = .monitorOnly {
        didSet {
            userDefaults.set(codexApprovalPolicy.rawValue, forKey: Self.codexApprovalPolicyKey)
        }
    }

    public let attentionTabID = "ai"

    public var hasAttentionNeeded: Bool {
        pendingApproval != nil || sessions.contains(where: { $0.status == .waitingApproval || $0.status == .waitingForUser })
    }

    private let ipcBroker: LocalIPCBroker
    private let userDefaults: UserDefaults
    private let codexConfigURL: URL
    private let pricingCatalog = ModelPricingCatalog.default
    @ObservationIgnored private nonisolated(unsafe) var listenTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var activeTickerTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var seedTask: Task<Void, Never>?
    @ObservationIgnored private var activeRunStartedAt: Date?
    @ObservationIgnored private var lastActivityHeartbeat: Date?
    @ObservationIgnored private var activeStalenessTimeoutSeconds: TimeInterval = 35
    private struct ExternalApprovalAlert: Equatable, Sendable {
        let sessionID: String
        let source: String
        let projectName: String
        let summary: String
        let expiresAt: Date
    }

    @ObservationIgnored private var externalApprovalAlert: ExternalApprovalAlert?
    @ObservationIgnored private var lastTurnFinishedToastAt: [String: Date] = [:]

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>

    @ObservationIgnored private var overlayContinuation: AsyncStream<OverlayRequest?>.Continuation?
    @ObservationIgnored public let overlayStream: AsyncStream<OverlayRequest?>

    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init(
        ipcBroker: LocalIPCBroker,
        userDefaults: UserDefaults = .standard,
        codexConfigURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml")
    ) {
        self.ipcBroker = ipcBroker
        self.userDefaults = userDefaults
        self.codexConfigURL = codexConfigURL
        if let raw = userDefaults.string(forKey: Self.agyApprovalPolicyKey),
           let policy = AntigravityApprovalPolicy(rawValue: raw) {
            self.antigravityApprovalPolicy = policy
        }
        if let raw = userDefaults.string(forKey: Self.codexApprovalPolicyKey),
           let policy = CodexApprovalPolicy(rawValue: raw) {
            self.codexApprovalPolicy = policy
        }
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        let ov = AsyncStream.makeStream(of: OverlayRequest?.self)
        self.overlayStream = ov.stream
        self.overlayContinuation = ov.continuation
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
    }

    deinit {
        listenTask?.cancel()
        activeTickerTask?.cancel()
        seedTask?.cancel()
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        if let hookBinary = AppBranding.bundledHookBinaryPath {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let antigravityURL = home.appendingPathComponent(".gemini/config/hooks.json")
            let claudeURL = home.appendingPathComponent(".claude/settings.json")
            let codexURL = home.appendingPathComponent(".codex/config.toml")
            Task.detached(priority: .utility) {
                let synced = HookConfigInstaller.syncInstalledHooksIfNeeded(
                    antigravityURL: antigravityURL,
                    claudeURL: claudeURL,
                    codexURL: codexURL,
                    hookBinaryPath: hookBinary
                )
                if !synced.isEmpty {
                    NotchLogger.agent.info("Auto-synced hook binary path for: \(synced.joined(separator: ", "), privacy: .public)")
                }
            }
        }
        seedTask?.cancel()
        seedTask = Task { [weak self] in
            let seeded = await Task.detached(priority: .utility) {
                Self.loadRecentAntigravitySessions()
            }.value
            guard !Task.isCancelled, let self else { return }
            for session in seeded where !self.sessions.contains(where: { $0.id == session.id }) {
                self.sessions.append(session)
            }
            if self.selectedSessionID == nil {
                self.selectedSessionID = self.sessions.first?.id
            }
        }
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
        seedTask?.cancel()
        seedTask = nil
        stopActiveTicker()
        activeTool = nil
        externalApprovalAlert = nil
        pendingApprovals.removeAll()
        for idx in sessions.indices {
            sessions[idx].pendingApproval = nil
            if sessions[idx].status == .waitingApproval || sessions[idx].status == .waitingForUser || sessions[idx].status == .running {
                sessions[idx].status = .finished
            }
        }
        state = .stopped
        activitiesContinuation?.yield([])
        overlayContinuation?.yield(nil)
    }

    public func handleBrokerEvent(_ brokerEvent: IPCBrokerEvent) async {
        switch brokerEvent {
        case .clientDisconnected(let cid):
            let hadMatch = pendingApprovals.contains(where: { $0.id == cid })
            pendingApprovals.removeAll { $0.id == cid }
            for idx in sessions.indices where sessions[idx].pendingApproval?.id == cid {
                sessions[idx].pendingApproval = nil
                sessions[idx].status = .running
            }
            if hadMatch {
                if let next = pendingApprovals.first {
                    publishApprovalOverlay(next)
                } else {
                    overlayContinuation?.yield(nil)
                }
                publishActivities()
            }
        case .envelope(let env):
            guard env.source == "claude" || env.source == "codex" || env.source == "antigravity" else { return }
            await processEnvelope(env)
        }
    }

    private func processEnvelope(_ env: IPCEnvelope) async {
        let rawJSON = Self.parseRawJSON(env.payload["raw"])
        let toolCallObj = rawJSON?["toolCall"] as? [String: Any]

        let toolName = (toolCallObj?["name"] as? String)
            ?? (rawJSON?["tool_name"] as? String)
            ?? (rawJSON?["tool"] as? String)
            ?? env.event

        let conversationID = (rawJSON?["conversationId"] as? String)
            ?? (rawJSON?["session_id"] as? String)
            ?? "\(env.source)-default"

        let cwd = (rawJSON?["cwd"] as? String)
            ?? ((rawJSON?["workspacePaths"] as? [String])?.first)
            ?? ""
        let projectName = cwd.isEmpty ? env.source.capitalized : URL(fileURLWithPath: cwd).lastPathComponent

        let modelName = (rawJSON?["modelName"] as? String)
            ?? (rawJSON?["model"] as? String)

        let userPrompt = (rawJSON?["lastUserInput"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = Self.extractDetail(from: rawJSON) ?? env.payload["raw"] ?? env.event
        let justification = Self.extractJustification(from: rawJSON, detail: detail)
        let permissionMode = rawJSON?["permission_mode"] as? String

        let turnCost = latestTurnCostUSD
        let transcriptPath = (rawJSON?["transcriptPath"] as? String) ?? (rawJSON?["transcript_path"] as? String)

        // Handle Antigravity PreToolUse blocking contract strictly per official hooks.md
        if env.source == "antigravity" && env.event == "PreToolUse" {
            let lowerTool = toolName.lowercased()
            let isQuestionTool = lowerTool == "ask_question"

            if isQuestionTool {
                // Immediately allow first so Antigravity displays its interactive prompt without deadlocking
                if env.mode == .request, let cid = env.correlationId {
                    await sendAntigravityDecision("allow", reason: nil, correlationId: cid)
                }
                upsertSession(
                    id: conversationID,
                    source: "antigravity",
                    projectName: projectName,
                    title: userPrompt,
                    modelName: modelName,
                    status: .waitingForUser,
                    step: AgentSessionStep(toolName: "Question", detail: detail, state: .running),
                    turnCostUSD: turnCost,
                    approval: nil
                )
                if !sessions.contains(where: { $0.id != conversationID && $0.status == .running }) {
                    clearActiveActivity()
                }
                toastContinuation?.yield(NotchToast(
                    title: "Antigravity has a question",
                    subtitle: detail,
                    iconSystemName: "questionmark.bubble.fill",
                    accentColorName: "orange",
                    targetTabID: "ai",
                    duration: 5.0
                ))
                publishActivities()
                return
            }

            if env.mode == .request, let cid = env.correlationId {
                if antigravityApprovalPolicy.requiresApproval(toolName: toolName, detail: detail) {
                    let approval = PendingAgentApproval(
                        id: cid,
                        source: "antigravity",
                        event: env.event,
                        toolName: toolName,
                        detail: detail,
                        isQuestion: false
                    )
                    let wasEmpty = pendingApprovals.isEmpty
                    pendingApprovals.append(approval)
                    upsertSession(
                        id: conversationID,
                        source: "antigravity",
                        projectName: projectName,
                        title: userPrompt,
                        modelName: modelName,
                        status: .waitingApproval,
                        step: AgentSessionStep(toolName: toolName, detail: detail, state: .running),
                        turnCostUSD: turnCost,
                        approval: approval
                    )
                    if wasEmpty {
                        publishApprovalOverlay(approval)
                    }
                    publishActivities()
                    return
                } else {
                    // Fast-path auto-allow (<1ms) while still tracking live tool step!
                    await sendAntigravityDecision("allow", reason: nil, correlationId: cid)
                }
            }
        } else if env.source == "codex" && env.mode == .request, let cid = env.correlationId {
            // Codex PermissionRequest runs BEFORE Guardian auto_review and BEFORE the Codex TUI prompt.
            // Respect codexApprovalPolicy (default: monitorOnly / Notify Only) and never intercept auto_review / bypass / dontAsk.
            let autoReviewEnabled = Self.isCodexAutoReviewEnabled(configURL: codexConfigURL)
            let isNonInteractiveMode = permissionMode.map {
                let lower = $0.lowercased()
                return lower == "dontask" || lower == "bypasspermissions"
            } ?? false
            if codexApprovalPolicy.requiresApproval(
                toolName: toolName,
                detail: detail,
                permissionMode: permissionMode,
                autoReviewEnabled: autoReviewEnabled
            ) {
                if externalApprovalAlert?.sessionID == conversationID {
                    externalApprovalAlert = nil
                }
                let approval = PendingAgentApproval(
                    id: cid,
                    source: env.source,
                    event: env.event,
                    toolName: toolName,
                    detail: detail,
                    justification: justification,
                    isQuestion: env.event == "AskUserQuestion"
                )
                let wasEmpty = pendingApprovals.isEmpty
                pendingApprovals.append(approval)
                upsertSession(
                    id: conversationID,
                    source: env.source,
                    projectName: projectName,
                    title: userPrompt,
                    modelName: modelName,
                    status: .waitingApproval,
                    step: AgentSessionStep(toolName: toolName, detail: detail, state: .running),
                    turnCostUSD: turnCost,
                    approval: approval
                )
                if wasEmpty {
                    publishApprovalOverlay(approval)
                }
                publishActivities()
            } else {
                // Fast-path pass-through ({}) so Codex handles approval natively (Guardian auto_review or TUI prompt + prefix rules).
                await sendPassthroughDecision(correlationId: cid)

                // If Codex is actually pausing for human confirmation in the terminal (not auto_review / bypass / dontAsk),
                // alert the user via an amber notch toast + persistent waiting pill until the user responds in Codex.
                if !autoReviewEnabled && !isNonInteractiveMode {
                    let friendly = Self.friendlyToolDisplay(toolName: toolName, detail: detail)
                    let summary = justification ?? detail
                    upsertSession(
                        id: conversationID,
                        source: env.source,
                        projectName: projectName,
                        title: userPrompt,
                        modelName: modelName,
                        status: .waitingForUser,
                        step: AgentSessionStep(toolName: friendly.shortTool, detail: detail, state: .running),
                        turnCostUSD: turnCost,
                        approval: nil
                    )
                    if !sessions.contains(where: { $0.id != conversationID && $0.status == .running }) {
                        clearActiveActivity()
                    }
                    externalApprovalAlert = ExternalApprovalAlert(
                        sessionID: conversationID,
                        source: env.source,
                        projectName: projectName,
                        summary: summary,
                        expiresAt: Date().addingTimeInterval(120)
                    )
                    toastContinuation?.yield(NotchToast(
                        title: "\(Self.providerLabel(env.source)) needs approval · \(projectName)",
                        subtitle: summary,
                        iconSystemName: "exclamationmark.shield.fill",
                        accentColorName: "orange",
                        targetTabID: "ai",
                        duration: 6.0
                    ))
                    publishActivities()
                }
            }
            return
        } else if env.mode == .request, let cid = env.correlationId {
            // Claude Code PermissionRequest / AskUserQuestion
            let approval = PendingAgentApproval(
                id: cid,
                source: env.source,
                event: env.event,
                toolName: toolName,
                detail: detail,
                justification: justification,
                isQuestion: env.event == "AskUserQuestion"
            )
            let wasEmpty = pendingApprovals.isEmpty
            pendingApprovals.append(approval)
            upsertSession(
                id: conversationID,
                source: env.source,
                projectName: projectName,
                title: userPrompt,
                modelName: modelName,
                status: .waitingApproval,
                step: AgentSessionStep(toolName: toolName, detail: detail, state: .running),
                turnCostUSD: turnCost,
                approval: approval
            )
            if wasEmpty {
                publishApprovalOverlay(approval)
            }
            publishActivities()
            return
        }

        if let transcriptPath, env.event == "Stop" || env.event == "PostToolUse" {
            let catalog = pricingCatalog
            Task.detached(priority: .utility) { [weak self] in
                let computed = Self.computeLatestTurnCost(transcriptPath: transcriptPath, catalog: catalog)
                guard computed > 0 else { return }
                await MainActor.run { [weak self] in
                    self?.latestTurnCostUSD = computed
                    if let idx = self?.sessions.firstIndex(where: { $0.id == conversationID }) {
                        self?.sessions[idx].turnCostUSD = computed
                    }
                }
            }
        }

        // Non-blocking lifecycle events (SessionStart, PreInvocation, PreToolUse(fast), PostToolUse, Stop, notify)
        if externalApprovalAlert?.sessionID == conversationID {
            externalApprovalAlert = nil
        }
        switch env.event {
        case "SessionStart":
            upsertSession(
                id: conversationID,
                source: env.source,
                projectName: projectName,
                title: userPrompt,
                modelName: modelName,
                status: .running,
                step: nil,
                turnCostUSD: turnCost,
                approval: nil
            )
        case "PreInvocation":
            let title = Self.collapsedActivityTitle(source: env.source, projectName: projectName)
            beginActiveActivity(source: env.source, title: title, icon: Self.providerIcon(env.source), stalenessTimeout: 45)
            upsertSession(
                id: conversationID,
                source: env.source,
                projectName: projectName,
                title: userPrompt,
                modelName: modelName,
                status: .running,
                step: nil,
                turnCostUSD: turnCost,
                approval: nil
            )
        case "PreToolUse":
            let friendly = Self.friendlyToolDisplay(toolName: toolName, detail: detail)
            beginActiveActivity(source: env.source, title: friendly.title, icon: friendly.icon, stalenessTimeout: 60)
            upsertSession(
                id: conversationID,
                source: env.source,
                projectName: projectName,
                title: userPrompt,
                modelName: modelName,
                status: .running,
                step: AgentSessionStep(toolName: friendly.shortTool, detail: detail, state: .running),
                turnCostUSD: turnCost,
                approval: nil
            )
        case "PostToolUse":
            let failed = ((rawJSON?["error"] as? String)?.isEmpty == false)
            completeLatestStep(sessionID: conversationID, toolName: toolName, failed: failed)
            let title = Self.collapsedActivityTitle(source: env.source, projectName: projectName)
            beginActiveActivity(source: env.source, title: title, icon: Self.providerIcon(env.source), stalenessTimeout: 18)
        case "Stop", "notify":
            let reason = (rawJSON?["terminationReason"] as? String) ?? ""
            let isError = reason == "ERROR" || ((rawJSON?["error"] as? String)?.isEmpty == false)
            completeAllRunningSteps(sessionID: conversationID, failed: isError)
            upsertSession(
                id: conversationID,
                source: env.source,
                projectName: projectName,
                title: userPrompt,
                modelName: modelName,
                status: .waitingForUser,
                step: nil,
                turnCostUSD: turnCost,
                approval: nil
            )
            if !sessions.contains(where: { $0.id != conversationID && $0.status == .running }) {
                clearActiveActivity()
            }
            let dedupKey = "\(env.source)::\(projectName)"
            let now = Date()
            let shouldToast = lastTurnFinishedToastAt[dedupKey].map { now.timeIntervalSince($0) > 2.5 } ?? true
            if shouldToast {
                lastTurnFinishedToastAt[dedupKey] = now
                let finishedSession = sessions.first(where: { $0.id == conversationID })
                let stepCount = finishedSession?.steps.count ?? 0
                let summaryBase = (finishedSession?.title.isEmpty == false ? finishedSession?.title : nil) ?? projectName
                let finishedSubtitle: String = {
                    if isError { return "Stopped with error · \(projectName)" }
                    if stepCount > 0 {
                        return "\(summaryBase) · \(stepCount) \(stepCount == 1 ? "step" : "steps")"
                    }
                    return summaryBase
                }()
                toastContinuation?.yield(NotchToast(
                    title: isError ? "\(Self.shortBrandName(env.source)) stopped" : "\(Self.shortBrandName(env.source)) finished",
                    subtitle: finishedSubtitle,
                    iconSystemName: isError ? "exclamationmark.triangle.fill" : Self.providerIcon(env.source),
                    accentColorName: isError ? "orange" : Self.providerAccentName(env.source),
                    targetTabID: "ai",
                    duration: 4.5,
                    trailingStyle: isError ? .chevron : .checkmarkRing
                ))
            }
        default:
            break
        }

        let entry = AgentTurnEntry(
            source: env.source,
            event: env.event,
            toolName: toolName,
            summary: detail,
            turnCostUSD: turnCost
        )
        recentEntries.insert(entry, at: 0)
        if recentEntries.count > 30 {
            recentEntries.removeLast(recentEntries.count - 30)
        }
        publishActivities()
    }

    public func respondToApproval(id approvalID: String? = nil, allow: Bool, answerText: String? = nil) async {
        let targetIndex: Int?
        if let approvalID {
            targetIndex = pendingApprovals.firstIndex(where: { $0.id == approvalID })
        } else {
            targetIndex = pendingApprovals.isEmpty ? nil : 0
        }
        guard let targetIndex else { return }
        let approval = pendingApprovals.remove(at: targetIndex)

        for idx in sessions.indices where sessions[idx].pendingApproval?.id == approval.id {
            sessions[idx].pendingApproval = nil
            sessions[idx].status = allow ? .running : .waitingForUser
            if !allow, let lastIdx = sessions[idx].steps.indices.last {
                sessions[idx].steps[lastIdx].state = .failed
            }
        }
        if let next = pendingApprovals.first {
            publishApprovalOverlay(next)
        } else {
            overlayContinuation?.yield(nil)
        }
        if allow {
            let friendly = Self.friendlyToolDisplay(toolName: approval.toolName, detail: approval.detail)
            beginActiveActivity(source: approval.source, title: friendly.title, icon: friendly.icon, stalenessTimeout: 120)
        } else if pendingApprovals.isEmpty && !sessions.contains(where: { $0.status == .running }) {
            clearActiveActivity()
        }
        publishActivities()

        if approval.source == "antigravity" {
            await sendAntigravityDecision(
                allow ? "allow" : "deny",
                reason: allow ? nil : "Denied from NotchCore",
                correlationId: approval.id
            )
            return
        }

        let responseObj: [String: Any]
        if approval.isQuestion {
            responseObj = [
                "hookSpecificOutput": [
                    "hookEventName": approval.event,
                    "answer": answerText ?? ""
                ]
            ]
        } else {
            var decision: [String: Any] = [
                "behavior": allow ? "allow" : "deny"
            ]
            if !allow {
                decision["message"] = "Denied from NotchCore"
            }
            responseObj = [
                "hookSpecificOutput": [
                    "hookEventName": "PermissionRequest",
                    "decision": decision
                ]
            ]
        }

        if let data = try? JSONSerialization.data(withJSONObject: responseObj) {
            await ipcBroker.sendResponse(data, for: approval.id)
        }
    }

    /// Passes a pending `PermissionRequest` back to the host CLI (Codex / Claude) without returning a decision,
    /// letting the terminal TUI show its native approval prompt (including persistent prefix rules).
    public func deferApprovalToClient(id approvalID: String? = nil) async {
        let targetIndex: Int?
        if let approvalID {
            targetIndex = pendingApprovals.firstIndex(where: { $0.id == approvalID })
        } else {
            targetIndex = pendingApprovals.isEmpty ? nil : 0
        }
        guard let targetIndex else { return }
        let approval = pendingApprovals.remove(at: targetIndex)

        for idx in sessions.indices where sessions[idx].pendingApproval?.id == approval.id {
            sessions[idx].pendingApproval = nil
            sessions[idx].status = .waitingForUser
        }
        if let next = pendingApprovals.first {
            publishApprovalOverlay(next)
        } else {
            overlayContinuation?.yield(nil)
        }
        if pendingApprovals.isEmpty && !sessions.contains(where: { $0.status == .running }) {
            clearActiveActivity()
        }
        publishActivities()

        await sendPassthroughDecision(correlationId: approval.id)
    }

    private func sendPassthroughDecision(correlationId: String) async {
        await ipcBroker.sendResponse(Data("{}\n".utf8), for: correlationId)
    }

    public static func isCodexAutoReviewEnabled(configURL: URL) -> Bool {
        guard let content = try? String(contentsOf: configURL, encoding: .utf8) else { return false }
        for line in content.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            // Stop at the first TOML [table] header; `approvals_reviewer` is a root-level setting.
            if trimmed.hasPrefix("[") { break }
            guard trimmed.hasPrefix("approvals_reviewer") else { continue }
            let afterKey = trimmed.dropFirst("approvals_reviewer".count).drop(while: { $0 == " " || $0 == "\t" })
            guard afterKey.first == "=" else { continue }
            var valuePart = String(afterKey.dropFirst()).trimmingCharacters(in: .whitespaces)
            if let commentIdx = valuePart.firstIndex(of: "#") {
                valuePart = String(valuePart[..<commentIdx]).trimmingCharacters(in: .whitespaces)
            }
            let unquoted = valuePart.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")).lowercased()
            return unquoted == "auto_review" || unquoted == "guardian_subagent"
        }
        return false
    }

    public func markSessionRead(_ sessionID: String) {
        if let idx = sessions.firstIndex(where: { $0.id == sessionID }),
           sessions[idx].status == .waitingForUser {
            sessions[idx].status = .finished
        }
        if externalApprovalAlert?.sessionID == sessionID {
            externalApprovalAlert = nil
            publishActivities()
        }
    }

    private func sendAntigravityDecision(_ decision: String, reason: String?, correlationId: String) async {
        var obj: [String: Any] = ["decision": decision]
        if let reason {
            obj["reason"] = reason
        }
        if let data = try? JSONSerialization.data(withJSONObject: obj) {
            await ipcBroker.sendResponse(data, for: correlationId)
        }
    }

    private func upsertSession(
        id: String,
        source: String,
        projectName: String,
        title: String?,
        modelName: String?,
        status: AgentSessionStatus,
        step: AgentSessionStep?,
        turnCostUSD: Double,
        approval: PendingAgentApproval?
    ) {
        let now = Date()
        if let idx = sessions.firstIndex(where: { $0.id == id }) {
            sessions[idx].projectName = projectName
            if let title, !title.isEmpty {
                sessions[idx].title = title
            }
            if let modelName, !modelName.isEmpty, modelName != "auto" {
                sessions[idx].modelName = modelName
            }
            sessions[idx].status = status
            sessions[idx].updatedAt = now
            if turnCostUSD > 0 {
                sessions[idx].turnCostUSD = turnCostUSD
            }
            sessions[idx].pendingApproval = approval
            if let step {
                for sIdx in sessions[idx].steps.indices where sessions[idx].steps[sIdx].state == .running {
                    sessions[idx].steps[sIdx].state = .done
                }
                sessions[idx].steps.append(step)
                if sessions[idx].steps.count > 12 {
                    sessions[idx].steps.removeFirst(sessions[idx].steps.count - 12)
                }
            }
            let updated = sessions.remove(at: idx)
            sessions.insert(updated, at: 0)
        } else {
            let session = AgentSession(
                id: id,
                source: source,
                projectName: projectName,
                title: (title?.isEmpty == false ? title! : "\(Self.providerLabel(source)) session"),
                modelName: (modelName == "auto" ? nil : modelName),
                status: status,
                steps: step.map { [$0] } ?? [],
                startedAt: now,
                updatedAt: now,
                turnCostUSD: turnCostUSD,
                pendingApproval: approval
            )
            sessions.insert(session, at: 0)
            if sessions.count > 12 {
                sessions.removeLast(sessions.count - 12)
            }
        }
        if selectedSessionID == nil || approval != nil {
            selectedSessionID = id
        }
    }

    private func completeLatestStep(sessionID: String, toolName: String, failed: Bool) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let short = Self.friendlyToolDisplay(toolName: toolName, detail: "").shortTool
        if let sIdx = sessions[idx].steps.lastIndex(where: { ($0.toolName == toolName || $0.toolName == short) && $0.state == .running })
            ?? sessions[idx].steps.lastIndex(where: { $0.state == .running }) {
            sessions[idx].steps[sIdx].state = failed ? .failed : .done
        }
        sessions[idx].updatedAt = Date()
    }

    private func completeAllRunningSteps(sessionID: String, failed: Bool) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        for sIdx in sessions[idx].steps.indices where sessions[idx].steps[sIdx].state == .running {
            sessions[idx].steps[sIdx].state = failed ? .failed : .done
        }
    }

    /// Reads recent local documented Antigravity `transcript.jsonl` tails off the main thread so active sessions appear on launch.
    private nonisolated static func loadRecentAntigravitySessions() -> [AgentSession] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let brainDirs = [
            home.appendingPathComponent(".gemini/antigravity-cli/brain"),
            home.appendingPathComponent(".gemini/antigravity/brain")
        ]
        let fm = FileManager.default
        var candidates: [(id: String, url: URL, modDate: Date)] = []

        for root in brainDirs where fm.fileExists(atPath: root.path) {
            guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for dir in dirs {
                let transcript = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                if let attrs = try? fm.attributesOfItem(atPath: transcript.path),
                   let mod = attrs[.modificationDate] as? Date {
                    candidates.append((dir.lastPathComponent, transcript, mod))
                }
            }
        }

        candidates.sort { $0.modDate > $1.modDate }
        var loaded: [AgentSession] = []
        for item in candidates.prefix(3) {
            guard let content = readTailString(url: item.url, maxBytes: 65_536) else { continue }
            let lines = content.split(separator: "\n").suffix(40)
            var model: String?
            var lastPrompt: String?
            var steps: [AgentSessionStep] = []

            for line in lines {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let m = obj["model"] as? String, !m.isEmpty {
                    model = m
                }
                if (obj["type"] as? String) == "user_input",
                   let text = obj["content"] as? String, !text.isEmpty {
                    lastPrompt = text.replacingOccurrences(of: "\n", with: " ")
                }
                if let calls = obj["tool_calls"] as? [[String: Any]] {
                    for call in calls.suffix(3) {
                        let name = (call["name"] as? String) ?? "tool"
                        steps.append(AgentSessionStep(toolName: name, detail: name, state: .done, timestamp: item.modDate))
                    }
                }
            }

            let isRecent = Date().timeIntervalSince(item.modDate) < 90
            loaded.append(AgentSession(
                id: item.id,
                source: "antigravity",
                projectName: "Antigravity",
                title: lastPrompt.map { String($0.prefix(72)) } ?? "Session \(item.id.prefix(8))",
                modelName: model,
                status: isRecent ? .running : .finished,
                steps: Array(steps.suffix(5)),
                startedAt: item.modDate,
                updatedAt: item.modDate
            ))
        }
        return loaded
    }

    private nonisolated static func readTailString(url: URL, maxBytes: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let endOffset = try? handle.seekToEnd() else { return nil }
        let startOffset = endOffset > maxBytes ? (endOffset - maxBytes) : 0
        try? handle.seek(toOffset: startOffset)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        if startOffset > 0, let nl = data.firstIndex(of: UInt8(ascii: "\n")) {
            return String(decoding: data[data.index(after: nl)...], as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func beginActiveActivity(source: String, title: String, icon: String, stalenessTimeout: TimeInterval) {
        let now = Date()
        if activeTool == nil || activeRunStartedAt == nil {
            activeRunStartedAt = now
            activeElapsedSeconds = 0
        }
        activeSource = source
        activeSourceName = Self.providerLabel(source)
        activeTool = title
        activeToolIcon = Self.providerIcon(source)
        lastActivityHeartbeat = now
        activeStalenessTimeoutSeconds = stalenessTimeout
        ensureActiveTickerRunning()
    }

    private func clearActiveActivity() {
        stopActiveTicker()
        activeTool = nil
        activeRunStartedAt = nil
        lastActivityHeartbeat = nil
        activeElapsedSeconds = 0
    }

    private func ensureActiveTickerRunning() {
        guard activeTickerTask == nil else { return }
        activeTickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { break }
                guard let started = self.activeRunStartedAt,
                      let heartbeat = self.lastActivityHeartbeat else {
                    self.clearActiveActivity()
                    self.publishActivities()
                    break
                }
                let now = Date()
                if now.timeIntervalSince(heartbeat) >= self.activeStalenessTimeoutSeconds && self.pendingApproval == nil {
                    // Auto-retract stale agent pill so it NEVER gets stuck on the notch
                    self.clearActiveActivity()
                    for idx in self.sessions.indices where self.sessions[idx].status == .running {
                        self.sessions[idx].status = .finished
                    }
                    self.publishActivities()
                    break
                }
                self.activeElapsedSeconds = max(0, Int(now.timeIntervalSince(started)))
                self.publishActivities()
            }
        }
    }

    private func stopActiveTicker() {
        activeTickerTask?.cancel()
        activeTickerTask = nil
    }

    private static func formatElapsed(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }

    public static func friendlyToolDisplay(toolName: String, detail: String) -> (title: String, shortTool: String, icon: String) {
        let lower = toolName.lowercased()
        let compactDetail = detail
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shortTarget = compactDetail.count > 22 ? String(compactDetail.prefix(22)) + "…" : compactDetail

        switch lower {
        case "run_command", "bash", "shell", "exec_command", "shell_command", "local_shell":
            let cmd = compactDetail.split(separator: " ").prefix(2).joined(separator: " ")
            return (cmd.isEmpty ? "Running command" : "Run: \(cmd)", "Run", "terminal.fill")
        case "edit_file", "write_file", "replace_file_content", "apply_patch":
            let file = URL(fileURLWithPath: compactDetail).lastPathComponent
            return (file.isEmpty ? "Editing file" : "Edit \(file)", "Edit", "pencil.line")
        case "read_file", "view_file":
            let file = URL(fileURLWithPath: compactDetail).lastPathComponent
            return (file.isEmpty ? "Reading file" : "Read \(file)", "Read", "doc.text")
        case "search_web":
            return ("Searching web", "Search", "globe")
        case "grep_search", "find_by_name":
            return (shortTarget.isEmpty ? "Searching code" : "Find \(shortTarget)", "Search", "magnifyingglass")
        default:
            let clean = toolName.replacingOccurrences(of: "_", with: " ").capitalized
            return (clean.isEmpty ? "Working" : clean, clean, "sparkle")
        }
    }

    private func publishActivities() {
        var items: [LiveActivityItem] = []
        if let approval = pendingApproval {
            let friendly = Self.friendlyToolDisplay(toolName: approval.toolName, detail: approval.detail)
            items.append(LiveActivityItem(
                id: "agent-approval-\(approval.id)",
                moduleID: id,
                title: "\(Self.shortBrandName(approval.source)) · \(friendly.shortTool)",
                subtitle: "Allow?",
                iconSystemName: Self.providerIcon(approval.source),
                accentColorName: "orange",
                priority: .criticalApproval,
                isAnimated: true
            ))
        } else if let alert = externalApprovalAlert, alert.expiresAt > Date() {
            items.append(LiveActivityItem(
                id: "agent-external-approval-\(alert.sessionID)",
                moduleID: id,
                title: Self.collapsedActivityTitle(source: alert.source, projectName: alert.projectName),
                subtitle: "Approve",
                iconSystemName: Self.providerIcon(alert.source),
                accentColorName: "orange",
                priority: .criticalApproval,
                isAnimated: true,
                expiresAt: alert.expiresAt
            ))
        } else if let tool = activeTool {
            let elapsedStr = Self.formatElapsed(activeElapsedSeconds)
            items.append(LiveActivityItem(
                id: "agent-active",
                moduleID: id,
                title: tool,
                subtitle: elapsedStr,
                iconSystemName: Self.providerIcon(activeSource),
                accentColorName: Self.providerAccentName(activeSource),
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
            AnyView(AgentApprovalOverlayView(
                approval: approval,
                onRespond: { allow, answer in
                    Task { await self?.respondToApproval(id: approval.id, allow: allow, answerText: answer) }
                },
                onDefer: approval.source == "codex" ? {
                    Task { await self?.deferApprovalToClient(id: approval.id) }
                } : nil
            ))
        }
        overlayContinuation?.yield(request)
    }

    public func makePeekView(for activityID: String) -> AnyView? {
        if let alert = externalApprovalAlert, alert.expiresAt > Date() {
            let brand = AIProviderBrand.from(source: alert.source)
            return AnyView(
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill((brand?.brandColor ?? NotchTheme.amber).opacity(0.22))
                        if let brand {
                            AIProviderBrandIcon(brand: brand, size: 15, color: brand == .antigravity ? nil : (brand == .codex ? .white : brand.brandColor))
                        } else {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundStyle(NotchTheme.amber)
                        }
                    }
                    .frame(width: 28, height: 28)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(Self.shortBrandName(alert.source)) needs approval")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(alert.summary)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(NotchTheme.amber)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            )
        }
        let brand = AIProviderBrand.from(source: activeSource)
        return AnyView(
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill((brand?.brandColor ?? NotchTheme.purple).opacity(0.22))
                    if let brand {
                        AIProviderBrandIcon(brand: brand, size: 15, color: brand == .antigravity ? nil : (brand == .codex ? .white : brand.brandColor))
                    } else {
                        Image(systemName: "sparkles")
                            .foregroundStyle(NotchTheme.purple)
                    }
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 1) {
                    Text(activeTool ?? "Agent active")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(Self.shortBrandName(activeSource)) · \(Self.formatElapsed(activeElapsedSeconds))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer()
                if latestTurnCostUSD > 0 {
                    Text(String(format: "$%.4f", latestTurnCostUSD))
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        )
    }

    public func makeSectionView() -> AnyView {
        AnyView(AgentProgressWorkspaceView(module: self))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(AgentSettingsSectionView(module: self))
    }

    public static func providerLabel(_ source: String) -> String {
        switch source.lowercased() {
        case "antigravity": return "Antigravity"
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        default: return source.capitalized
        }
    }

    public static func shortBrandName(_ source: String) -> String {
        switch source.lowercased() {
        case "antigravity": return "Antigravity"
        case "claude": return "Claude"
        case "codex": return "Codex"
        default: return source.capitalized
        }
    }

    public static func providerAccentName(_ source: String) -> String {
        switch source.lowercased() {
        case "claude": return "orange"
        case "antigravity": return "purple"
        case "codex": return "green"
        default: return "orange"
        }
    }

    public static func compactProviderLabel(_ source: String) -> String {
        switch source.lowercased() {
        case "antigravity": return "AGY"
        case "claude": return "Claude"
        case "codex": return "Codex"
        default: return source.capitalized
        }
    }

    public static func collapsedActivityTitle(source: String, projectName: String) -> String {
        let prefix = compactProviderLabel(source)
        let trimmed = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty
            || trimmed.caseInsensitiveCompare(source) == .orderedSame
            || trimmed.caseInsensitiveCompare(providerLabel(source)) == .orderedSame
            || trimmed.caseInsensitiveCompare(prefix) == .orderedSame {
            return prefix
        }
        return "\(prefix) · \(trimmed)"
    }

    public static func providerIcon(_ source: String) -> String {
        if let brand = AIProviderBrand.from(source: source) {
            return brand.iconToken
        }
        return "cpu"
    }

    private static func parseRawJSON(_ raw: String?) -> [String: Any]? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func extractDetail(from json: [String: Any]?) -> String? {
        guard let json else { return nil }
        // Antigravity camelCase `toolCall.args`
        if let toolCall = json["toolCall"] as? [String: Any],
           let args = toolCall["args"] as? [String: Any] {
            if let cmd = args["CommandLine"] as? String { return cmd }
            if let cmd = args["command"] as? String { return cmd }
            if let path = args["Path"] as? String { return URL(fileURLWithPath: path).lastPathComponent }
            if let path = args["file_path"] as? String { return URL(fileURLWithPath: path).lastPathComponent }
            if let qs = args["questions"] as? [[String: Any]], let first = qs.first?["question"] as? String {
                return first
            }
            if let q = args["question"] as? String { return q }
            if let summary = args["toolSummary"] as? String { return summary }
        }
        // Claude / Codex snake_case `tool_input`
        if let input = json["tool_input"] as? [String: Any] {
            if let cmd = input["command"] as? String { return cmd }
            if let cmd = input["cmd"] as? String { return cmd }
            if let path = input["file_path"] as? String { return URL(fileURLWithPath: path).lastPathComponent }
            if let path = input["path"] as? String { return URL(fileURLWithPath: path).lastPathComponent }
            if let q = input["question"] as? String { return q }
        }
        return (json["command"] as? String)
            ?? (json["reason"] as? String)
            ?? (json["lastUserInput"] as? String)
            ?? (json["last-assistant-message"] as? String)
            ?? (json["message"] as? String)
    }

    private static func extractJustification(from json: [String: Any]?, detail: String) -> String? {
        guard let json else { return nil }
        var candidate: String?
        if let input = json["tool_input"] as? [String: Any] {
            candidate = (input["description"] as? String) ?? (input["justification"] as? String)
        }
        if candidate == nil {
            candidate = (json["description"] as? String) ?? (json["justification"] as? String)
        }
        guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != detail else {
            return nil
        }
        return trimmed
    }

    private nonisolated static func computeLatestTurnCost(transcriptPath: String, catalog: ModelPricingCatalog) -> Double {
        guard let content = readTailString(url: URL(fileURLWithPath: transcriptPath), maxBytes: 65_536) else { return 0 }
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

/// Slim horizontal permission banner matching Reference Img 5 ("Claude needs your permission" + Deny / Allow).
private struct AgentApprovalOverlayView: View {
    let approval: PendingAgentApproval
    let onRespond: (Bool, String?) -> Void
    let onDefer: (() -> Void)?
    @State private var answerText = ""

    private var brandColor: Color {
        switch approval.source.lowercased() {
        case "claude": return Color(red: 0.85, green: 0.52, blue: 0.34)
        case "antigravity": return NotchTheme.purple
        case "codex": return NotchTheme.mint
        default: return NotchTheme.amber
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                // Rounded-square provider badge with bottom-right amber hand sub-badge
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(brandColor.opacity(0.90))
                        .frame(width: 38, height: 38)
                        .overlay {
                            if let brand = AIProviderBrand.from(source: approval.source) {
                                AIProviderBrandIcon(brand: brand, size: 20, color: .white)
                            } else {
                                Image(systemName: AgentActivityModule.providerIcon(approval.source))
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                    Circle()
                        .fill(Color.black)
                        .frame(width: 16, height: 16)
                        .overlay {
                            Image(systemName: approval.isQuestion ? "questionmark" : "hand.raised.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(NotchTheme.amber)
                        }
                        .offset(x: 3, y: 3)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(approval.isQuestion
                        ? "\(AgentActivityModule.shortBrandName(approval.source)) has a question"
                        : "\(AgentActivityModule.shortBrandName(approval.source)) needs your permission")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(approval.detail)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(brandColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                if !approval.isQuestion {
                    HStack(spacing: 7) {
                        if let onDefer {
                            Button("In Codex") {
                                onDefer()
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.08), in: Capsule())
                            .buttonStyle(.plain)
                        }

                        Button("Deny") {
                            onRespond(false, nil)
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 15)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.13), in: Capsule())
                        .buttonStyle(.plain)

                        Button("Allow") {
                            onRespond(true, nil)
                        }
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(brandColor, in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
            }

            if approval.isQuestion {
                HStack(spacing: 8) {
                    TextField("Type your answer...", text: $answerText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("Send") {
                        onRespond(true, answerText)
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: brandColor, isProminent: true))
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }
}

/// NotchClippy-inspired Home card for Agents with inline Deny / Allow interaction controls.
private struct AgentHomeCardView: View {
    let module: AgentActivityModule

    private func statusColor(_ status: AgentSessionStatus) -> Color {
        switch status {
        case .waitingApproval, .waitingForUser: return NotchTheme.amber
        case .running: return NotchTheme.mint
        case .finished: return NotchTheme.textTertiary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            NotchCardHeader("Agents", icon: "sparkles", tint: NotchTheme.purple) {
                if module.sessions.count > 0 {
                    NotchMicroBadge("\(module.sessions.count) live", tint: module.hasAttentionNeeded ? NotchTheme.amber : .white)
                }
            }

            if let approval = module.pendingApproval {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: AgentActivityModule.providerIcon(approval.source))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(NotchTheme.amber)
                        Text(AgentActivityModule.providerLabel(approval.source))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("is waiting for you")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(NotchTheme.amber)
                            .lineLimit(1)
                    }

                    if let justification = approval.justification {
                        Text(justification)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }

                    Text(approval.detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    HStack(spacing: 7) {
                        Button("Deny") {
                            Task { await module.respondToApproval(id: approval.id, allow: false) }
                        }
                        .buttonStyle(NotchPillButtonStyle())
                        Button("Allow") {
                            Task { await module.respondToApproval(id: approval.id, allow: true) }
                        }
                        .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.mint, isProminent: true))
                        if approval.source == "codex" {
                            Button("Decide in Codex") {
                                Task { await module.deferApprovalToClient(id: approval.id) }
                            }
                            .buttonStyle(NotchPillButtonStyle())
                        }
                        Spacer()
                    }
                }
            } else if !module.sessions.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(module.sessions.prefix(2)) { session in
                        HStack(spacing: 7) {
                            Image(systemName: AgentActivityModule.providerIcon(session.source))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(session.source == "antigravity" ? NotchTheme.purple : NotchTheme.cyan)
                                .frame(width: 20, height: 20)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(session.projectName)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    if session.status == .waitingForUser {
                                        Text("waiting")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(NotchTheme.amber)
                                    }
                                }
                                Text(session.steps.last?.detail ?? session.title)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(NotchTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Circle()
                                .fill(statusColor(session.status))
                                .frame(width: 6.5, height: 6.5)
                        }
                    }
                }
            } else {
                Text("Install Antigravity, Claude Code, or Codex hooks in Settings for live session controls.")
                    .font(.system(size: 11))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// NotchClippy-inspired 2-pane Master-Detail Agents workspace (Sessions sidebar + Step timeline + Allow/Deny action bar).
private struct AgentTabSectionView: View {
    @Bindable var module: AgentActivityModule
    @State private var antigravityHooksInstalled = false
    @State private var hookInstallError: String?

    private var hooksURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config/hooks.json")
    }

    private var hookBinaryPath: String? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/notchcore-hook").path
        return FileManager.default.isExecutableFile(atPath: bundled) ? bundled : nil
    }

    private var selectedSession: AgentSession? {
        if let id = module.selectedSessionID, let match = module.sessions.first(where: { $0.id == id }) {
            return match
        }
        return module.sessions.first
    }

    private func dotColor(_ status: AgentSessionStatus) -> Color {
        switch status {
        case .waitingApproval, .waitingForUser: return NotchTheme.amber
        case .running: return NotchTheme.mint
        case .finished: return Color.white.opacity(0.32)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !antigravityHooksInstalled {
                HStack(spacing: 10) {
                    Image(systemName: "sparkle")
                        .foregroundStyle(NotchTheme.purple)
                    Text("Connect Antigravity hooks (~/.gemini/config/hooks.json) for live tool tracking & Allow/Deny in the notch.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                    Spacer()
                    Button("Connect Antigravity") {
                        guard let bin = hookBinaryPath else {
                            hookInstallError = "Bundled notchcore-hook helper not found in app bundle."
                            return
                        }
                        do {
                            try HookConfigInstaller.installAntigravityHooks(hooksURL: hooksURL, hookBinaryPath: bin)
                            antigravityHooksInstalled = HookConfigInstaller.isAntigravityInstalled(hooksURL: hooksURL)
                            hookInstallError = nil
                        } catch {
                            hookInstallError = error.localizedDescription
                        }
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.mint, isProminent: true))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(NotchTheme.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(NotchTheme.purple.opacity(0.35), lineWidth: 0.6)
                }
            }

            HStack(spacing: 12) {
                // LEFT SIDEBAR: Sessions list (NotchClippy Image 4)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5) {
                        if module.sessions.isEmpty {
                            Text("No active agent sessions yet.")
                                .font(.system(size: 11))
                                .foregroundStyle(NotchTheme.textSecondary)
                                .padding(12)
                        } else {
                            ForEach(module.sessions) { session in
                                let isSelected = selectedSession?.id == session.id
                                Button {
                                    module.selectedSessionID = session.id
                                    module.markSessionRead(session.id)
                                } label: {
                                    HStack(spacing: 9) {
                                        Image(systemName: AgentActivityModule.providerIcon(session.source))
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(session.source == "antigravity" ? NotchTheme.purple : (session.source == "claude" ? NotchTheme.amber : .white))
                                            .frame(width: 24, height: 24)
                                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(session.projectName)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Text(session.steps.last?.detail ?? session.status.label)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(NotchTheme.textSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                        Circle()
                                            .fill(dotColor(session.status))
                                            .frame(width: 7, height: 7)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(
                                        isSelected ? Color.white.opacity(0.11) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(width: 215)

                // RIGHT DETAIL PANE: Selected Session Timeline + Action Bar (NotchClippy Image 4)
                VStack(alignment: .leading, spacing: 10) {
                    if let session = selectedSession {
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                Text("\(AgentActivityModule.providerLabel(session.source)) · \(session.projectName)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(NotchTheme.textSecondary)
                            }
                            Spacer()
                            if let model = session.modelName {
                                Text(model)
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                        }

                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(session.steps.suffix(6)) { step in
                                    HStack(spacing: 8) {
                                        Image(systemName: step.state == .done ? "checkmark" : (step.state == .failed ? "xmark" : "chevron.right"))
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(step.state == .done ? NotchTheme.textSecondary : (step.state == .failed ? NotchTheme.red : .white))
                                            .frame(width: 12)
                                        Text("\(step.toolName) \(step.detail == step.toolName ? "" : step.detail)")
                                            .font(.system(size: 11.5, design: step.state == .running ? .monospaced : .default))
                                            .foregroundStyle(step.state == .running ? .white : NotchTheme.textSecondary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(step.timestamp, style: .relative)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(NotchTheme.textTertiary)
                                    }
                                }
                            }
                        }

                        Spacer(minLength: 4)

                        if let approval = session.pendingApproval ?? (module.pendingApproval?.source == session.source ? module.pendingApproval : nil) {
                            VStack(alignment: .leading, spacing: 6) {
                                if let justification = approval.justification {
                                    Text(justification)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.82))
                                        .lineLimit(2)
                                }
                                HStack(spacing: 8) {
                                    Text(approval.detail)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .lineLimit(1)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                                    if approval.source == "codex" {
                                        Button("In Codex") {
                                            Task { await module.deferApprovalToClient(id: approval.id) }
                                        }
                                        .buttonStyle(NotchPillButtonStyle())
                                    }

                                    Button("Deny") {
                                        Task { await module.respondToApproval(id: approval.id, allow: false) }
                                    }
                                    .buttonStyle(NotchPillButtonStyle())

                                    Button("Allow") {
                                        Task { await module.respondToApproval(id: approval.id, allow: true) }
                                    }
                                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.mint, isProminent: true))
                                }
                            }
                        }
                    } else {
                        Spacer()
                        HStack {
                            Spacer()
                            VStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 22))
                                    .foregroundStyle(NotchTheme.purple.opacity(0.7))
                                Text("Waiting for Antigravity, Claude Code, or Codex")
                                    .font(.system(size: 12))
                                    .foregroundStyle(NotchTheme.textSecondary)
                            }
                            Spacer()
                        }
                        Spacer()
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.6)
                }
            }
            .frame(minHeight: 205)
        }
        .onAppear {
            antigravityHooksInstalled = HookConfigInstaller.isAntigravityInstalled(hooksURL: hooksURL)
        }
    }
}

private struct AgentSettingsSectionView: View {
    @Bindable var module: AgentActivityModule
    @State private var antigravityInstalled = false
    @State private var claudeInstalled = false
    @State private var codexInstalled = false
    @State private var statusMessage: String?

    private var antigravityHooksURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config/hooks.json")
    }

    private var claudeSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    private var codexConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml")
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
            NotchCardHeader("Agent Hooks (Antigravity, Claude Code & Codex)", icon: "sparkles", tint: NotchTheme.purple)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Google Antigravity (~/.gemini/config/hooks.json)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(NotchTheme.textPrimary)
                    Text("Live steps, turn notifications & Allow/Deny approvals in the notch")
                        .font(.system(size: 10.5))
                        .foregroundStyle(NotchTheme.textSecondary)
                }
                Spacer()
                Button(antigravityInstalled ? "Uninstall" : "Install") {
                    do {
                        if antigravityInstalled {
                            try HookConfigInstaller.uninstallAntigravityHooks(hooksURL: antigravityHooksURL)
                        } else {
                            guard let bin = hookBinaryPath else {
                                statusMessage = "Bundled notchcore-hook helper not found in app bundle."
                                return
                            }
                            try HookConfigInstaller.installAntigravityHooks(hooksURL: antigravityHooksURL, hookBinaryPath: bin)
                        }
                        statusMessage = nil
                        refresh()
                    } catch {
                        statusMessage = error.localizedDescription
                    }
                }
                .buttonStyle(NotchPillButtonStyle(tint: antigravityInstalled ? nil : NotchTheme.mint, isProminent: !antigravityInstalled))
            }

            HStack(spacing: 8) {
                Text("Antigravity Approval Gate")
                    .font(.system(size: 11.5))
                    .foregroundStyle(NotchTheme.textSecondary)
                Spacer()
                ForEach(AntigravityApprovalPolicy.allCases) { policy in
                    let active = module.antigravityApprovalPolicy == policy
                    Button(policy.label) {
                        module.antigravityApprovalPolicy = policy
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: active ? NotchTheme.purple : nil, isProminent: active))
                }
            }

            Divider().overlay(Color.white.opacity(0.08))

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
                            guard let bin = hookBinaryPath else {
                                statusMessage = "Bundled notchcore-hook helper not found in app bundle."
                                return
                            }
                            try HookConfigInstaller.installClaudeHooks(settingsURL: claudeSettingsURL, hookBinaryPath: bin)
                        }
                        statusMessage = nil
                        refresh()
                    } catch {
                        statusMessage = error.localizedDescription
                    }
                }
                .buttonStyle(NotchPillButtonStyle(tint: claudeInstalled ? nil : NotchTheme.purple, isProminent: !claudeInstalled))
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Codex CLI (~/.codex/hooks.json & config.toml)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(NotchTheme.textPrimary)
                    Text("Notify in notch on approvals (approve in terminal), or pick Risky/All for Allow/Deny")
                        .font(.system(size: 10.5))
                        .foregroundStyle(NotchTheme.textSecondary)
                }
                Spacer()
                Button(codexInstalled ? "Uninstall" : "Install") {
                    do {
                        if codexInstalled {
                            try HookConfigInstaller.uninstallCodexHooks(configURL: codexConfigURL)
                        } else {
                            guard let bin = hookBinaryPath else {
                                statusMessage = "Bundled notchcore-hook helper not found in app bundle."
                                return
                            }
                            try HookConfigInstaller.installCodexHooks(configURL: codexConfigURL, hookBinaryPath: bin)
                        }
                        statusMessage = nil
                        refresh()
                    } catch {
                        statusMessage = error.localizedDescription
                    }
                }
                .buttonStyle(NotchPillButtonStyle(tint: codexInstalled ? nil : NotchTheme.purple, isProminent: !codexInstalled))
            }

            HStack(spacing: 8) {
                Text("Codex Approval Gate")
                    .font(.system(size: 11.5))
                    .foregroundStyle(NotchTheme.textSecondary)
                Spacer()
                ForEach(CodexApprovalPolicy.allCases) { policy in
                    let active = module.codexApprovalPolicy == policy
                    Button(policy.label) {
                        module.codexApprovalPolicy = policy
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: active ? NotchTheme.purple : nil, isProminent: active))
                }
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
        antigravityInstalled = HookConfigInstaller.isAntigravityInstalled(hooksURL: antigravityHooksURL)
        claudeInstalled = HookConfigInstaller.isClaudeInstalled(settingsURL: claudeSettingsURL)
        codexInstalled = HookConfigInstaller.isCodexInstalled(configURL: codexConfigURL)
    }
}
