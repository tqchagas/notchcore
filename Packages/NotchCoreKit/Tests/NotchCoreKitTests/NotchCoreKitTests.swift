import Darwin
import Foundation
import Testing
@testable import NotchCoreKit

@Suite("NotchCoreKit Tests")
struct NotchCoreKitTests {
    @Test("LiveActivityCoordinator ranks by priority and caps visible slots")
    @MainActor
    func coordinatorPriorityAndSlotCap() {
        let coordinator = LiveActivityCoordinator(maxVisibleSlots: 2)
        let now = Date()

        coordinator.updateActivities([
            LiveActivityItem(id: "m1", moduleID: "nowplaying", title: "Track", iconSystemName: "music.note", priority: .media, createdAt: now),
            LiveActivityItem(id: "s1", moduleID: "shell", title: "cargo build", iconSystemName: "terminal", priority: .runningShell, createdAt: now)
        ], for: "group1", now: now)

        coordinator.updateActivities([
            LiveActivityItem(id: "a1", moduleID: "agent", title: "Allow bash?", iconSystemName: "exclamationmark.shield", priority: .criticalApproval, createdAt: now)
        ], for: "agent", now: now)

        #expect(coordinator.visibleActivities.map(\.id) == ["a1", "s1"])
    }

    @Test("LiveActivityCoordinator prunes expired activities")
    @MainActor
    func coordinatorPrunesExpired() {
        let coordinator = LiveActivityCoordinator(maxVisibleSlots: 3)
        let now = Date()
        coordinator.updateActivities([
            LiveActivityItem(id: "exp", moduleID: "shell", title: "Done", iconSystemName: "checkmark", priority: .runningShell, expiresAt: now.addingTimeInterval(-1), createdAt: now),
            LiveActivityItem(id: "live", moduleID: "media", title: "Song", iconSystemName: "music.note", priority: .media, createdAt: now)
        ], for: "mix", now: now)

        #expect(coordinator.visibleActivities.map(\.id) == ["live"])
    }

    @Test("ModelPricingCatalog computes token costs accurately")
    func pricingCatalogCost() {
        let catalog = ModelPricingCatalog.default
        let record = TokenUsageRecord(
            model: "claude-sonnet-4-20250514",
            inputTokens: 1_000_000,
            outputTokens: 500_000,
            cacheReadTokens: 1_000_000,
            cacheWriteTokens: 0
        )
        // 3.0 + 7.5 + 0.3 = 10.8
        let cost = catalog.costUSD(for: record)
        #expect(abs(cost - 10.8) < 0.0001)

        // Specific prefixes match before shorter prefixes
        let miniPricing = catalog.pricing(for: "gpt-4o-mini-2024-07-18")
        #expect(abs(miniPricing.inputPerMillionUSD - 0.15) < 0.0001)
        let codexPricing = catalog.pricing(for: "gpt-5-codex")
        #expect(abs(codexPricing.inputPerMillionUSD - 1.5) < 0.0001)
    }

    @Test("LiveActivityCoordinator automatically removes activities after expiresAt")
    @MainActor
    func coordinatorAutoExpires() async {
        let coordinator = LiveActivityCoordinator(maxVisibleSlots: 3)
        let now = Date()
        coordinator.updateActivities([
            LiveActivityItem(id: "short", moduleID: "shell", title: "Done", iconSystemName: "checkmark", priority: .runningShell, expiresAt: now.addingTimeInterval(0.12), createdAt: now)
        ], for: "shell", now: now)
        #expect(coordinator.visibleActivities.map(\.id) == ["short"])

        try? await Task.sleep(for: .milliseconds(250))
        #expect(coordinator.visibleActivities.isEmpty)
    }

