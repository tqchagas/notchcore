import Foundation
import NotchCoreKit
import Testing
@testable import AIUsageModule

@Suite("AIUsageModule Tests")
struct AIUsageModuleTests {
    @Test("IncrementalJSONLTailer reads appended chunks, buffers partial lines, and handles rotation")
    func incrementalTailer() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("session.jsonl")
        let tailer = IncrementalJSONLTailer()

        let line1 = #"{"timestamp":"2026-12-18T14:00:00Z","message":{"model":"claude-sonnet-4","usage":{"input_tokens":100,"output_tokens":50}}}"# + "\n"
        let partial = #"{"timestamp":"2026-12-18T14:01:00Z","message":{"model":"claude-sonnet-4","#
        try (line1 + partial).write(to: fileURL, atomically: true, encoding: .utf8)

        let firstRead = tailer.readNewRecords(from: fileURL)
        #expect(firstRead.count == 1)
        #expect(firstRead.first?.inputTokens == 100)

        let rest = #""usage":{"input_tokens":200,"output_tokens":25}}}"# + "\n"
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(rest.utf8))
        try handle.close()

        let secondRead = tailer.readNewRecords(from: fileURL)
        #expect(secondRead.count == 1)
        #expect(secondRead.first?.inputTokens == 200)

        // Truncate/rotate file -> resets offset
        let rotated = #"{"timestamp":"2026-12-18T14:02:00Z","message":{"model":"claude-sonnet-4","usage":{"input_tokens":30,"output_tokens":10}}}"# + "\n"
        try rotated.write(to: fileURL, atomically: true, encoding: .utf8)

        let thirdRead = tailer.readNewRecords(from: fileURL)
        #expect(thirdRead.count == 1)
        #expect(thirdRead.first?.inputTokens == 30)
    }

    @Test("CodexUsageProvider parses live wham/usage response and local rollout rate_limits")
    func codexRateLimitsParsing() {
        let whamJSON = Data(#"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":29,"limit_window_seconds":18000,"reset_at":1797630554},"secondary_window":{"used_percent":7,"limit_window_seconds":604800,"reset_at":1798196409}}}"#.utf8)
        let parsedLive = CodexUsageProvider.parseWhamUsageResponse(whamJSON)
        #expect(parsedLive?.planType == "plus")
        #expect(parsedLive?.primary?.usedPercent == 29)
        #expect(parsedLive?.secondary?.usedPercent == 7)

        let rolloutLine = #"{"timestamp":"2026-12-17T17:59:10.701Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"plan_type":"plus","primary":{"used_percent":4.0,"window_minutes":300,"resets_at":1797547541},"secondary":{"used_percent":93.0,"window_minutes":10080,"resets_at":1797678014}}}}"#
        let parsedLocal = CodexUsageProvider.parseRolloutRateLimitsLine(rolloutLine)
        #expect(parsedLocal?.planType == "plus")
        #expect(parsedLocal?.primary?.usedPercent == 4.0)
        #expect(parsedLocal?.secondary?.usedPercent == 93.0)
    }

    @Test("AntigravityUsageParser parses official agy usage --json output")
    func antigravityCLIUsageParsing() throws {
        let json = Data(#"""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {"id": "gemini-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 0.19, "reset_time": "2026-12-21T17:33:54Z"},
                    {"id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 0.45, "reset_time": "2026-12-19T00:33:45Z"}
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {"id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 0.0, "reset_time": "2026-12-20T14:36:39Z"},
                    {"id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h", "disabled": true, "remaining_fraction": 1.0}
                  ]
                }
              ]
            }
          }
        }
        """#.utf8)
        let now = try Date("2026-12-18T21:52:00Z", strategy: .iso8601)
        let parsed = AntigravityUsageParser.parseCLIJSON(json, now: now)
        #expect(parsed != nil)
        #expect(abs((parsed?.primaryUsedRatio ?? 0) - 0.55) < 0.001)
        #expect(parsed?.primaryLabel == "Gemini 5h")
        #expect(abs((parsed?.secondaryUsedRatio ?? 0) - 0.81) < 0.001)
        #expect(parsed?.secondaryLabel == "Gemini 7d")
        #expect(parsed?.extraBuckets.count == 2)
        #expect(parsed?.extraBuckets.first?.usedRatio == 1.0)
        // Fractional-second ISO-8601 reset countdown parses cleanly
        #expect(AntigravityUsageParser.formatResetCountdown("2026-12-19T00:33:45.123Z", now: now) == "2h 41m")
    }

    @Test("IncrementalJSONLTailer handles multi-byte UTF-8 split across chunk boundary")
    func tailerMultiByteSplit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("utf8.jsonl")
        let fullLine = #"{"timestamp":"2026-12-18T14:00:00Z","note":"🚀","message":{"model":"claude-sonnet-4","usage":{"input_tokens":42,"output_tokens":8}}}"# + "\n"
        let bytes = Data(fullLine.utf8)
        // Split right in the middle of the 4-byte emoji UTF-8 sequence
        let emojiStart = try #require(bytes.firstIndex(of: 0xF0))
        let firstHalf = bytes[..<(emojiStart + 2)]
        let secondHalf = bytes[(emojiStart + 2)...]

        try firstHalf.write(to: fileURL)
        let tailer = IncrementalJSONLTailer()
        #expect(tailer.readNewRecords(from: fileURL).isEmpty)

        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: secondHalf)
        try handle.close()

        let parsed = tailer.readNewRecords(from: fileURL)
        #expect(parsed.count == 1)
        #expect(parsed.first?.inputTokens == 42)
    }
}
