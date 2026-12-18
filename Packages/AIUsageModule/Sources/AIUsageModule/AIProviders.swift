import Foundation
import NotchCoreKit
import SQLite3

@MainActor
public final class LocalJSONLUsageProvider: AIUsageProvider {
    public let providerID: String
    public let displayName: String
    private let iconSystemName: String
    private let rootDirectory: URL
    private let windowHours: Double
    private let softWindowTokenBudget: Int
    private let tailer = IncrementalJSONLTailer()
    private let pricing = ModelPricingCatalog.default
    private var records: [TokenUsageRecord] = []

    public init(
        providerID: String,
        displayName: String,
        iconSystemName: String,
        rootDirectory: URL,
        windowHours: Double = 5.0,
        softWindowTokenBudget: Int = 500_000
    ) {
        self.providerID = providerID
        self.displayName = displayName
        self.iconSystemName = iconSystemName
        self.rootDirectory = rootDirectory
        self.windowHours = windowHours
        self.softWindowTokenBudget = max(1, softWindowTokenBudget)
    }

    public func refresh(now: Date = Date()) async -> AIProviderSnapshot {
        scanDirectory()
        let cutoff7d = now.addingTimeInterval(-7 * 24 * 3600)
        records.removeAll { $0.timestamp < cutoff7d }

        let windowCutoff = now.addingTimeInterval(-windowHours * 3600)
        let todayStart = Calendar.current.startOfDay(for: now)

        var windowTokens = 0
        var earliestInWindow: Date?
        var todayTokens = 0
        var todayCost = 0.0

        for r in records {
            if r.timestamp >= windowCutoff {
                windowTokens += r.totalTokens
                if earliestInWindow == nil || r.timestamp < earliestInWindow! {
                    earliestInWindow = r.timestamp
                }
            }
            if r.timestamp >= todayStart {
                todayTokens += r.totalTokens
                todayCost += pricing.costUSD(for: r)
            }
        }

        let ratio = Double(windowTokens) / Double(softWindowTokenBudget)
        var resetText: String?
        if let first = earliestInWindow {
            let remaining = max(0, first.addingTimeInterval(windowHours * 3600).timeIntervalSince(now))
            let mins = Int(remaining / 60)
            resetText = mins >= 60 ? "\(mins / 60)h \(mins % 60)m" : "\(mins)m"
        }

        return AIProviderSnapshot(
            id: providerID,
            displayName: displayName,
            iconSystemName: iconSystemName,
            windowUsedRatio: ratio,
            windowLabel: "\(Int(windowHours))h window",
            resetCountdownText: resetText,
            tokensToday: todayTokens,
            costTodayUSD: todayCost,
            statusNote: FileManager.default.fileExists(atPath: rootDirectory.path) ? nil : "No local logs found"
        )
    }

    public func recentDailySeries(now: Date = Date()) -> [DailyTokenPoint] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        var buckets: [Date: (tokens: Int, cost: Double)] = [:]
        for offset in 0..<7 {
            if let day = cal.date(byAdding: .day, value: -offset, to: today) {
                buckets[day] = (0, 0)
            }
        }
        for r in records {
            let day = cal.startOfDay(for: r.timestamp)
            if var existing = buckets[day] {
                existing.tokens += r.totalTokens
                existing.cost += pricing.costUSD(for: r)
                buckets[day] = existing
            }
        }
        return buckets.keys.sorted().map { day in
            let b = buckets[day]!
            return DailyTokenPoint(date: day, tokens: b.tokens, costUSD: b.cost)
        }
    }

    private func scanDirectory() {
        guard FileManager.default.fileExists(atPath: rootDirectory.path),
              let enumerator = FileManager.default.enumerator(
                at: rootDirectory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
              ) else {
            return
        }

        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl" else { continue }
            let newRecords = tailer.readNewRecords(from: fileURL)
            if !newRecords.isEmpty {
                records.append(contentsOf: newRecords)
            }
        }
    }
}

@MainActor
public final class CodexUsageProvider: AIUsageProvider {
    public let providerID = "codex"
    public let displayName = "Codex"

