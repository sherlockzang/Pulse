import Foundation

/// Read-only parser for Antigravity local `transcript.jsonl` files.
/// Invariant (verified from codex-token-meter `GeminiTokenScanner.swift`):
/// - `input_tokens` EXCLUDES `cache_read_tokens`, so inclusive input = `input_tokens + cache_read_tokens`.
/// - Retains only numeric counters, model, timestamp, and hashed IDs — NEVER prompts or responses.
public struct AntigravityTranscriptParser: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public static func discoverTranscripts(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> (files: [URL], permissionDenied: Bool) {
        let fm = FileManager.default
        let roots = [
            home.appendingPathComponent(".gemini/antigravity/brain"),
            home.appendingPathComponent(".gemini/antigravity-ide/brain"),
            home.appendingPathComponent(".gemini/antigravity-cli/brain")
        ]
        var files: [URL] = []
        var sawPermissionDenied = false
        for root in roots {
            guard fm.fileExists(atPath: root.path) else { continue }
            do {
                let entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                for entry in entries {
                    let transcript = entry.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                    if fm.fileExists(atPath: transcript.path) {
                        files.append(transcript)
                    }
                }
            } catch let err as NSError {
                if err.domain == NSCocoaErrorDomain && (err.code == NSFileReadNoPermissionError || err.code == 257) {
                    sawPermissionDenied = true
                }
            }
        }
        return (files.sorted { $0.path < $1.path }, sawPermissionDenied)
    }

    public func parseTranscript(data: Data, sessionId: String, projectPath: String? = nil) -> [UsageEvent] {
        var events: [UsageEvent] = []
        var idx = 0
        for line in data.split(separator: 0x0A) {
            idx += 1
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            let kind = (obj["type"] as? String ?? "").uppercased()
            guard kind == "PLANNER_RESPONSE" || kind == "CHECKPOINT" || obj["usage"] != nil else { continue }
            guard let ts = PulseDateHelpers.parseISO8601(obj["timestamp"] as? String) else { continue }
            let usageDict = (obj["usage"] as? [String: Any]) ?? obj
            let freshIn = int64(usageDict["input_tokens"])
            let cacheRead = int64(usageDict["cache_read_tokens"])
            let out = int64(usageDict["output_tokens"])
            let totalIn = freshIn + cacheRead
            let total = totalIn + out
            guard total > 0 else { continue }
            let model = (obj["model"] as? String ?? usageDict["model"] as? String ?? "gemini-unknown")
            let stepId = (obj["step_id"] as? String) ?? "\(idx)"
            events.append(UsageEvent(
                eventId: "agy:\(sessionId):\(stepId)",
                provider: .antigravity,
                accountHash: "default",
                sourceKind: "antigravity_transcript",
                sessionId: sessionId,
                turnId: stepId,
                projectPath: projectPath,
                modelId: model,
                timestamp: ts,
                localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                inputTokens: totalIn,
                cachedInputTokens: cacheRead,
                cacheWriteTokens: 0,
                outputTokens: out,
                reasoningOutputTokens: 0,
                totalTokens: total,
                reasoningIncludedInOutput: false,
                actualCostUSD: nil,
                isAPIBilled: false
            ))
        }
        return events
    }

    private func int64(_ value: Any?) -> Int64 {
        (value as? NSNumber).map { max(0, $0.int64Value) } ?? 0
    }
}

/// Read-only parser for Claude Code local JSONL logs (`~/.claude/projects/**/*.jsonl`).
/// Deduplicates partial/final assistant snapshots by message ID, retaining the largest token count.
public struct ClaudeJSONLParser: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public func parse(data: Data, sessionId: String, projectPath: String? = nil) -> [UsageEvent] {
        var bestByMessageId: [String: UsageEvent] = [:]
        var idx = 0
        for line in data.split(separator: 0x0A) {
            idx += 1
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  (obj["type"] as? String) == "assistant",
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any],
                  let ts = PulseDateHelpers.parseISO8601(obj["timestamp"] as? String) else { continue }
            let msgId = (msg["id"] as? String) ?? "\(sessionId):\(idx)"
            let model = (msg["model"] as? String) ?? "claude-unknown"
            let rawIn = int64(usage["input_tokens"])
            let cacheRead = int64(usage["cache_read_input_tokens"])
            let cacheWrite = int64(usage["cache_creation_input_tokens"])
            let out = int64(usage["output_tokens"])
            let inclusiveIn = rawIn + cacheRead + cacheWrite
            let total = inclusiveIn + out
            guard total > 0 else { continue }
            let cwd = (obj["cwd"] as? String) ?? projectPath
            let ev = UsageEvent(
                eventId: "claude:msg:\(msgId)",
                provider: .claude,
                accountHash: "default",
                sourceKind: "claude_jsonl",
                sessionId: sessionId,
                turnId: nil,
                projectPath: cwd,
                modelId: model,
                timestamp: ts,
                localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                inputTokens: inclusiveIn,
                cachedInputTokens: cacheRead,
                cacheWriteTokens: cacheWrite,
                outputTokens: out,
                reasoningOutputTokens: 0,
                totalTokens: total,
                reasoningIncludedInOutput: false,
                actualCostUSD: nil,
                isAPIBilled: false
            )
            if let existing = bestByMessageId[msgId] {
                if ev.totalTokens >= existing.totalTokens {
                    bestByMessageId[msgId] = ev
                }
            } else {
                bestByMessageId[msgId] = ev
            }
        }
        return bestByMessageId.values.sorted { $0.timestamp < $1.timestamp }
    }

    private func int64(_ value: Any?) -> Int64 {
        (value as? NSNumber).map { max(0, $0.int64Value) } ?? 0
    }
}