    @Test("JSONLUsageParser handles Claude, Codex, and malformed lines")
    func jsonlUsageParser() {
        let claudeLine = #"{"timestamp":"2026-12-18T14:00:00Z","message":{"model":"claude-sonnet-4","usage":{"input_tokens":120,"output_tokens":45,"cache_read_input_tokens":300,"cache_creation_input_tokens":10}}}"#
        let claudeRecord = JSONLUsageParser.parseLine(claudeLine)
        #expect(claudeRecord?.model == "claude-sonnet-4")
        #expect(claudeRecord?.inputTokens == 120)
        #expect(claudeRecord?.outputTokens == 45)
        #expect(claudeRecord?.cacheReadTokens == 300)
        #expect(claudeRecord?.cacheWriteTokens == 10)

        let codexLine = #"{"timestamp":"2026-12-18T14:01:00Z","model":"gpt-5-codex","usage":{"input_tokens":200,"output_tokens":50,"cached_input_tokens":80}}"#
        let codexRecord = JSONLUsageParser.parseLine(codexLine)
        #expect(codexRecord?.model == "gpt-5-codex")
        #expect(codexRecord?.inputTokens == 200)
        #expect(codexRecord?.cacheReadTokens == 80)

        let codexRolloutLine = #"{"timestamp":"2026-12-17T17:59:10.701Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":223165,"cached_input_tokens":222982,"cache_write_input_tokens":0,"output_tokens":55}}}}"#
        let codexRolloutRecord = JSONLUsageParser.parseLine(codexRolloutLine)
        #expect(codexRolloutRecord?.inputTokens == 183)
        #expect(codexRolloutRecord?.cacheReadTokens == 222982)
        #expect(codexRolloutRecord?.outputTokens == 55)

        #expect(JSONLUsageParser.parseLine("{broken json") == nil)
        #expect(JSONLUsageParser.parseLine(#"{"type":"ping"}"#) == nil)
    }

    @Test("LocalIPCBroker handles request/response and EOF disconnect")
    func ipcBrokerRequestResponseAndEOF() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sockURL = tempDir.appendingPathComponent("test.sock")
        let broker = LocalIPCBroker(socketURL: sockURL)
        try await broker.start()

        let stream = await broker.events()

        // Connect raw client 1: request/response
        let fd1 = try connectUnixSocket(path: sockURL.path)
        let req = IPCEnvelope(source: "claude", event: "PermissionRequest", mode: .request, correlationId: "cid-1", payload: ["tool": "Bash"])
        let reqData = try JSONEncoder().encode(req) + Data([UInt8(ascii: "\n")])
        _ = reqData.withUnsafeBytes { Darwin.write(fd1, $0.baseAddress!, $0.count) }

        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        guard case .envelope(let received)? = first else {
            Issue.record("Expected envelope")
            close(fd1)
            await broker.stop()
            return
        }
        #expect(received.correlationId == "cid-1")

        let reply = Data(#"{"decision":"allow"}"#.utf8)
        await broker.sendResponse(reply, for: "cid-1")

        var buf = [UInt8](repeating: 0, count: 256)
        let readCount = Darwin.read(fd1, &buf, buf.count)
        let replyStr = String(bytes: buf[0..<max(0, readCount)], encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(replyStr == #"{"decision":"allow"}"#)
        close(fd1)

        // Connect raw client 2: disconnect before response -> emits clientDisconnected
        let fd2 = try connectUnixSocket(path: sockURL.path)
        let req2 = IPCEnvelope(source: "claude", event: "PermissionRequest", mode: .request, correlationId: "cid-2")
        let req2Data = try JSONEncoder().encode(req2) + Data([UInt8(ascii: "\n")])
        _ = req2Data.withUnsafeBytes { Darwin.write(fd2, $0.baseAddress!, $0.count) }

        _ = await iterator.next() // envelope cid-2
        close(fd2)

        let disconnectEvent = await iterator.next()
        if case .clientDisconnected(let cid)? = disconnectEvent {
            #expect(cid == "cid-2")
        } else {
            Issue.record("Expected clientDisconnected for cid-2")
        }

        await broker.stop()
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func connectUnixSocket(path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
            bytes.withUnsafeBytes { srcPtr in
                rawPtr.copyMemory(from: srcPtr)
            }
        }
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if res != 0 {
            close(fd)
            throw POSIXError(.ECONNREFUSED)
        }
        return fd
    }
}
