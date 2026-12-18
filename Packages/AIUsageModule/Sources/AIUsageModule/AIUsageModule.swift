import AppKit
import Charts
import Foundation
import NotchCoreKit
import SwiftUI

@MainActor
@Observable
public final class AIUsageModule: LiveActivityProvider, ToastProvider, HomeCardProvider, NotchTabSectionProvider, SettingsSectionProvider, HeaderQuotaBadgeProvider {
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
    /// 3-zone smart thresholds:
    /// - 0..69%: calm (hidden on collapsed pill unless `pinTopProviderOnPill` is true)
    /// - 70..84%: transient amber toast only (no pill clutter)
    /// - 85..94% & >=95%: toast + persistent badge on collapsed pill until reset
    public var alertTiers: [Double] = [0.70, 0.85, 0.95]
    public var persistentPillThreshold: Double = 0.85
    public var pinTopProviderOnPill: Bool = false {
        didSet {
            UserDefaults.standard.set(pinTopProviderOnPill, forKey: "notchcore.ai.pinTopProviderOnPill")
            recomputePillActivities()
        }
    }
    public var playAlertSound: Bool = true
    public let geminiBrowserAuth: GeminiBrowserAuthManager

    private let settings: SettingsStore
    private let keychain: KeychainStore
    private let providers: [String: any AIUsageProvider]
    private var pollTask: Task<Void, Never>?

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>
    @ObservationIgnored private var lastAlertedTierByKey: [String: Double] = [:]

