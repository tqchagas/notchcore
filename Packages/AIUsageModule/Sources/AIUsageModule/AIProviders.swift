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
