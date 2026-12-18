import Charts
import Foundation
import NotchCoreKit
import SwiftUI

@MainActor
@Observable
public final class AIUsageModule: LiveActivityProvider, ToastProvider, HomeCardProvider, NotchTabSectionProvider, SettingsSectionProvider {
    public let id = "ai-usage"
    public let displayName = "AI Usage Tracker"
    public let iconSystemName = "chart.bar.xaxis"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 15
    public let cardSize: HomeCardSize = .compact
    public let targetTab: SharedTabHost = .ai
    public let defaultSectionOrder = 10
    public let settingsOrder = 15

    public private(set) var snapshots: [AIProviderSnapshot] = []
    public private(set) var dailySeries: [DailyTokenPoint] = []
    public var warningThresholdRatio: Double = 0.80

    private let settings: SettingsStore
    private let keychain: KeychainStore
    private let providers: [String: any AIUsageProvider]
    private var pollTask: Task<Void, Never>?

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>
    @ObservationIgnored private var alertedProviders: Set<String> = []

    public init(settings: SettingsStore, keychain: KeychainStore) {
        self.settings = settings
        self.keychain = keychain
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
        let home = FileManager.default.homeDirectoryForCurrentUser
        let claude = LocalJSONLUsageProvider(
            providerID: "claude",
            displayName: "Claude Code",
            iconSystemName: "sparkles",
            rootDirectory: home.appendingPathComponent(".claude/projects")
        )
        let codex = CodexUsageProvider(
            sessionsDir: home.appendingPathComponent(".codex/sessions"),
            authFileURL: home.appendingPathComponent(".codex/auth.json")
        )
        let cursor = CursorUsageProvider(keychain: keychain)
        let copilot = CopilotUsageProvider(keychain: keychain)

        self.providers = [
            "claude": claude,
            "codex": codex,
            "cursor": cursor,
            "copilot": copilot
        ]
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        await refreshNow()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(45))
                guard !Task.isCancelled else { break }
                await self?.refreshNow()
            }
        }
    }

    public func stop() async {
        pollTask?.cancel()
        pollTask = nil
        state = .stopped
        activitiesContinuation?.yield([])
    }

    public func refreshNow() async {
        let now = Date()
        var ordered: [AIProviderSnapshot] = []
        for id in settings.aiProviderOrder where !settings.hiddenAIProviders.contains(id) {
            if let provider = providers[id] {
                ordered.append(await provider.refresh(now: now))
            }
        }
        snapshots = ordered

        if let claude = providers["claude"] {
            dailySeries = claude.recentDailySeries(now: now)
        }

        let alerts: [LiveActivityItem] = snapshots.compactMap { snap in
            guard snap.windowUsedRatio >= warningThresholdRatio else {
                alertedProviders.remove(snap.id)
                return nil
            }
            let pct = Int(round(snap.windowUsedRatio * 100))
            if !alertedProviders.contains(snap.id) {
                alertedProviders.insert(snap.id)
                toastContinuation?.yield(NotchToast(
                    title: "\(snap.displayName) — \(pct)% used",
                    subtitle: "\(snap.windowLabel) almost reached — tap to view",
                    iconSystemName: "gauge.with.dots.needle.67percent",
                    accentColorName: pct >= 95 ? "red" : "orange",
                    targetTabID: "ai",
                    duration: 4.0
                ))
            }
            return LiveActivityItem(
                id: "ai-limit-\(snap.id)",
                moduleID: id,
                title: "\(snap.displayName) \(pct)%",
                subtitle: snap.resetCountdownText,
                iconSystemName: "exclamationmark.triangle.fill",
                accentColorName: pct >= 95 ? "red" : "orange",
                priority: .alert
            )
        }
        activitiesContinuation?.yield(alerts)
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(AIUsageHomeCardView(module: self))
    }

    public func makeSectionView() -> AnyView {
        AnyView(AIUsageSectionView(module: self))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(AIUsageSettingsView(settings: settings, keychain: keychain, onReload: { [weak self] in
            Task { await self?.refreshNow() }
        }))
    }
}

