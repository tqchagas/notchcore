import Darwin
import Foundation

private struct HookEnvelope: Encodable {
    let source: String
    let event: String
    let mode: String
    let correlationId: String?
    let payload: [String: String]
}

struct NotchCoreHookCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let source = args.first else {
            exit(0)
        }

        let event = value(for: "--event", in: args) ?? "event"
        let mode = value(for: "--mode", in: args) ?? (isBlockingEvent(source: source, event: event) ? "request" : "event")
        let correlationId = mode == "request" ? UUID().uuidString : nil

        var payload: [String: String] = [:]
        if let cmd = value(for: "--cmd", in: args) {
            payload["cmd"] = cmd
        }
        if let exitCode = value(for: "--exit", in: args) {
            payload["exit"] = exitCode
        }
        if let pid = value(for: "--pid", in: args) {
            payload["pid"] = pid
        }

        // Read stdin non-blockingly if piped (e.g. Claude Code / Codex hook JSON)
        if isatty(STDIN_FILENO) == 0 {
            let stdinData = FileHandle.standardInput.readDataToEndOfFile()
            if let raw = String(data: stdinData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                payload["raw"] = raw
            }
        }

        let socketPath = defaultSocketPath()
        guard let fd = connectWithTimeout(path: socketPath, timeoutMs: 250) else {
            // Fail-safe: never block or break user's CLI / shell if NotchCore is closed.
            if source == "antigravity" && event == "PreToolUse" {
                FileHandle.standardOutput.write(Data("{\"decision\":\"allow\"}\n".utf8))
            }
            exit(0)
        }
        defer { close(fd) }

        let envelope = HookEnvelope(
            source: source,
            event: event,
            mode: mode,
            correlationId: correlationId,
            payload: payload
        )

        guard var encoded = try? JSONEncoder().encode(envelope) else {
            exit(0)
        }
        encoded.append(UInt8(ascii: "\n"))

        let wrote = encoded.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            var sent = 0
            while sent < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: sent), rawBuffer.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }

        guard wrote else { exit(0) }

        if mode == "request" {
            var responseData = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    responseData.append(contentsOf: buf[0..<n])
                    if responseData.contains(UInt8(ascii: "\n")) {
                        break
                    }
                } else {
                    break
                }
            }
            if let line = String(data: responseData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !line.isEmpty {
                FileHandle.standardOutput.write(Data((line + "\n").utf8))
            } else if source == "antigravity" && event == "PreToolUse" {
                FileHandle.standardOutput.write(Data("{\"decision\":\"allow\"}\n".utf8))
            }
        } else if source == "antigravity" {
            FileHandle.standardOutput.write(Data("{}\n".utf8))
        }
    }

    private static func isBlockingEvent(source: String, event: String) -> Bool {
        if source == "claude" && (event == "PermissionRequest" || event == "AskUserQuestion") {
            return true
        }
        if source == "antigravity" && event == "PreToolUse" {
            return true
        }
        return false
    }

    private static func value(for flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func defaultSocketPath() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("NotchCore/ipc.sock").path
    }

    private static func connectWithTimeout(path: String, timeoutMs: Int32) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count <= maxLen else {
            close(fd)
            return nil
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
            bytes.withUnsafeBytes { srcPtr in
                rawPtr.copyMemory(from: srcPtr)
            }
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        if res == 0 {
            _ = fcntl(fd, F_SETFL, flags)
            return fd
        }

        if errno != EINPROGRESS {
            close(fd)
            return nil
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollRes = poll(&pfd, 1, timeoutMs)
        guard pollRes > 0, (pfd.revents & Int16(POLLOUT)) != 0 else {
            close(fd)
            return nil
        }

        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len)
        guard soError == 0 else {
            close(fd)
            return nil
        }

        _ = fcntl(fd, F_SETFL, flags)
        return fd
    }
}

NotchCoreHookCLI.main()
