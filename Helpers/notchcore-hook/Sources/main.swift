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
    private static let maxStdinBytes = 1_048_576
    private static let requestTimeoutMs: Int32 = 115_000

    static func main() {
        signal(SIGPIPE, SIG_IGN)

        let args = Array(CommandLine.arguments.dropFirst())
        guard let source = args.first else {
            exit(0)
        }

        var event = "event"
        var explicitMode: String?
        var payload: [String: String] = [:]
        var positionalTail: [String] = []
        var chainArgs: [String] = []

        var i = 1
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--event":
                if i + 1 < args.count { event = args[i + 1]; i += 2 } else { i += 1 }
            case "--mode":
                if i + 1 < args.count { explicitMode = args[i + 1]; i += 2 } else { i += 1 }
            case "--cmd":
                if i + 1 < args.count { payload["cmd"] = args[i + 1]; i += 2 } else { i += 1 }
            case "--exit":
                if i + 1 < args.count { payload["exit"] = args[i + 1]; i += 2 } else { i += 1 }
            case "--pid":
                if i + 1 < args.count { payload["pid"] = args[i + 1]; i += 2 } else { i += 1 }
            case "--seq":
                if i + 1 < args.count { payload["seq"] = args[i + 1]; i += 2 } else { i += 1 }
            case "--chain-arg":
                if i + 1 < args.count { chainArgs.append(args[i + 1]); i += 2 } else { i += 1 }
            default:
                positionalTail.append(arg)
                i += 1
            }
        }

        let mode = explicitMode ?? (isBlockingEvent(source: source, event: event) ? "request" : "event")
        let correlationId = mode == "request" ? UUID().uuidString : nil

        // Codex CLI passes the notify JSON payload as a trailing positional argument.
        if source == "codex", let rawArg = positionalTail.last?.trimmingCharacters(in: .whitespacesAndNewlines), !rawArg.isEmpty {
            payload["raw"] = rawArg
        }

        // Read stdin with a short poll timeout so an inherited non-closing pipe never hangs the hook.
        if source != "shell" && payload["raw"] == nil && isatty(STDIN_FILENO) == 0 {
            if let stdinData = readStdinNonBlocking(initialTimeoutMs: 50, maxBytes: maxStdinBytes),
               let raw = String(data: stdinData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                payload["raw"] = raw
            }
        }

        let socketPath = defaultSocketPath()
        guard let fd = connectWithTimeout(path: socketPath, timeoutMs: 250) else {
            runChainedCommandIfNeeded(chainArgs: chainArgs, trailingArgs: positionalTail)
            failSafeExit(source: source, event: event)
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let envelope = HookEnvelope(
            source: source,
            event: event,
            mode: mode,
            correlationId: correlationId,
            payload: payload
        )

        guard var encoded = try? JSONEncoder().encode(envelope) else {
            runChainedCommandIfNeeded(chainArgs: chainArgs, trailingArgs: positionalTail)
            failSafeExit(source: source, event: event)
        }
        encoded.append(UInt8(ascii: "\n"))

        let wrote = encoded.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            var sent = 0
            while sent < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: sent), rawBuffer.count - sent)
                if n > 0 {
                    sent += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if poll(&pfd, 1, 250) <= 0 { return false }
                } else {
                    return false
                }
            }
            return true
        }

        guard wrote else {
            runChainedCommandIfNeeded(chainArgs: chainArgs, trailingArgs: positionalTail)
            failSafeExit(source: source, event: event)
        }

        if mode == "request" {
            let responseData = readLineWithTimeout(fd: fd, timeoutMs: requestTimeoutMs)
            if let line = String(data: responseData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !line.isEmpty {
                FileHandle.standardOutput.write(Data((line + "\n").utf8))
            } else {
                failSafeExit(source: source, event: event)
            }
        } else if source == "antigravity" {
            FileHandle.standardOutput.write(Data("{}\n".utf8))
        }

        runChainedCommandIfNeeded(chainArgs: chainArgs, trailingArgs: positionalTail)
    }

    private static func runChainedCommandIfNeeded(chainArgs: [String], trailingArgs: [String]) {
        guard let executable = chainArgs.first, !executable.isEmpty else { return }
        let proc = Process()
        if executable.hasPrefix("/") {
            guard FileManager.default.isExecutableFile(atPath: executable) else { return }
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = Array(chainArgs.dropFirst()) + trailingArgs
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = chainArgs + trailingArgs
        }
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    private static func failSafeExit(source: String, event: String) -> Never {
        // Fail-safe: never block or break user's CLI / shell if NotchCore is closed or unresponsive.
        if source == "antigravity" {
            if event == "PreToolUse" {
                FileHandle.standardOutput.write(Data("{\"decision\":\"allow\"}\n".utf8))
            } else {
                FileHandle.standardOutput.write(Data("{}\n".utf8))
            }
        }
        exit(0)
    }

    private static func readStdinNonBlocking(initialTimeoutMs: Int32, maxBytes: Int) -> Data? {
        let origFlags = fcntl(STDIN_FILENO, F_GETFL, 0)
        if origFlags >= 0 {
            _ = fcntl(STDIN_FILENO, F_SETFL, origFlags | O_NONBLOCK)
        }
        defer {
            if origFlags >= 0 {
                _ = fcntl(STDIN_FILENO, F_SETFL, origFlags)
            }
        }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        var timeoutMs = initialTimeoutMs

        while data.count < maxBytes {
            var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let res = poll(&pfd, 1, timeoutMs)
            if res < 0 {
                if errno == EINTR { continue }
                break
            }
            if res == 0 {
                break
            }
            let n = Darwin.read(STDIN_FILENO, &buf, min(buf.count, maxBytes - data.count))
            if n > 0 {
                data.append(contentsOf: buf[0..<n])
                timeoutMs = 20
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        return data.isEmpty ? nil : data
    }

    private static func readLineWithTimeout(fd: Int32, timeoutMs: Int32) -> Data {
        var responseData = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)

        while true {
            let remainingMs = Int32(max(0, deadline.timeIntervalSinceNow * 1000.0))
            if remainingMs <= 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let res = poll(&pfd, 1, remainingMs)
            if res < 0 {
                if errno == EINTR { continue }
                break
            }
            if res == 0 {
                break
            }
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                responseData.append(contentsOf: buf[0..<n])
                if responseData.contains(UInt8(ascii: "\n")) || responseData.count >= maxStdinBytes {
                    break
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        return responseData
    }

    private static func isBlockingEvent(source: String, event: String) -> Bool {
        if (source == "claude" || source == "codex") && (event == "PermissionRequest" || event == "AskUserQuestion") {
            return true
        }
        if source == "antigravity" && event == "PreToolUse" {
            return true
        }
        return false
    }

    private static func defaultSocketPath() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("NotchCore/ipc.sock").path
    }

    private static func connectWithTimeout(path: String, timeoutMs: Int32) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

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