    public init(settings: SettingsStore, keychain: KeychainStore) {
        self.settings = settings
        self.keychain = keychain
        self.geminiBrowserAuth = GeminiBrowserAuthManager(keychain: keychain)
        self.pinTopProviderOnPill = UserDefaults.standard.bool(forKey: "notchcore.ai.pinTopProviderOnPill")
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
        let home = FileManager.default.homeDirectoryForCurrentUser
        let antigravity = AntigravityUsageProvider()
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
        let gemini = GeminiUsageProvider(keychain: keychain, browserAuth: geminiBrowserAuth)
        let cursor = CursorUsageProvider(keychain: keychain)
        let copilot = CopilotUsageProvider(keychain: keychain)

        self.providers = [
            "antigravity": antigravity,
            "claude": claude,
            "codex": codex,
            "gemini": gemini,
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

        recomputePillActivities()
    }

    private func recomputePillActivities() {
        var alerts: [LiveActivityItem] = []
        let minTier = alertTiers.min() ?? 0.70

        for snap in snapshots {
            evaluateWindowAlert(
                key: "\(snap.id)-primary",
                providerName: snap.displayName,
                windowLabel: snap.windowLabel,
                ratio: snap.windowUsedRatio,
                resetText: snap.resetCountdownText,
                minTier: minTier,
                alerts: &alerts
            )
            if let secRatio = snap.secondaryWindowUsedRatio {
                evaluateWindowAlert(
                    key: "\(snap.id)-secondary",
                    providerName: snap.displayName,
                    windowLabel: snap.secondaryWindowLabel ?? "7d window",
                    ratio: secRatio,
                    resetText: snap.secondaryResetCountdownText,
                    minTier: minTier,
                    alerts: &alerts
                )
            }
        }

        // Optional: keep top active AI meter pinned on the collapsed pill even in green zone (0–69%)
        if alerts.isEmpty && pinTopProviderOnPill,
           let top = snapshots.max(by: { $0.windowUsedRatio < $1.windowUsedRatio }) {
            let pct = Int(round(top.windowUsedRatio * 100))
            alerts.append(LiveActivityItem(
                id: "ai-pinned-\(top.id)",
                moduleID: id,
                title: "\(top.displayName) \(pct)%",
                subtitle: top.resetCountdownText,
                iconSystemName: "sparkles",
                accentColorName: pct >= 70 ? "orange" : "purple",
                priority: .media
            ))
        }

        activitiesContinuation?.yield(alerts)
    }

    public func triggerTestLimitAlert() {
        let sample = snapshots.first
        let name = sample?.displayName ?? "Codex"
        let pct = max(82, Int(round((sample?.windowUsedRatio ?? 0.82) * 100)))
        if playAlertSound {
            NSSound(named: "Glass")?.play()
        }
        toastContinuation?.yield(NotchToast(
            title: "\(name) — \(pct)% used",
            subtitle: "Limit threshold reached — tap to view",
            iconSystemName: "gauge.with.dots.needle.67percent",
            accentColorName: pct >= 95 ? "red" : "orange",
            targetTabID: "ai",
            duration: 4.5
        ))
    }

    private func evaluateWindowAlert(
        key: String,
        providerName: String,
        windowLabel: String,
        ratio: Double,
        resetText: String?,
        minTier: Double,
        alerts: inout [LiveActivityItem]
    ) {
        guard ratio >= minTier else {
            // If window was previously alerted (>=70%) and dropped back below 20%, announce quota reset!
            if let prev = lastAlertedTierByKey[key], prev >= minTier, ratio < 0.20 {
                lastAlertedTierByKey.removeValue(forKey: key)
                toastContinuation?.yield(NotchToast(
                    title: "\(providerName) quota reset",
                    subtitle: "\(windowLabel) is fresh again — ready to go",
                    iconSystemName: "checkmark.seal.fill",
                    accentColorName: "green",
                    targetTabID: "ai",
                    duration: 3.5
                ))
            } else if ratio < minTier - 0.05 {
                lastAlertedTierByKey.removeValue(forKey: key)
            }
            return
        }
        let highestCrossed = alertTiers.filter { ratio >= $0 }.max() ?? minTier
        let pct = Int(round(ratio * 100))

        if (lastAlertedTierByKey[key] ?? 0) < highestCrossed {
            lastAlertedTierByKey[key] = highestCrossed
            if playAlertSound {
                NSSound(named: pct >= 95 ? "Basso" : "Glass")?.play()
            }
            let resetPart = resetText.map { " · resets in \($0)" } ?? ""
            toastContinuation?.yield(NotchToast(
                title: "\(providerName) — \(pct)% used",
                subtitle: "\(windowLabel)\(resetPart) — tap to view",
                iconSystemName: "gauge.with.dots.needle.67percent",
                accentColorName: pct >= 95 ? "red" : "orange",
                targetTabID: "ai",
                duration: 4.5
            ))
        }

        // Zone 2 (70–84%): toast only; Zone 3 (>=85%): persistent badge on collapsed pill until reset!
        if ratio >= persistentPillThreshold {
            alerts.append(LiveActivityItem(
                id: "ai-limit-\(key)",
                moduleID: id,
                title: "\(providerName) \(pct)%",
                subtitle: resetText,
                iconSystemName: "exclamationmark.triangle.fill",
                accentColorName: pct >= 95 ? "red" : "orange",
                priority: .alert
            ))
        }
    }

    /// Compact 5h/7d header pills (e.g. `5h 55%`, `7d 81%`) for the Agents tab header.
    public func currentHeaderQuotaBadges() -> [HeaderQuotaBadge] {
        guard let top = snapshots.first(where: { $0.id == "antigravity" && ($0.windowUsedRatio > 0 || $0.secondaryWindowUsedRatio != nil) })
            ?? snapshots.first(where: { $0.windowUsedRatio > 0 || $0.secondaryWindowUsedRatio != nil })
            ?? snapshots.first else {
            return []
        }
        var pills: [HeaderQuotaBadge] = [
            HeaderQuotaBadge(
                id: "\(top.id)-5h",
                label: "5h",
                percent: Int(round(top.windowUsedRatio * 100)),
                ratio: top.windowUsedRatio
            )
        ]
        if let sec = top.secondaryWindowUsedRatio {
            pills.append(HeaderQuotaBadge(
                id: "\(top.id)-7d",
                label: "7d",
                percent: Int(round(sec * 100)),
                ratio: sec
            ))
        }
        return pills
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(AIUsageHomeCardView(module: self))
    }

    public func makeSectionView() -> AnyView {
        AnyView(AIUsageSectionView(module: self))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(AIUsageSettingsView(module: self, settings: settings, keychain: keychain, onReload: { [weak self] in
            Task { await self?.refreshNow() }
        }))
    }
}

private struct AIUsageHomeCardView: View {
    let module: AIUsageModule

