import Foundation
import NotchCoreKit

/// Parses the official documented output of `agy usage --json` and local Antigravity `transcript.jsonl` logs.
public enum AntigravityUsageParser: Sendable {
    public struct ParsedQuota: Equatable, Sendable {
        public let primaryUsedRatio: Double
        public let primaryLabel: String
        public let primaryResetText: String?
        public let secondaryUsedRatio: Double?
        public let secondaryLabel: String?
        public let secondaryResetText: String?
        public let extraBuckets: [AIQuotaBucket]
        public let statusNote: String?
    }

    private struct CLIResponse: Decodable {
        let status: String?
        let command: CommandBlock?
    }

    private struct CommandBlock: Decodable {
        let name: String?
        let data: UsageData?
    }

    private struct UsageData: Decodable {
        let groups: [QuotaGroup]?
    }

    private struct QuotaGroup: Decodable {
        let name: String
        let description: String?
        let buckets: [QuotaBucket]?
    }

    private struct QuotaBucket: Decodable {
        let id: String
        let name: String
        let window: String?
        let remaining_fraction: Double?
        let reset_time: String?
        let disabled: Bool?
    }

    public static func parseCLIJSON(_ data: Data, now: Date = Date()) -> ParsedQuota? {
        guard let decoded = try? JSONDecoder().decode(CLIResponse.self, from: data),
              let groups = decoded.command?.data?.groups,
              !groups.isEmpty else {
            return nil
        }

        // Primary group: Gemini Models (Neon / Carbon / Hydrogen / Orchestrator)
        let geminiGroup = groups.first(where: { $0.name.localizedCaseInsensitiveContains("gemini") }) ?? groups[0]
        let geminiBuckets = geminiGroup.buckets ?? []

        let fiveHour = geminiBuckets.first(where: { $0.window == "5h" || $0.id.contains("5h") })
        let weekly = geminiBuckets.first(where: { $0.window == "weekly" || $0.id.contains("weekly") })

        let primaryBucket = fiveHour ?? weekly ?? geminiBuckets.first
        let secondaryBucket = (fiveHour != nil && weekly != nil) ? weekly : nil

        let primaryUsed = usedRatio(from: primaryBucket)
        let primaryLabel = primaryBucket?.window == "5h" ? "Gemini 5h" : "Gemini 7d"
        let primaryReset = formatResetCountdown(primaryBucket?.reset_time, now: now)

        let secondaryUsed = secondaryBucket.map { usedRatio(from: $0) }
        let secondaryLabel = secondaryBucket != nil ? "Gemini 7d" : nil
        let secondaryReset = formatResetCountdown(secondaryBucket?.reset_time, now: now)

        var extra: [AIQuotaBucket] = []
        var notes: [String] = []
        for group in groups where group.name != geminiGroup.name {
            for bucket in (group.buckets ?? []) {
                let isDisabled = bucket.disabled ?? false
                let used = isDisabled ? 1.0 : usedRatio(from: bucket)
                let win = bucket.window == "weekly" ? "7d" : (bucket.window ?? bucket.name)
                let reset = formatResetCountdown(bucket.reset_time, now: now)
                let shortGroup = group.name.replacingOccurrences(of: " models", with: "").replacingOccurrences(of: " Models", with: "")
                extra.append(AIQuotaBucket(
                    id: bucket.id,
                    group: shortGroup,
                    label: "\(shortGroup) \(win)",
                    usedRatio: used,
                    resetCountdownText: reset,
                    isDisabled: isDisabled
                ))
                if !isDisabled {
                    let pct = Int(round(used * 100))
                    let resetPart = reset.map { " (\($0))" } ?? ""
                    notes.append("\(shortGroup) \(win): \(pct)%\(resetPart)")
                }
            }
        }

        return ParsedQuota(
            primaryUsedRatio: primaryUsed,
            primaryLabel: primaryLabel,
            primaryResetText: primaryReset,
            secondaryUsedRatio: secondaryUsed,
            secondaryLabel: secondaryLabel,
            secondaryResetText: secondaryReset,
            extraBuckets: extra,
            statusNote: notes.isEmpty ? "Live via agy usage" : notes.joined(separator: " · ")
        )
    }

    private static func usedRatio(from bucket: QuotaBucket?) -> Double {
        guard let bucket else { return 0 }
        if bucket.disabled == true { return 1.0 }
        let rem = min(1.0, max(0.0, bucket.remaining_fraction ?? 1.0))
        return min(1.0, max(0.0, 1.0 - rem))
    }