    public struct RateLimitWindow: Equatable, Sendable {
        public let usedPercent: Double
        public let windowSeconds: TimeInterval
        public let resetsAt: Date?

        public init(usedPercent: Double, windowSeconds: TimeInterval, resetsAt: Date?) {
            self.usedPercent = usedPercent
            self.windowSeconds = windowSeconds
            self.resetsAt = resetsAt
        }
    }

    public struct ParsedRateLimits: Equatable, Sendable {
        public let planType: String?
        public let primary: RateLimitWindow?
        public let secondary: RateLimitWindow?
    }

    private let sessionsDir: URL
    private let authFileURL: URL
    private let tailer = IncrementalJSONLTailer()
    private let pricing = ModelPricingCatalog.default
    private var records: [TokenUsageRecord] = []

    public init(
        sessionsDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions"),
        authFileURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json")
    ) {
        self.sessionsDir = sessionsDir
        self.authFileURL = authFileURL
    }

    public func refresh(now: Date = Date()) async -> AIProviderSnapshot {
        scanSessionsDirectory()
        let cutoff7d = now.addingTimeInterval(-7 * 24 * 3600)
        records.removeAll { $0.timestamp < cutoff7d }

        let todayStart = Calendar.current.startOfDay(for: now)
        var todayTokens = 0
        var todayCost = 0.0
        for r in records where r.timestamp >= todayStart {
            todayTokens += r.totalTokens
            todayCost += pricing.costUSD(for: r)
        }

        // 1. Live Codex rate limits via ChatGPT wham/usage using ~/.codex/auth.json
        if let live = await fetchLiveRateLimits() {
            return makeSnapshot(from: live, now: now, todayTokens: todayTokens, todayCost: todayCost, statusNote: nil)
        }

        // 2. Offline fallback: latest rate_limits embedded in newest Codex rollout JSONL
        if let local = readLatestLocalRateLimits() {
            return makeSnapshot(from: local, now: now, todayTokens: todayTokens, todayCost: todayCost, statusNote: "From local rollout log")
        }

        return AIProviderSnapshot(
            id: providerID,
            displayName: displayName,
            iconSystemName: "terminal",
            windowUsedRatio: 0,
            windowLabel: "5h window",
            tokensToday: todayTokens,
            costTodayUSD: todayCost,
            statusNote: "Sign in to Codex CLI to sync limits"
        )
    }

