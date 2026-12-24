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

    public let defaultCardOrder = 5
    public let cardSize: HomeCardSize = .wide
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
    public var playAlertSound: Bool = true {
        didSet {
            UserDefaults.standard.set(playAlertSound, forKey: "notchcore.ai.playAlertSound")
        }
    }

    private let settings: SettingsStore
    private let providers: [String: any AIUsageProvider]
    @ObservationIgnored private nonisolated(unsafe) var pollTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightRefresh: Task<Void, Never>?

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>
    @ObservationIgnored private var lastAlertedTierByKey: [String: Double] = [:]

    public init(settings: SettingsStore) {
        self.settings = settings
        self.pinTopProviderOnPill = UserDefaults.standard.bool(forKey: "notchcore.ai.pinTopProviderOnPill")
        if UserDefaults.standard.object(forKey: "notchcore.ai.playAlertSound") != nil {
            self.playAlertSound = UserDefaults.standard.bool(forKey: "notchcore.ai.playAlertSound")
        }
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

        self.providers = [
            "antigravity": antigravity,
            "claude": claude,
            "codex": codex
        ]
    }

    deinit {
        pollTask?.cancel()
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        pollTask = Task { [weak self] in
            await self?.refreshNow()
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
        inFlightRefresh?.cancel()
        inFlightRefresh = nil
        state = .stopped
        activitiesContinuation?.yield([])
    }

    public func refreshNow() async {
        if let existing = inFlightRefresh {
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let now = Date()
            let activeIDs = self.settings.aiProviderOrder.filter { !self.settings.hiddenAIProviders.contains($0) }
            let refreshTasks: [(String, Task<AIProviderSnapshot?, Never>)] = activeIDs.map { id in
                (id, Task { @MainActor [weak self] in
                    guard let provider = self?.providers[id] else { return nil }
                    return await provider.refresh(now: now)
                })
            }

            var ordered: [AIProviderSnapshot] = []
            for (_, t) in refreshTasks {
                if let snap = await t.value {
                    ordered.append(snap)
                }
            }
            guard !Task.isCancelled else { return }
            self.snapshots = ordered

            // Aggregate 7-day token series across all visible providers.
            var byDay: [Date: (tokens: Int, cost: Double)] = [:]
            for id in activeIDs {
                guard let provider = self.providers[id] else { continue }
                for point in provider.recentDailySeries(now: now) {
                    var cur = byDay[point.date] ?? (0, 0)
                    cur.tokens += point.tokens
                    cur.cost += point.costUSD
                    byDay[point.date] = cur
                }
            }
            self.dailySeries = byDay.keys.sorted().map { day in
                let b = byDay[day]!
                return DailyTokenPoint(date: day, tokens: b.tokens, costUSD: b.cost)
            }

            self.recomputePillActivities()
        }
        inFlightRefresh = task
        await task.value
        inFlightRefresh = nil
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
            for bucket in snap.extraBuckets where !bucket.isDisabled {
                evaluateWindowAlert(
                    key: "\(snap.id)-bucket-\(bucket.id)",
                    providerName: snap.displayName,
                    windowLabel: bucket.label,
                    ratio: bucket.usedRatio,
                    resetText: bucket.resetCountdownText,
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
        AnyView(AIUsageSettingsView(module: self, settings: settings, onReload: { [weak self] in
            Task { await self?.refreshNow() }
        }))
    }
}

private struct AIUsageHomeCardView: View {
    let module: AIUsageModule

    private func meterColor(for ratio: Double) -> Color {
        if ratio >= 0.90 { return NotchTheme.red }
        if ratio >= 0.70 { return NotchTheme.amber }
        return NotchTheme.mint
    }

    private func shortWindowTag(_ label: String, fallback: String) -> String {
        let lower = label.lowercased()
        if lower.contains("5h") { return "5h" }
        if lower.contains("7d") || lower.contains("week") { return "7d" }
        if lower.contains("24h") || lower.contains("1d") { return "24h" }
        return fallback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            NotchCardHeader("AI Limits", icon: "gauge.with.dots.needle.67percent", tint: NotchTheme.purple) {
                Button {
                    Task { await module.refreshNow() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NotchTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Refresh AI limits")
            }

            if module.snapshots.isEmpty {
                Spacer(minLength: 4)
                Text("Checking Antigravity, Codex & Claude limits…")
                    .font(.system(size: 11))
                    .foregroundStyle(NotchTheme.textSecondary)
            } else {
                ForEach(module.snapshots.prefix(3)) { snap in
                    let usedPct = Int(round(snap.windowUsedRatio * 100))
                    let tint = meterColor(for: snap.windowUsedRatio)
                    let primaryTag = shortWindowTag(snap.windowLabel, fallback: "5h")
                    let activeBuckets = snap.extraBuckets.filter { !$0.isDisabled }

                    VStack(alignment: .leading, spacing: 4) {
                        // Provider name + brand icon + plan badge
                        HStack(spacing: 5) {
                            if let brand = AIProviderBrand.from(source: snap.id) {
                                AIProviderBrandIcon(
                                    brand: brand,
                                    size: 12,
                                    color: brand == .antigravity ? nil : (brand == .codex ? .white : brand.brandColor)
                                )
                            }
                            Text(snap.displayName)
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if let badge = snap.planBadge {
                                NotchMicroBadge(badge)
                            }
                            Spacer(minLength: 4)
                        }

                        // Primary window (5h) with explicit reset countdown
                        HStack(spacing: 6) {
                            Text(primaryTag)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.72))
                                .frame(width: 20, alignment: .leading)
                            NotchCapsuleBar(value: snap.windowUsedRatio, tint: tint, height: 5.5)
                            Text("\(usedPct)%")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(tint)
                                .frame(minWidth: 30, alignment: .trailing)
                            Text(snap.resetCountdownText.map { "↻ \($0)" } ?? "fresh")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.white.opacity(snap.resetCountdownText != nil ? 0.72 : 0.38))
                                .lineLimit(1)
                                .frame(minWidth: 50, alignment: .trailing)
                        }

                        // Secondary window (7d / days) with explicit reset countdown
                        if let secRatio = snap.secondaryWindowUsedRatio {
                            let secPct = Int(round(secRatio * 100))
                            let secTint = meterColor(for: secRatio)
                            let secTag = shortWindowTag(snap.secondaryWindowLabel ?? "7d", fallback: "7d")
                            HStack(spacing: 6) {
                                Text(secTag)
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.62))
                                    .frame(width: 20, alignment: .leading)
                                NotchCapsuleBar(value: secRatio, tint: secTint, height: 4.5)
                                Text("\(secPct)%")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(secTint)
                                    .frame(minWidth: 30, alignment: .trailing)
                                Text(snap.secondaryResetCountdownText.map { "↻ \($0)" } ?? "—")
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(snap.secondaryResetCountdownText != nil ? 0.68 : 0.35))
                                    .lineLimit(1)
                                    .frame(minWidth: 50, alignment: .trailing)
                            }
                        } else if !activeBuckets.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(activeBuckets.prefix(2)) { bucket in
                                    let bPct = Int(round(bucket.usedRatio * 100))
                                    let bTint = meterColor(for: bucket.usedRatio)
                                    HStack(spacing: 3.5) {
                                        Text(bucket.label)
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(NotchTheme.textSecondary)
                                            .lineLimit(1)
                                        Text("\(bPct)%")
                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(bTint)
                                        if let reset = bucket.resetCountdownText {
                                            Text("↻\(reset)")
                                                .font(.system(size: 8.5, design: .monospaced))
                                                .foregroundStyle(.white.opacity(0.60))
                                        }
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.06), in: Capsule())
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct AIUsageSectionView: View {
    let module: AIUsageModule
    @State private var showUsageChart: Bool = false

    private func meterColor(for ratio: Double) -> Color {
        if ratio >= 0.90 { return NotchTheme.red }
        if ratio >= 0.70 { return NotchTheme.amber }
        return NotchTheme.mint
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
            NotchCardHeader("AI Rate Limits", icon: "gauge.with.dots.needle.67percent", tint: NotchTheme.purple) {
                HStack(spacing: 6) {
                    if !module.dailySeries.isEmpty {
                        Button {
                            withAnimation(NotchTheme.snappySpring) {
                                showUsageChart.toggle()
                            }
                        } label: {
                            Label("7d Chart", systemImage: "chart.bar.xaxis")
                        }
                        .buttonStyle(NotchPillButtonStyle(tint: showUsageChart ? NotchTheme.purple : nil, isProminent: showUsageChart))
                    }

                    Button {
                        Task { await module.refreshNow() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(NotchPillButtonStyle())
                }
            }

            // HERO LIMITS GRID — side-by-side provider limit cards front and center
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 235), spacing: 10, alignment: .top)],
                spacing: 10
            ) {
                ForEach(module.snapshots) { snap in
                    providerLimitCard(snap)
                }
            }

            if showUsageChart && !module.dailySeries.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("7-Day Token Usage")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NotchTheme.textSecondary)
                    Chart(module.dailySeries) { point in
                        BarMark(
                            x: .value("Day", point.date, unit: .day),
                            y: .value("Tokens", point.tokens)
                        )
                        .foregroundStyle(NotchTheme.purple.gradient)
                        .cornerRadius(4)
                    }
                    .frame(height: 84)
                }
                .padding(10)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func providerLimitCard(_ snap: AIProviderSnapshot) -> some View {
        let primaryUsedPct = Int(round(snap.windowUsedRatio * 100))
        let primaryRemainingPct = max(0, 100 - primaryUsedPct)
        let primaryTint = meterColor(for: snap.windowUsedRatio)
        let activeBuckets = snap.extraBuckets.filter { !$0.isDisabled }

        return VStack(alignment: .leading, spacing: 10) {
            // Provider header
            HStack(spacing: 7) {
                Group {
                    if let brand = AIProviderBrand.from(source: snap.id) {
                        AIProviderBrandIcon(
                            brand: brand,
                            size: 14,
                            color: brand == .antigravity ? nil : (brand == .codex ? .white : brand.brandColor)
                        )
                    } else {
                        Image(systemName: snap.iconSystemName)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(primaryTint)
                    }
                }
                .frame(width: 24, height: 24)
                .background((AIProviderBrand.from(source: snap.id)?.brandColor ?? primaryTint).opacity(0.18), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text(snap.displayName)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if let badge = snap.planBadge {
                    NotchMicroBadge(badge, tint: .white)
                }

                Spacer(minLength: 4)
            }

            // PRIMARY LIMIT HERO METER (5h window + explicit reset countdown)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(snap.windowLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 3.5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 8.5, weight: .bold))
                        Text(snap.resetCountdownText.map { "resets in \($0)" } ?? "window ready")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white.opacity(snap.resetCountdownText != nil ? 0.90 : 0.50))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.09), in: Capsule())
                }

                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    Text("\(primaryUsedPct)%")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(primaryTint)

                    Text("\(primaryRemainingPct)% left")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(NotchTheme.textSecondary)

                    Spacer(minLength: 4)
                }

                NotchCapsuleBar(value: snap.windowUsedRatio, tint: primaryTint, height: 8)
            }

            // SECONDARY LIMIT WINDOW (e.g. 7d / days window + explicit reset countdown)
            if let secRatio = snap.secondaryWindowUsedRatio {
                let secPct = Int(round(secRatio * 100))
                let secTint = meterColor(for: secRatio)
                Divider().overlay(Color.white.opacity(0.07))
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(snap.secondaryWindowLabel ?? "7d window")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer(minLength: 4)
                        Text("\(secPct)%")
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(secTint)
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 8, weight: .bold))
                            Text(snap.secondaryResetCountdownText ?? "—")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white.opacity(snap.secondaryResetCountdownText != nil ? 0.85 : 0.45))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    NotchCapsuleBar(value: secRatio, tint: secTint, height: 6)
                }
            }

            // MODEL / EXTRA QUOTA BUCKETS (e.g. Antigravity per-model limits)
            if !activeBuckets.isEmpty {
                Divider().overlay(Color.white.opacity(0.07))
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(activeBuckets) { bucket in
                        let bucketPct = Int(round(bucket.usedRatio * 100))
                        let bucketTint = meterColor(for: bucket.usedRatio)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(bucket.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(bucketPct)%")
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(bucketTint)
                                if let reset = bucket.resetCountdownText {
                                    Text("↻ \(reset)")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(.white.opacity(0.75))
                                }
                            }
                            NotchCapsuleBar(value: bucket.usedRatio, tint: bucketTint, height: 5.5)
                        }
                    }
                }
            }

            // SUBTLE SECONDARY METADATA FOOTER (status / tokens / cost)
            if snap.statusNote != nil || snap.tokensToday > 0 || snap.costTodayUSD > 0 {
                HStack(spacing: 6) {
                    if let note = snap.statusNote {
                        Text(note)
                            .font(.system(size: 10))
                            .foregroundStyle(NotchTheme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if snap.tokensToday > 0 {
                        Text("\(Self.formatCompactTokens(snap.tokensToday)) tok")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(NotchTheme.textTertiary)
                    }
                    if snap.costTodayUSD > 0 {
                        Text(String(format: "$%.2f", snap.costTodayUSD))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(NotchTheme.textTertiary)
                    }
                }
                .padding(.top, 1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    snap.windowUsedRatio >= 0.85 ? primaryTint.opacity(0.35) : Color.white.opacity(0.09),
                    lineWidth: 0.75
                )
        }
    }
}

private struct AIUsageSettingsView: View {
    @Bindable var module: AIUsageModule
    @Bindable var settings: SettingsStore
    let onReload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("AI Usage & Limit Alerts (70% / 85% / 95%)", icon: "sparkles", tint: NotchTheme.purple) {
                Button("Test Alert") {
                    module.triggerTestLimitAlert()
                }
                .buttonStyle(NotchPillButtonStyle())
            }

            Toggle("Play chime when crossing AI limit tier", isOn: $module.playAlertSound)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12))
                .foregroundStyle(NotchTheme.textPrimary)

            Toggle("Always show top AI meter on collapsed pill (even < 85%)", isOn: $module.pinTopProviderOnPill)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12))
                .foregroundStyle(NotchTheme.textPrimary)

            ForEach(settings.aiProviderOrder, id: \.self) { pid in
                HStack {
                    Text(pid.capitalized)
                        .font(.system(size: 12))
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
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
            }
        }
    }
}