    private func meterColor(for ratio: Double) -> Color {
        if ratio >= 0.90 { return NotchTheme.red }
        if ratio >= 0.70 { return NotchTheme.amber }
        return NotchTheme.blue
    }

    private static func formatCompactTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.0fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            let totalCost = module.snapshots.reduce(0) { $0 + $1.costTodayUSD }
            NotchCardHeader("AI Limits", icon: "sparkles", tint: NotchTheme.purple) {
                if totalCost > 0 {
                    NotchMicroBadge(String(format: "$%.2f", totalCost), tint: NotchTheme.green)
                }
            }

            ForEach(module.snapshots.prefix(3)) { snap in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(snap.displayName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let badge = snap.planBadge {
                            NotchMicroBadge(badge)
                        }
                        Spacer(minLength: 4)
                        Text("\(Int(round(snap.windowUsedRatio * 100)))%")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(meterColor(for: snap.windowUsedRatio))
                        if let reset = snap.resetCountdownText {
                            Text(reset)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(NotchTheme.textTertiary)
                        }
                    }
                    NotchCapsuleBar(value: snap.windowUsedRatio, tint: meterColor(for: snap.windowUsedRatio), height: 4.5)

                    if let secRatio = snap.secondaryWindowUsedRatio {
                        HStack(spacing: 6) {
                            Text(snap.secondaryWindowLabel ?? "7d")
                                .font(.system(size: 9.5))
                                .foregroundStyle(NotchTheme.textSecondary)
                            NotchCapsuleBar(value: secRatio, tint: secRatio >= 0.85 ? NotchTheme.amber : NotchTheme.purple, height: 3.5)
                            Text("\(Int(round(secRatio * 100)))%")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(NotchTheme.textSecondary)
                        }
                    }
                }
            }
        }
    }
}

private struct AIUsageSectionView: View {
    let module: AIUsageModule

    private func meterColor(for ratio: Double) -> Color {
        if ratio >= 0.90 { return NotchTheme.red }
        if ratio >= 0.70 { return NotchTheme.amber }
        return NotchTheme.blue
    }

    private static func formatCompactTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.0fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotchCardHeader("AI Usage & Rate Limits", icon: "sparkles", tint: NotchTheme.purple) {
                Button {
                    Task { await module.refreshNow() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(NotchPillButtonStyle())
            }

            if !module.dailySeries.isEmpty {
                Chart(module.dailySeries) { point in
                    BarMark(
                        x: .value("Day", point.date, unit: .day),
                        y: .value("Tokens", point.tokens)
                    )
                    .foregroundStyle(NotchTheme.purple.gradient)
                    .cornerRadius(4)
                }
                .frame(height: 100)
            }

            ForEach(module.snapshots) { snap in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: snap.iconSystemName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(NotchTheme.purple)
                        Text(snap.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                        if let badge = snap.planBadge {
                            NotchMicroBadge(badge)
                        }
                        Spacer()
                        if snap.costTodayUSD > 0 {
                            NotchMicroBadge(String(format: "$%.3f today", snap.costTodayUSD), tint: NotchTheme.green)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(snap.windowLabel)
                                .font(.system(size: 10.5))
                                .foregroundStyle(NotchTheme.textSecondary)
                            Spacer()
                            Text("\(Int(round(snap.windowUsedRatio * 100)))%")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(meterColor(for: snap.windowUsedRatio))
                            if let reset = snap.resetCountdownText {
                                Text("• reset \(reset)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(NotchTheme.textTertiary)
                            }
                        }
                        NotchCapsuleBar(value: snap.windowUsedRatio, tint: meterColor(for: snap.windowUsedRatio), height: 5.5)
                    }

                    if let secRatio = snap.secondaryWindowUsedRatio {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(snap.secondaryWindowLabel ?? "7d window")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(NotchTheme.textSecondary)
                                Spacer()
                                Text("\(Int(round(secRatio * 100)))%")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(secRatio >= 0.85 ? NotchTheme.amber : NotchTheme.purple)
                                if let reset = snap.secondaryResetCountdownText {
                                    Text("• reset \(reset)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(NotchTheme.textTertiary)
                                }
                            }
                            NotchCapsuleBar(value: secRatio, tint: secRatio >= 0.85 ? NotchTheme.amber : NotchTheme.purple, height: 5)
                        }
                    }

                    ForEach(snap.extraBuckets.filter { !$0.isDisabled }) { bucket in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(bucket.label)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(NotchTheme.textSecondary)
                                Spacer()
                                Text("\(Int(round(bucket.usedRatio * 100)))%")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(meterColor(for: bucket.usedRatio))
                                if let reset = bucket.resetCountdownText {
                                    Text("• reset \(reset)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(NotchTheme.textTertiary)
                                }
                            }
                            NotchCapsuleBar(value: bucket.usedRatio, tint: meterColor(for: bucket.usedRatio), height: 4.5)
                        }
                    }

                    HStack(spacing: 8) {
                        if let note = snap.statusNote {
                            Text(note)
                                .font(.system(size: 10.5))
                                .foregroundStyle(NotchTheme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if snap.tokensToday > 0 {
                            NotchMicroBadge("\(Self.formatCompactTokens(snap.tokensToday)) tok today", tint: NotchTheme.cyan)
                        }
                    }
                }
                .padding(10)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5)
                }
            }
        }
    }
}