    public func recentDailySeries(now: Date = Date()) -> [DailyTokenPoint] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        var buckets: [Date: (tokens: Int, cost: Double)] = [:]
        for offset in 0..<7 {
            if let day = cal.date(byAdding: .day, value: -offset, to: today) {
                buckets[day] = (0, 0)
            }
        }
        for r in records {
            let day = cal.startOfDay(for: r.timestamp)
            if var existing = buckets[day] {
                existing.tokens += r.totalTokens
                existing.cost += pricing.costUSD(for: r)
                buckets[day] = existing
            }
        }
        return buckets.keys.sorted().map { day in
            let b = buckets[day]!
            return DailyTokenPoint(date: day, tokens: b.tokens, costUSD: b.cost)
        }
    }

    nonisolated public static func parseWhamUsageResponse(_ data: Data) -> ParsedRateLimits? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let plan = json["plan_type"] as? String
        guard let rl = json["rate_limit"] as? [String: Any] else { return nil }

        func parseWindow(_ dict: [String: Any]?) -> RateLimitWindow? {
            guard let dict else { return nil }
            let pct = (dict["used_percent"] as? Double)
                ?? (dict["used_percent"] as? Int).map(Double.init)
                ?? 0
            let winSecs = (dict["limit_window_seconds"] as? Double)
                ?? (dict["limit_window_seconds"] as? Int).map(Double.init)
                ?? 18000
            let resetEpoch = (dict["reset_at"] as? Double)
                ?? (dict["reset_at"] as? Int).map(Double.init)
            return RateLimitWindow(
                usedPercent: pct,
                windowSeconds: winSecs,
                resetsAt: resetEpoch.map(Date.init(timeIntervalSince1970:))
            )
        }

        let primary = parseWindow(rl["primary_window"] as? [String: Any])
        let secondary = parseWindow(rl["secondary_window"] as? [String: Any])
        guard primary != nil || secondary != nil else { return nil }
        return ParsedRateLimits(planType: plan, primary: primary, secondary: secondary)
    }

    nonisolated public static func parseRolloutRateLimitsLine(_ line: String) -> ParsedRateLimits? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["type"] as? String == "event_msg",
              let payload = json["payload"] as? [String: Any],
              payload["type"] as? String == "token_count",
              let rl = payload["rate_limits"] as? [String: Any] else {
            return nil
        }

        func parseWindow(_ dict: [String: Any]?) -> RateLimitWindow? {
            guard let dict else { return nil }
            let pct = (dict["used_percent"] as? Double)
                ?? (dict["used_percent"] as? Int).map(Double.init)
                ?? 0
            let mins = (dict["window_minutes"] as? Double)
                ?? (dict["window_minutes"] as? Int).map(Double.init)
                ?? 300
            let resetEpoch = (dict["resets_at"] as? Double)
                ?? (dict["resets_at"] as? Int).map(Double.init)
            return RateLimitWindow(
                usedPercent: pct,
                windowSeconds: mins * 60,
                resetsAt: resetEpoch.map(Date.init(timeIntervalSince1970:))
            )
        }

        let plan = rl["plan_type"] as? String
        let primary = parseWindow(rl["primary"] as? [String: Any])
        let secondary = parseWindow(rl["secondary"] as? [String: Any])
        guard primary != nil || secondary != nil else { return nil }
        return ParsedRateLimits(planType: plan, primary: primary, secondary: secondary)
    }

    private func fetchLiveRateLimits() async -> ParsedRateLimits? {
        guard let authData = try? Data(contentsOf: authFileURL),
              let authJSON = try? JSONSerialization.jsonObject(with: authData) as? [String: Any],
              let tokens = authJSON["tokens"] as? [String: Any],
              let accessToken = tokens["access_token"] as? String,
              !accessToken.isEmpty,
              let url = URL(string: "https://chatgpt.com/backend-api/wham/usage") else {
            return nil
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let accountId = tokens["account_id"] as? String, !accountId.isEmpty {
            req.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        req.setValue("NotchCore/0.1", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return nil
        }
        return Self.parseWhamUsageResponse(data)
    }

    private func readLatestLocalRateLimits() -> ParsedRateLimits? {
        guard FileManager.default.fileExists(atPath: sessionsDir.path),
              let enumerator = FileManager.default.enumerator(
                at: sessionsDir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return nil
        }

        var files: [(url: URL, mtime: Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            files.append((url, mtime))
        }
        files.sort { $0.mtime > $1.mtime }

        for entry in files.prefix(5) {
            guard let content = try? String(contentsOf: entry.url, encoding: .utf8) else { continue }
            for line in content.split(separator: "\n").reversed() {
                if line.contains("\"token_count\""),
                   let parsed = Self.parseRolloutRateLimitsLine(String(line)) {
                    return parsed
                }
            }
        }
        return nil
    }

    private func scanSessionsDirectory() {
        guard FileManager.default.fileExists(atPath: sessionsDir.path),
              let enumerator = FileManager.default.enumerator(
                at: sessionsDir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
              ) else {
            return
        }
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "jsonl" {
            let newRecords = tailer.readNewRecords(from: fileURL)
            if !newRecords.isEmpty {
                records.append(contentsOf: newRecords)
            }
        }
    }

    private func makeSnapshot(
        from parsed: ParsedRateLimits,
        now: Date,
        todayTokens: Int,
        todayCost: Double,
        statusNote: String?
    ) -> AIProviderSnapshot {
        let primary = parsed.primary
        let primaryExpired = (primary?.resetsAt.map { $0 <= now } ?? false)
        let primaryRatio = primaryExpired ? 0.0 : ((primary?.usedPercent ?? 0) / 100.0)
        let primaryLabel = Self.formatWindowLabel(seconds: primary?.windowSeconds ?? 18000)
        let primaryReset = primaryExpired ? nil : Self.formatCountdown(to: primary?.resetsAt, now: now)

        let secondary = parsed.secondary
        let secondaryExpired = (secondary?.resetsAt.map { $0 <= now } ?? false)
        let secondaryRatio = secondary.map { secondaryExpired ? 0.0 : ($0.usedPercent / 100.0) }
        let secondaryLabel = secondary.map { Self.formatWindowLabel(seconds: $0.windowSeconds) }
        let secondaryReset = secondaryExpired ? nil : Self.formatCountdown(to: secondary?.resetsAt, now: now)

        return AIProviderSnapshot(
            id: providerID,
            displayName: displayName,
            iconSystemName: "terminal",
            planBadge: parsed.planType?.capitalized,
            windowUsedRatio: primaryRatio,
            windowLabel: primaryLabel,
            resetCountdownText: primaryReset,
            secondaryWindowUsedRatio: secondaryRatio,
            secondaryWindowLabel: secondaryLabel,
            secondaryResetCountdownText: secondaryReset,
            tokensToday: todayTokens,
            costTodayUSD: todayCost,
            statusNote: statusNote
        )
    }

    private static func formatWindowLabel(seconds: TimeInterval) -> String {
        let hours = Int(round(seconds / 3600))
        if hours >= 24 && hours % 24 == 0 {
            return "\(hours / 24)d window"
        }
        return "\(max(1, hours))h window"
    }

    private static func formatCountdown(to target: Date?, now: Date) -> String? {
        guard let target else { return nil }
        let remaining = target.timeIntervalSince(now)
        guard remaining > 0 else { return nil }
        let totalMinutes = Int(remaining / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let mins = totalMinutes % 60
        if days > 0 {
            return "\(days)d \(hours)h"
        } else if hours > 0 {
            return "\(hours)h \(mins)m"
        } else {
            return "\(max(1, mins))m"
        }
    }
}

@MainActor
public final class GeminiUsageProvider: AIUsageProvider {
    public let providerID = "gemini"
    public let displayName = "Google Gemini"

    public struct QuotaBucket: Equatable, Sendable {
        public let modelID: String
        public let remainingFraction: Double
        public let resetTime: Date?

        public var usedRatio: Double {
            min(1.0, max(0.0, 1.0 - remainingFraction))
        }

        public init(modelID: String, remainingFraction: Double, resetTime: Date?) {
            self.modelID = modelID
            self.remainingFraction = min(1.0, max(0.0, remainingFraction))
            self.resetTime = resetTime
        }
    }

    private let keychain: KeychainStore
    public let browserAuth: GeminiBrowserAuthManager

    public init(
        keychain: KeychainStore,
        browserAuth: GeminiBrowserAuthManager? = nil
    ) {
        self.keychain = keychain
        self.browserAuth = browserAuth ?? GeminiBrowserAuthManager(keychain: keychain)
    }

    public func refresh(now: Date = Date()) async -> AIProviderSnapshot {
        // 1. Browser OAuth PKCE access token (with automatic refresh_token renewal)
        if let oauthToken = await browserAuth.validOAuthAccessToken(), !oauthToken.isEmpty {
            let assist = await fetchLoadCodeAssist(accessToken: oauthToken)
            let quotaResult = await fetchQuotaBuckets(accessToken: oauthToken, projectID: assist?.projectID)
            switch quotaResult {
            case .success(let buckets):
                return buildSnapshot(buckets: buckets, tierLabel: assist?.tierLabel, now: now)
            case .unauthorized:
                return AIProviderSnapshot(
                    id: providerID,
                    displayName: displayName,
                    iconSystemName: "sparkle",
                    planBadge: "OAuth",
                    windowUsedRatio: 0,
                    windowLabel: "Quota",
                    tokensToday: 0,
                    costTodayUSD: 0,
                    statusNote: "OAuth expired — click Authorize in Browser in Settings"
                )
            case .failed(let msg):
                return AIProviderSnapshot(
                    id: providerID,
                    displayName: displayName,
                    iconSystemName: "sparkle",
                    planBadge: assist?.tierLabel,
                    windowUsedRatio: 0,
                    windowLabel: "Quota",
                    tokensToday: 0,
                    costTodayUSD: 0,
                    statusNote: msg
                )
            }
        }

        let manualCred = try? keychain.getString(account: "ai.gemini.token")
        let envKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"]

        // 2. Official Gemini Developer API key (AI Studio) starts with "AIza"
        if let apiKey = [manualCred, envKey].compactMap({ $0 }).first(where: { $0.hasPrefix("AIza") }) {
            let valid = await verifyGeminiAPIKey(apiKey)
            return AIProviderSnapshot(
                id: providerID,
                displayName: displayName,
                iconSystemName: "sparkle",
                planBadge: valid ? "API Key" : nil,
                windowUsedRatio: 0,
                windowLabel: "Developer API",
                tokensToday: 0,
                costTodayUSD: 0,
                statusNote: valid ? "Connected via Gemini AI Studio API key" : "Invalid Gemini API key"
            )
        }

        // 3. Optional Cookie header from default browser (`gemini.google.com/usage`)
        if let cookieHeader = manualCred, cookieHeader.contains("=") {
            if let snap = await fetchUsageWithCookieHeader(cookieHeader, now: now) {
                return AIProviderSnapshot(
                    id: providerID,
                    displayName: displayName,
                    iconSystemName: "sparkle",
                    planBadge: snap.planBadge ?? "Google",
                    windowUsedRatio: snap.primaryUsedRatio,
                    windowLabel: snap.primaryLabel,
                    resetCountdownText: snap.primaryResetText,
                    secondaryWindowUsedRatio: snap.secondaryUsedRatio,
                    secondaryWindowLabel: snap.secondaryLabel,
                    secondaryResetCountdownText: snap.secondaryResetText,
                    tokensToday: 0,
                    costTodayUSD: 0,
                    statusNote: nil
                )
            }
        }

        return AIProviderSnapshot(
            id: providerID,
            displayName: displayName,
            iconSystemName: "sparkle",
            windowUsedRatio: 0,
            windowLabel: "5h / Weekly",
            tokensToday: 0,
            costTodayUSD: 0,
            statusNote: "Authorize in your browser in Settings → Google Gemini"
        )
    }

    private func fetchUsageWithCookieHeader(_ cookie: String, now: Date) async -> GeminiWebQuotaSnapshot? {
        var req = URLRequest(url: GeminiBrowserAuthManager.usageURL)
        req.timeoutInterval = 5
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }
        let plainText = html.replacingOccurrences(of: "<[^>]+>", with: "\n", options: .regularExpression)
        return GeminiUsageTextParser.parse(pageText: plainText, now: now)
    }

    private func verifyGeminiAPIKey(_ apiKey: String) async -> Bool {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1&key=\(apiKey)") else {
            return false
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        guard let (_, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else {
            return false
        }
        return (200..<300).contains(http.statusCode)
    }

    public func recentDailySeries(now: Date) -> [DailyTokenPoint] { [] }

    nonisolated public static func parseQuotaResponse(_ data: Data) -> [QuotaBucket] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawBuckets = json["buckets"] as? [[String: Any]] else {
            return []
        }

        return rawBuckets.compactMap { b in
            guard let model = b["modelId"] as? String else { return nil }
            let remaining = (b["remainingFraction"] as? Double)
                ?? (b["remainingFraction"] as? NSNumber)?.doubleValue
                ?? 1.0
            let resetStr = b["resetTime"] as? String
            let resetDate = resetStr.flatMap { str -> Date? in
                if let d = try? Date(str, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)) {
                    return d
                }
                return try? Date(str, strategy: .iso8601)
            }
            return QuotaBucket(modelID: model, remainingFraction: remaining, resetTime: resetDate)
        }
    }

    private enum QuotaFetchOutcome {
        case success([QuotaBucket])
        case unauthorized
        case failed(String)
    }

    private func fetchLoadCodeAssist(accessToken: String) async -> (projectID: String?, tierLabel: String?)? {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 5
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "metadata": [
                "ideType": "IDE_UNSPECIFIED",
                "platform": "PLATFORM_UNSPECIFIED",
                "pluginType": "GEMINI"
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let project = json["cloudaicompanionProject"] as? String
        let currentTier = (json["currentTier"] as? [String: Any])?["name"] as? String
            ?? (json["currentTier"] as? [String: Any])?["id"] as? String
        let badge: String? = currentTier.map { raw in
            let lower = raw.lowercased()
            if lower.contains("ultra") { return "Ultra" }
            if lower.contains("pro") || lower.contains("standard") { return "Pro" }
            if lower.contains("free") { return "Free" }
            return raw
        }
        return (project, badge)
    }

    private func fetchQuotaBuckets(accessToken: String, projectID: String?) async -> QuotaFetchOutcome {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota") else {
            return .failed("Invalid endpoint")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 5
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [:]
        if let projectID, !projectID.isEmpty {
            body["project"] = projectID
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { return .failed("Network error") }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .unauthorized
            }
            guard (200..<300).contains(http.statusCode) else {
                return .failed("HTTP \(http.statusCode)")
            }
            return .success(Self.parseQuotaResponse(data))
        } catch {
            return .failed("Offline / network error")
        }
    }

    private func buildSnapshot(buckets: [QuotaBucket], tierLabel: String?, now: Date) -> AIProviderSnapshot {
        let proBuckets = buckets.filter { $0.modelID.lowercased().contains("pro") }
        let flashBuckets = buckets.filter { $0.modelID.lowercased().contains("flash") }

        let primaryBucket = proBuckets.max(by: { $0.usedRatio < $1.usedRatio })
            ?? buckets.max(by: { $0.usedRatio < $1.usedRatio })
        let secondaryBucket = flashBuckets.max(by: { $0.usedRatio < $1.usedRatio })

        let primaryLabel = primaryBucket.map { prettyModelLabel($0.modelID) } ?? "Pro quota"
        let secondaryLabel = secondaryBucket.map { prettyModelLabel($0.modelID) }

        return AIProviderSnapshot(
            id: providerID,
            displayName: displayName,
            iconSystemName: "sparkle",
            planBadge: tierLabel,
            windowUsedRatio: primaryBucket?.usedRatio ?? 0,
            windowLabel: primaryLabel,
            resetCountdownText: formatCountdown(to: primaryBucket?.resetTime, now: now),
            secondaryWindowUsedRatio: secondaryBucket?.usedRatio,
            secondaryWindowLabel: secondaryLabel,
            secondaryResetCountdownText: formatCountdown(to: secondaryBucket?.resetTime, now: now),
            tokensToday: 0,
            costTodayUSD: 0,
            statusNote: buckets.isEmpty ? "Connected (no active quota buckets)" : nil
        )
    }

    private func prettyModelLabel(_ modelID: String) -> String {
        let lower = modelID.lowercased()
        if lower.contains("pro") { return "Pro quota" }
        if lower.contains("flash") { return "Flash quota" }
        return modelID
    }

    private func formatCountdown(to target: Date?, now: Date) -> String? {
        guard let target else { return nil }
        let remaining = target.timeIntervalSince(now)
        guard remaining > 0 else { return nil }
        let mins = Int(remaining / 60)
        let hours = mins / 60
        let remMins = mins % 60
        return hours > 0 ? "\(hours)h \(remMins)m" : "\(max(1, remMins))m"
    }
}

@MainActor
public final class CursorUsageProvider: AIUsageProvider {
    public let providerID = "cursor"
    public let displayName = "Cursor"
    private let keychain: KeychainStore
    private let dbURL: URL

    public init(
        keychain: KeychainStore,
        dbURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    ) {
        self.keychain = keychain
        self.dbURL = dbURL
    }

    public func refresh(now: Date = Date()) async -> AIProviderSnapshot {
        let token = try? keychain.getString(account: "ai.cursor.token")
        let hasLocalDB = FileManager.default.fileExists(atPath: dbURL.path)

        if let token, !token.isEmpty,
           let url = URL(string: "https://cursor.com/api/usage") {
            var req = URLRequest(url: url)
            req.timeoutInterval = 4
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let (data, response) = try? await URLSession.shared.data(for: req),
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let gpt4 = (json["gpt-4"] as? [String: Any])
                let used = gpt4?["numRequests"] as? Int ?? 0
                let maxReq = max(1, gpt4?["maxRequestUsage"] as? Int ?? 500)
                return AIProviderSnapshot(
                    id: providerID,
                    displayName: displayName,
                    iconSystemName: "cursorarrow.rays",
                    windowUsedRatio: Double(used) / Double(maxReq),
                    windowLabel: "\(used)/\(maxReq) reqs",
                    tokensToday: used,
                    costTodayUSD: 0,
                    statusNote: nil
                )
            }
        }

        let planNote = hasLocalDB ? (readMembershipType() ?? "Connect Cursor token in Settings") : "Not installed / no token"
        return AIProviderSnapshot(
            id: providerID,
            displayName: displayName,
            iconSystemName: "cursorarrow.rays",
            windowUsedRatio: 0,
            windowLabel: "Monthly quota",
            tokensToday: 0,
            costTodayUSD: 0,
            statusNote: planNote
        )
    }

    public func recentDailySeries(now: Date) -> [DailyTokenPoint] { [] }

    private func readMembershipType() -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            return nil
        }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let query = "SELECT value FROM ItemTable WHERE key = 'cursorAuth/stripeMembershipType' LIMIT 1"
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
            return "Plan: \(String(cString: cStr))"
        }
        return nil
    }
}