    public static func parseISO8601Date(_ isoString: String?) -> Date? {
        guard let isoString, !isoString.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: isoString) { return d }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let d = standard.date(from: isoString) { return d }
        return try? Date(isoString, strategy: .iso8601)
    }

    public static func formatResetCountdown(_ isoString: String?, now: Date) -> String? {
        guard let resetDate = parseISO8601Date(isoString) else { return nil }
        let seconds = Int(resetDate.timeIntervalSince(now))
        if seconds <= 0 { return "now" }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 {
            return "\(days)d \(hours)h"
        }
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(max(1, minutes))m"
    }

    /// Scans local Antigravity `transcript.jsonl` logs modified in the last 24h for today's token counts.
    public static func sumTokensToday(brainDirectories: [URL], now: Date = Date()) -> Int {
        let fm = FileManager.default
        let startOfDay = Calendar.current.startOfDay(for: now)
        var totalTokens = 0

        for root in brainDirectories where fm.fileExists(atPath: root.path) {
            guard let conversations = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for convDir in conversations {
                let transcriptURL = convDir
                    .appendingPathComponent(".system_generated")
                    .appendingPathComponent("logs")
                    .appendingPathComponent("transcript.jsonl")
                guard let attrs = try? fm.attributesOfItem(atPath: transcriptURL.path),
                      let modDate = attrs[.modificationDate] as? Date,
                      modDate >= startOfDay else { continue }

                guard let data = try? Data(contentsOf: transcriptURL),
                      let content = String(data: data, encoding: .utf8) else { continue }

                for line in content.split(separator: "\n") {
                    guard line.contains("\"input_tokens\"") || line.contains("\"output_tokens\""),
                          let lineData = line.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { continue }
                    if let created = obj["created_at"] as? String,
                       let ts = parseISO8601Date(created),
                       ts < startOfDay {
                        continue
                    }
                    let input = obj["input_tokens"] as? Int ?? 0
                    let cache = obj["cache_read_tokens"] as? Int ?? 0
                    let output = obj["output_tokens"] as? Int ?? 0
                    totalTokens += input + cache + output
                }
            }
        }
        return totalTokens
    }
}

/// Official Antigravity quota provider backed by `agy usage --json` and local `transcript.jsonl` token logs.
@MainActor
public final class AntigravityUsageProvider: AIUsageProvider {
    public let providerID = "antigravity"
    public let displayName = "Antigravity"

    private let brainDirs: [URL]
    private var lastSnapshot: AIProviderSnapshot?
    private var lastCLIQueryDate: Date?
    private let cliPollMinInterval: TimeInterval = 75

    public init(brainDirs: [URL]? = nil) {
        if let brainDirs {
            self.brainDirs = brainDirs
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.brainDirs = [
                home.appendingPathComponent(".gemini/antigravity-cli/brain"),
                home.appendingPathComponent(".gemini/antigravity/brain"),
                home.appendingPathComponent(".gemini/antigravity-ide/brain")
            ]
        }
    }