private struct AIUsageSettingsView: View {
    @Bindable var module: AIUsageModule
    @Bindable var settings: SettingsStore
    let keychain: KeychainStore
    let onReload: () -> Void

    @State private var geminiOAuthClientID = UserDefaults.standard.string(forKey: "notchcore.gemini.oauthClientID") ?? ""
    @State private var geminiToken = ""
    @State private var cursorToken = ""
    @State private var copilotToken = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AI Usage & Limit Alerts (70% / 85% / 95%)")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button("Test Alert") {
                    module.triggerTestLimitAlert()
                }
                .controlSize(.small)
            }

            Toggle("Play chime when crossing AI limit tier", isOn: $module.playAlertSound)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.9))

            Toggle("Always show top AI meter on collapsed pill (even < 85%)", isOn: $module.pinTopProviderOnPill)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.9))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Google Gemini (Default Browser Auth)", systemImage: "sparkle")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("Open Usage") {
                        module.geminiBrowserAuth.openUsageInDefaultBrowser()
                    }
                    .controlSize(.small)
                    Button("Get API Key") {
                        module.geminiBrowserAuth.openAIStudioInDefaultBrowser()
                    }
                    .controlSize(.small)
                    if module.geminiBrowserAuth.hasStoredCredentials {
                        Button("Disconnect") {
                            module.geminiBrowserAuth.disconnect()
                            onReload()
                        }
                        .controlSize(.small)
                    }
                }

                HStack {
                    TextField("Google OAuth Client ID (for browser PKCE)", text: $geminiOAuthClientID)
                        .textFieldStyle(.roundedBorder)
                    Button(module.geminiBrowserAuth.isAuthorizing ? "Waiting…" : "Authorize in Browser") {
                        UserDefaults.standard.set(geminiOAuthClientID, forKey: "notchcore.gemini.oauthClientID")
                        Task {
                            let ok = await module.geminiBrowserAuth.authorizeInDefaultBrowser(clientID: geminiOAuthClientID)
                            if ok { onReload() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(module.geminiBrowserAuth.isAuthorizing || geminiOAuthClientID.isEmpty)
                }

                if let msg = module.geminiBrowserAuth.authStatusMessage {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(8)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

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
                SecureField("Google Gemini API Key (AIza...) or Browser Cookie", text: $geminiToken)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    try? module.geminiBrowserAuth.saveManualCredential(geminiToken)
                    geminiToken = ""
                    onReload()
                }
                .controlSize(.small)
            }

            HStack {
                SecureField("Cursor Token (optional)", text: $cursorToken)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    try? keychain.setString(cursorToken, account: "ai.cursor.token")
                    cursorToken = ""
                    onReload()
                }
                .controlSize(.small)
            }

            HStack {
                SecureField("GitHub Copilot Token (optional)", text: $copilotToken)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    try? keychain.setString(copilotToken, account: "ai.copilot.token")
                    copilotToken = ""
                    onReload()
                }
                .controlSize(.small)
            }
        }
    }
}
