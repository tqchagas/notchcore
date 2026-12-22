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
public final class AgentActivityModule: LiveActivityProvider, PeekContentProvider, InteractiveOverlayProvider, ToastProvider, HomeCardProvider, NotchTabSectionProvider, SettingsSectionProvider, TabAttentionProvider {
    public let id = "agent-activity"
    public let displayName = "Agent Activity"
    public let iconSystemName = "cpu"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 5
    public let cardSize: HomeCardSize = .wide
    public let targetTab: SharedTabHost = .ai
    public let defaultSectionOrder = 5
    public let settingsOrder = 20

    public private(set) var sessions: [AgentSession] = []
    public var selectedSessionID: String?
    public private(set) var recentEntries: [AgentTurnEntry] = []
    public private(set) var activeTool: String?
    public private(set) var activeToolIcon: String = "sparkle"
    public private(set) var activeSourceName: String = "Antigravity"
    public private(set) var activeElapsedSeconds: Int = 0
    public private(set) var latestTurnCostUSD: Double = 0
    public private(set) var pendingApprovals: [PendingAgentApproval] = []
    public var pendingApproval: PendingAgentApproval? { pendingApprovals.first }

    private static let agyApprovalPolicyKey = "notchcore.agents.agyApprovalPolicyV2"

    public var antigravityApprovalPolicy: AntigravityApprovalPolicy = .monitorOnly {
        didSet {
            userDefaults.set(antigravityApprovalPolicy.rawValue, forKey: Self.agyApprovalPolicyKey)
        }
    }

    public let attentionTabID = "ai"

    public var hasAttentionNeeded: Bool {
        pendingApproval != nil || sessions.contains(where: { $0.status == .waitingApproval || $0.status == .waitingForUser })
    }

    private let ipcBroker: LocalIPCBroker
    private let userDefaults: UserDefaults
    private let pricingCatalog = ModelPricingCatalog.default
    @ObservationIgnored private nonisolated(unsafe) var listenTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var activeTickerTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var seedTask: Task<Void, Never>?
    @ObservationIgnored private var activeRunStartedAt: Date?
    @ObservationIgnored private var lastActivityHeartbeat: Date?
    @ObservationIgnored private var activeStalenessTimeoutSeconds: TimeInterval = 35
    @ObservationIgnored private var lastTurnFinishedToastAt: [String: Date] = [:]

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>

    @ObservationIgnored private var overlayContinuation: AsyncStream<OverlayRequest?>.Continuation?
    @ObservationIgnored public let overlayStream: AsyncStream<OverlayRequest?>

    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init(ipcBroker: LocalIPCBroker, userDefaults: UserDefaults = .standard) {
        self.ipcBroker = ipcBroker
        self.userDefaults = userDefaults
        if let raw = userDefaults.string(forKey: Self.agyApprovalPolicyKey),
           let policy = AntigravityApprovalPolicy(rawValue: raw) {
            self.antigravityApprovalPolicy = policy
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
        } else if env.mode == .request, let cid = env.correlationId {
            // Claude Code PermissionRequest / AskUserQuestion
            let approval = PendingAgentApproval(
                id: cid,
                source: env.source,
                event: env.event,
                toolName: toolName,
                detail: detail,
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
                toastContinuation?.yield(NotchToast(
                    title: "\(Self.providerLabel(env.source)) · \(projectName)",
                    subtitle: isError ? "Stopped with error — check session" : "Turn finished — waiting for your input",
                    iconSystemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                    accentColorName: isError ? "orange" : "green",
                    targetTabID: "ai",
                    duration: 4.0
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

    public func markSessionRead(_ sessionID: String) {
        if let idx = sessions.firstIndex(where: { $0.id == sessionID }),
           sessions[idx].status == .waitingForUser {
            sessions[idx].status = .finished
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
        activeSourceName = Self.providerLabel(source)
        activeTool = title
        activeToolIcon = icon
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
        case "run_command", "bash", "shell":
            let cmd = compactDetail.split(separator: " ").prefix(2).joined(separator: " ")
            return (cmd.isEmpty ? "Running command" : "Run: \(cmd)", "Run", "terminal.fill")
        case "edit_file", "write_file", "replace_file_content":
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
                title: "\(Self.providerLabel(approval.source)) · \(friendly.shortTool)",
                subtitle: "Allow?",
                iconSystemName: "exclamationmark.shield.fill",
                accentColorName: "orange",
                priority: .criticalApproval,
                isAnimated: true
            ))
        } else if let tool = activeTool {
            let elapsedStr = Self.formatElapsed(activeElapsedSeconds)
            items.append(LiveActivityItem(
                id: "agent-active",
                moduleID: id,
                title: tool,
                subtitle: elapsedStr,
                iconSystemName: activeToolIcon,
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
                Task { await self?.respondToApproval(id: approval.id, allow: allow, answerText: answer) }
            })
        }
        overlayContinuation?.yield(request)
    }

    public func makePeekView(for activityID: String) -> AnyView? {
        AnyView(
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(NotchTheme.purple)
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
        switch source.lowercased() {
        case "antigravity": return "sparkle"
        case "claude": return "sparkles"
        case "codex": return "terminal.fill"
        default: return "cpu"
        }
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

private struct AgentApprovalOverlayView: View {
    let approval: PendingAgentApproval
    let onRespond: (Bool, String?) -> Void
    @State private var answerText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: AgentActivityModule.providerIcon(approval.source))
                    .foregroundStyle(NotchTheme.amber)
                Text("\(AgentActivityModule.providerLabel(approval.source)) · \(approval.toolName)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                NotchMicroBadge("Approval", tint: NotchTheme.amber)
            }

            Text(approval.detail)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            if approval.isQuestion {
                HStack(spacing: 8) {
                    TextField("Type your answer...", text: $answerText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("Send") {
                        onRespond(true, answerText)
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.mint, isProminent: true))
                }
            } else {
                HStack(spacing: 8) {
                    Spacer()
                    Button("Deny") {
                        onRespond(false, nil)
                    }
                    .buttonStyle(NotchPillButtonStyle())
                    Button("Allow") {
                        onRespond(true, nil)
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.mint, isProminent: true))
                }
            }
        }
        .padding(11)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
        }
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
                            HStack(spacing: 8) {
                                Text(approval.detail)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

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
                    Text("Live steps & Allow/Deny approvals (approve once via /hooks in Codex)")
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