private struct AIUsageHomeCardView: View {
    let module: AIUsageModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("AI Usage", systemImage: "chart.bar.xaxis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                let totalCost = module.snapshots.reduce(0) { $0 + $1.costTodayUSD }
                if totalCost > 0 {
                    Text(String(format: "$%.2f", totalCost))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.green)
                }
            }

            ForEach(module.snapshots.prefix(3)) { snap in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(snap.displayName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                        if let badge = snap.planBadge {
                            Text(badge)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.12), in: Capsule())
                        }
                        Spacer()
                        Text("\(Int(round(snap.windowUsedRatio * 100)))%")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.white.opacity(0.85))
                        if let reset = snap.resetCountdownText {
                            Text("· \(reset)")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    ProgressView(value: snap.windowUsedRatio)
                        .tint(snap.windowUsedRatio >= 0.8 ? .orange : .accentColor)

                    if let secRatio = snap.secondaryWindowUsedRatio {
                        HStack {
                            Text(snap.secondaryWindowLabel ?? "7d")
                                .font(.system(size: 9))
                                .foregroundStyle(.white.opacity(0.55))
                            ProgressView(value: secRatio)
                                .tint(secRatio >= 0.8 ? .orange : .purple)
                            Text("\(Int(round(secRatio * 100)))%")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                }
            }
        }
    }
}

private struct AIUsageSectionView: View {
    let module: AIUsageModule

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("AI Usage & Rate Limits")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button("Refresh") {
                    Task { await module.refreshNow() }
                }
                .controlSize(.small)
            }

            if !module.dailySeries.isEmpty {
                Chart(module.dailySeries) { point in
                    BarMark(
                        x: .value("Day", point.date, unit: .day),
                        y: .value("Tokens", point.tokens)
                    )
                    .foregroundStyle(Color.accentColor.gradient)
                }
                .frame(height: 110)
            }

            ForEach(module.snapshots) { snap in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(snap.displayName, systemImage: snap.iconSystemName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                        if let badge = snap.planBadge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        Spacer()
                        if snap.costTodayUSD > 0 {
                            Text(String(format: "$%.3f today", snap.costTodayUSD))
                                .font(.caption.monospaced())
                                .foregroundStyle(.green)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(snap.windowLabel)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.7))
                            Spacer()
                            Text("\(Int(round(snap.windowUsedRatio * 100)))%")
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(.white)
                            if let reset = snap.resetCountdownText {
                                Text("• reset \(reset)")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                        ProgressView(value: snap.windowUsedRatio)
                            .tint(snap.windowUsedRatio >= 0.8 ? .orange : .accentColor)
                    }

                    if let secRatio = snap.secondaryWindowUsedRatio {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(snap.secondaryWindowLabel ?? "7d window")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.7))
                                Spacer()
                                Text("\(Int(round(secRatio * 100)))%")
                                    .font(.caption2.monospaced().weight(.semibold))
                                    .foregroundStyle(.white)
                                if let reset = snap.secondaryResetCountdownText {
                                    Text("• reset \(reset)")
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                            }
                            ProgressView(value: secRatio)
                                .tint(secRatio >= 0.8 ? .orange : .purple)
                        }
                    }

                    if let note = snap.statusNote {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .padding(8)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

private struct AIUsageSettingsView: View {
    @Bindable var settings: SettingsStore
    let keychain: KeychainStore
    let onReload: () -> Void

    @State private var cursorToken = ""
    @State private var copilotToken = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("AI Usage Providers")
                .font(.headline)
                .foregroundStyle(.white)

            ForEach(settings.aiProviderOrder, id: \.self) { pid in
                HStack {
                    Text(pid.capitalized)
                        .font(.callout)
                        .foregroundStyle(.white)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { !settings.hiddenAIProviders.contains(pid) },
                        set: { visible in
                            if visible {
                                settings.hiddenAIProviders.remove(pid)
                            } else {
                                settings.hiddenAIProviders.insert(pid)
                            }
                            onReload()
                        }
                    ))
                    .labelsHidden()
                }
            }

            HStack {
                SecureField("Cursor Token (optional)", text: $cursorToken)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    try? keychain.setString(cursorToken, account: "ai.cursor.token")
                    onReload()
                }
                .controlSize(.small)
            }

            HStack {
                SecureField("GitHub Copilot Token (optional)", text: $copilotToken)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    try? keychain.setString(copilotToken, account: "ai.copilot.token")
                    onReload()
                }
                .controlSize(.small)
            }
        }
    }
}