@MainActor
public final class CopilotUsageProvider: AIUsageProvider {
    public let providerID = "copilot"
    public let displayName = "GitHub Copilot"
    private let keychain: KeychainStore
    private let configDir: URL

    public init(
        keychain: KeychainStore,
        configDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/github-copilot")
    ) {
        self.keychain = keychain
        self.configDir = configDir
    }

    public func refresh(now: Date = Date()) async -> AIProviderSnapshot {
        let token = (try? keychain.getString(account: "ai.copilot.token")) ?? readLocalOAuthToken()
        if let token, !token.isEmpty,
           let url = URL(string: "https://api.github.com/copilot_internal/user") {
            var req = URLRequest(url: url)
            req.timeoutInterval = 4
            req.setValue("token \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let (data, response) = try? await URLSession.shared.data(for: req),
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let snapshots = json["quota_snapshots"] as? [String: Any],
               let premium = snapshots["premium_interactions"] as? [String: Any] {
                let pctRemaining = premium["percent_remaining"] as? Double ?? 100.0
                let usedRatio = max(0.0, min(1.0, (100.0 - pctRemaining) / 100.0))
                let reset = json["quota_reset_date"] as? String
                return AIProviderSnapshot(
                    id: providerID,
                    displayName: displayName,
                    iconSystemName: "chevron.left.forwardslash.chevron.right",
                    windowUsedRatio: usedRatio,
                    windowLabel: "Premium quota",
                    resetCountdownText: reset,
                    tokensToday: 0,
                    costTodayUSD: 0,
                    statusNote: nil
                )
            }
        }

        return AIProviderSnapshot(
            id: providerID,
            displayName: displayName,
            iconSystemName: "chevron.left.forwardslash.chevron.right",
            windowUsedRatio: 0,
            windowLabel: "Monthly quota",
            tokensToday: 0,
            costTodayUSD: 0,
            statusNote: "Connect GitHub token in Settings"
        )
    }

    public func recentDailySeries(now: Date) -> [DailyTokenPoint] { [] }

    private func readLocalOAuthToken() -> String? {
        for filename in ["hosts.json", "apps.json"] {
            let url = configDir.appendingPathComponent(filename)
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (_, val) in json {
                if let entry = val as? [String: Any],
                   let token = entry["oauth_token"] as? String, !token.isEmpty {
                    return token
                }
            }
        }
        return nil
    }
}
