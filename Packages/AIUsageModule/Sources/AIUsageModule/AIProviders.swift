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
        let cutoff7d = now.addingTimeInterval(-7 * 24 * 3600)
        let dir = rootDirectory
        let tailer = self.tailer
        let (newRecords, dirExists) = await Task.detached(priority: .utility) {
            Self.scanDirectoryOffMain(rootDirectory: dir, tailer: tailer, modifiedSince: cutoff7d)
        }.value

        if !newRecords.isEmpty {
            records.append(contentsOf: newRecords)
        }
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
            statusNote: dirExists ? nil : "No local logs found"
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

    private nonisolated static func scanDirectoryOffMain(
        rootDirectory: URL,
        tailer: IncrementalJSONLTailer,
        modifiedSince cutoff: Date
    ) -> ([TokenUsageRecord], Bool) {
        guard FileManager.default.fileExists(atPath: rootDirectory.path),
              let enumerator = FileManager.default.enumerator(
                at: rootDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return ([], false)
        }

        var collected: [TokenUsageRecord] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl" else { continue }
            if let mtime = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               mtime < cutoff {
                continue
            }
            let newRecords = tailer.readNewRecords(from: fileURL)
            if !newRecords.isEmpty {
                collected.append(contentsOf: newRecords)
            }
        }
        tailer.pruneMissingFiles()
        return (collected, true)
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
        let cutoff7d = now.addingTimeInterval(-7 * 24 * 3600)
        let dir = sessionsDir
        let tailer = self.tailer
        let newRecords = await Task.detached(priority: .utility) {
            Self.scanSessionsOffMain(sessionsDir: dir, tailer: tailer, modifiedSince: cutoff7d)
        }.value

        if !newRecords.isEmpty {
            records.append(contentsOf: newRecords)
        }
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

        // 2. Offline fallback: latest rate_limits embedded in newest Codex rollout JSONL tail
        let local = await Task.detached(priority: .utility) {
            Self.readLatestLocalRateLimitsOffMain(sessionsDir: dir)
        }.value
        if let local {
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

    private nonisolated static func readLatestLocalRateLimitsOffMain(sessionsDir: URL) -> ParsedRateLimits? {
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
            guard let handle = try? FileHandle(forReadingFrom: entry.url) else { continue }
            defer { try? handle.close() }
            let endOffset = (try? handle.seekToEnd()) ?? 0
            let maxTail: UInt64 = 131_072
            let startOffset = endOffset > maxTail ? (endOffset - maxTail) : 0
            try? handle.seek(toOffset: startOffset)
            guard let data = try? handle.readToEnd(), !data.isEmpty else { continue }
            let content = String(decoding: data, as: UTF8.self)
            for line in content.split(separator: "\n").reversed() {
                if line.contains("\"token_count\""),
                   let parsed = Self.parseRolloutRateLimitsLine(String(line)) {
                    return parsed
                }
            }
        }
        return nil
    }

    private nonisolated static func scanSessionsOffMain(
        sessionsDir: URL,
        tailer: IncrementalJSONLTailer,
        modifiedSince cutoff: Date
    ) -> [TokenUsageRecord] {
        guard FileManager.default.fileExists(atPath: sessionsDir.path),
              let enumerator = FileManager.default.enumerator(
                at: sessionsDir,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        var collected: [TokenUsageRecord] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "jsonl" {
            if let mtime = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               mtime < cutoff {
                continue
            }
            let newRecords = tailer.readNewRecords(from: fileURL)
            if !newRecords.isEmpty {
                collected.append(contentsOf: newRecords)
            }
        }
        tailer.pruneMissingFiles()
        return collected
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
        let kc = keychain
        let dbPath = dbURL.path
        let (token, hasLocalDB) = await Task.detached(priority: .utility) {
            let t = (try? kc.getString(account: "ai.cursor.token"))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let exists = FileManager.default.fileExists(atPath: dbPath)
            return (t, exists)
        }.value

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
                    tokensToday: 0,
                    costTodayUSD: 0,
                    statusNote: nil
                )
            }
        }

        let planNote: String
        if hasLocalDB {
            let membership = await Task.detached(priority: .utility) {
                Self.readMembershipTypeOffMain(dbPath: dbPath)
            }.value
            planNote = membership ?? "Connect Cursor token in Settings"
        } else {
            planNote = "Not installed / no token"
        }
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

    private nonisolated static func readMembershipTypeOffMain(dbPath: String) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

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
        let kc = keychain
        let dir = configDir
        let token: String? = await Task.detached(priority: .utility) { () -> String? in
            let stored = (try? kc.getString(account: "ai.copilot.token"))?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored, !stored.isEmpty { return stored }
            return Self.readLocalOAuthTokenOffMain(configDir: dir)
        }.value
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
                let rawReset = json["quota_reset_date"] as? String
                let formattedReset = AntigravityUsageParser.formatResetCountdown(rawReset, now: now) ?? rawReset
                return AIProviderSnapshot(
                    id: providerID,
                    displayName: displayName,
                    iconSystemName: "chevron.left.forwardslash.chevron.right",
                    windowUsedRatio: usedRatio,
                    windowLabel: "Premium quota",
                    resetCountdownText: formattedReset,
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

    private nonisolated static func readLocalOAuthTokenOffMain(configDir: URL) -> String? {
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