    public func refresh(now: Date) async -> AIProviderSnapshot {
        let dirs = brainDirs
        let tokensToday = await Task.detached(priority: .utility) {
            AntigravityUsageParser.sumTokensToday(brainDirectories: dirs, now: now)
        }.value

        // Throttle live `agy usage --json` calls slightly while always updating local token count immediately
        if let last = lastSnapshot,
           let lastQuery = lastCLIQueryDate,
           now.timeIntervalSince(lastQuery) < cliPollMinInterval {
            return AIProviderSnapshot(
                id: last.id,
                displayName: last.displayName,
                iconSystemName: last.iconSystemName,
                planBadge: last.planBadge,
                windowUsedRatio: last.windowUsedRatio,
                windowLabel: last.windowLabel,
                resetCountdownText: last.resetCountdownText,
                secondaryWindowUsedRatio: last.secondaryWindowUsedRatio,
                secondaryWindowLabel: last.secondaryWindowLabel,
                secondaryResetCountdownText: last.secondaryResetCountdownText,
                extraBuckets: last.extraBuckets,
                tokensToday: tokensToday,
                costTodayUSD: 0,
                statusNote: last.statusNote
            )
        }

        guard let binary = Self.findAgyBinary() else {
            return AIProviderSnapshot(
                id: providerID,
                displayName: displayName,
                iconSystemName: "sparkle",
                planBadge: "AGY",
                windowUsedRatio: 0,
                windowLabel: "5h window",
                tokensToday: tokensToday,
                costTodayUSD: 0,
                statusNote: "Install Antigravity CLI (`agy`) for live quota"
            )
        }

        let cliData = await Self.runAgyUsageJSON(binaryPath: binary)
        if let cliData, let parsed = AntigravityUsageParser.parseCLIJSON(cliData, now: now) {
            lastCLIQueryDate = now
            let snap = AIProviderSnapshot(
                id: providerID,
                displayName: displayName,
                iconSystemName: "sparkle",
                planBadge: "AGY",
                windowUsedRatio: parsed.primaryUsedRatio,
                windowLabel: parsed.primaryLabel,
                resetCountdownText: parsed.primaryResetText,
                secondaryWindowUsedRatio: parsed.secondaryUsedRatio,
                secondaryWindowLabel: parsed.secondaryLabel,
                secondaryResetCountdownText: parsed.secondaryResetText,
                extraBuckets: parsed.extraBuckets,
                tokensToday: tokensToday,
                costTodayUSD: 0,
                statusNote: parsed.statusNote
            )
            lastSnapshot = snap
            return snap
        }

        if let cached = lastSnapshot {
            return AIProviderSnapshot(
                id: cached.id,
                displayName: cached.displayName,
                iconSystemName: cached.iconSystemName,
                planBadge: cached.planBadge,
                windowUsedRatio: cached.windowUsedRatio,
                windowLabel: cached.windowLabel,
                resetCountdownText: cached.resetCountdownText,
                secondaryWindowUsedRatio: cached.secondaryWindowUsedRatio,
                secondaryWindowLabel: cached.secondaryWindowLabel,
                secondaryResetCountdownText: cached.secondaryResetCountdownText,
                extraBuckets: cached.extraBuckets,
                tokensToday: tokensToday,
                costTodayUSD: cached.costTodayUSD,
                statusNote: cached.statusNote
            )
        }

        return AIProviderSnapshot(
            id: providerID,
            displayName: displayName,
            iconSystemName: "sparkle",
            planBadge: "AGY",
            windowUsedRatio: 0,
            windowLabel: "5h window",
            tokensToday: tokensToday,
            costTodayUSD: 0,
            statusNote: "Run `agy login` to enable live quota"
        )
    }

    public func recentDailySeries(now: Date) -> [DailyTokenPoint] {
        []
    }

    private static func findAgyBinary() -> String? {
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "\(home)/.gemini/antigravity-cli/bin/agy"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private nonisolated static func runAgyUsageJSON(binaryPath: String) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: binaryPath)
                proc.arguments = ["usage", "--json"]
                var env = ProcessInfo.processInfo.environment
                let home = NSHomeDirectory()
                let existingPath = env["PATH"] ?? "/usr/bin:/bin"
                env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
                proc.environment = env

                let stdout = Pipe()
                proc.standardOutput = stdout
                proc.standardError = FileHandle.nullDevice

                let resumeLock = NSLock()
                var resumed = false
                func resumeOnce(_ value: Data?) {
                    resumeLock.lock()
                    guard !resumed else {
                        resumeLock.unlock()
                        return
                    }
                    resumed = true
                    resumeLock.unlock()
                    continuation.resume(returning: value)
                }

                let timeoutWork = DispatchWorkItem {
                    if proc.isRunning {
                        let pid = proc.processIdentifier
                        proc.terminate()
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                            if proc.isRunning && pid > 1 {
                                Darwin.kill(pid, SIGKILL)
                            }
                        }
                    }
                    resumeOnce(nil)
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 18, execute: timeoutWork)

                do {
                    try proc.run()
                    let data = (try? stdout.fileHandleForReading.readToEnd()) ?? Data()
                    try? stdout.fileHandleForReading.close()
                    proc.waitUntilExit()
                    timeoutWork.cancel()
                    if proc.terminationStatus == 0, !data.isEmpty {
                        if let start = data.firstIndex(of: UInt8(ascii: "{")) {
                            resumeOnce(Data(data[start...]))
                            return
                        }
                        resumeOnce(data)
                        return
                    }
                } catch {
                    timeoutWork.cancel()
                }
                resumeOnce(nil)
            }
        }
    }
}
