import Foundation

public enum JSONLUsageParser {
    /// Parses a single JSONL line from Claude Code or Codex logs into a `TokenUsageRecord`.
    /// Returns `nil` for non-usage lines or malformed JSON without throwing.
    public static func parseLine(_ line: String) -> TokenUsageRecord? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let timestamp = parseTimestamp(json["timestamp"] as? String) ?? Date()

        // Claude Code format: { "timestamp": "...", "message": { "model": "...", "usage": { ... } } }
        if let message = json["message"] as? [String: Any],
           let usage = message["usage"] as? [String: Any] {
            let model = (message["model"] as? String) ?? (json["model"] as? String) ?? "claude-sonnet-4"
            return TokenUsageRecord(
                timestamp: timestamp,
                model: model,
                inputTokens: usage["input_tokens"] as? Int ?? 0,
                outputTokens: usage["output_tokens"] as? Int ?? 0,
                cacheReadTokens: usage["cache_read_input_tokens"] as? Int ?? 0,
                cacheWriteTokens: usage["cache_creation_input_tokens"] as? Int ?? 0
            )
        }

        // Codex CLI rollout format: { "timestamp": "...", "type": "event_msg", "payload": { "type": "token_count", "info": { "last_token_usage": { ... } } } }
        if json["type"] as? String == "event_msg",
           let payload = json["payload"] as? [String: Any],
           payload["type"] as? String == "token_count",
           let info = payload["info"] as? [String: Any],
           let lastUsage = info["last_token_usage"] as? [String: Any] {
            let model = (info["model"] as? String) ?? (payload["model"] as? String) ?? "codex"
            let input = lastUsage["input_tokens"] as? Int ?? 0
            let cached = lastUsage["cached_input_tokens"] as? Int ?? 0
            let cacheWrite = lastUsage["cache_write_input_tokens"] as? Int ?? 0
            let output = lastUsage["output_tokens"] as? Int ?? 0
            return TokenUsageRecord(
                timestamp: timestamp,
                model: model,
                inputTokens: max(0, input - cached),
                outputTokens: output,
                cacheReadTokens: cached,
                cacheWriteTokens: cacheWrite
            )
        }

        // Generic Codex / OpenAI format: { "timestamp": "...", "model": "...", "usage": { "input_tokens": ..., "output_tokens": ... } }
        if let usage = json["usage"] as? [String: Any] {
            let model = (json["model"] as? String) ?? "codex"
            let cached = (usage["cached_input_tokens"] as? Int)
                ?? ((usage["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int)
                ?? 0
            return TokenUsageRecord(
                timestamp: timestamp,
                model: model,
                inputTokens: usage["input_tokens"] as? Int ?? (usage["prompt_tokens"] as? Int ?? 0),
                outputTokens: usage["output_tokens"] as? Int ?? (usage["completion_tokens"] as? Int ?? 0),
                cacheReadTokens: cached,
                cacheWriteTokens: 0
            )
        }

        return nil
    }

    private static func parseTimestamp(_ value: String?) -> Date? {
        guard let value else { return nil }
        if let date = try? Date(value, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)) {
            return date
        }
        return try? Date(value, strategy: .iso8601)
    }
}
