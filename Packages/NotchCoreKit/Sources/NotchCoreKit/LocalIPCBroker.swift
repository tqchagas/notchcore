import Darwin
import Foundation

public struct IPCEnvelope: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable {
        case event
        case request
    }

    public let source: String
    public let event: String
    public let mode: Mode
    public let correlationId: String?
    public let payload: [String: String]

    public init(
        source: String,
        event: String,
        mode: Mode = .event,
        correlationId: String? = nil,
        payload: [String: String] = [:]
    ) {
        self.source = source
        self.event = event
        self.mode = mode
        self.correlationId = correlationId
        self.payload = payload
    }
}

public enum IPCBrokerEvent: Sendable {
    case envelope(IPCEnvelope)
    case clientDisconnected(correlationId: String)
}

public actor LocalIPCBroker {
    public let socketURL: URL
    private static let maxReadBufferBytes = 1_048_576
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let ioQueue = DispatchQueue(label: "com.notchcore.ipc", qos: .userInitiated)
    private var activeConnections: [ObjectIdentifier: ClientConnection] = [:]
    private var pendingClients: [String: ClientConnection] = [:]
    private var continuations: [UUID: AsyncStream<IPCBrokerEvent>.Continuation] = [:]

    public init(socketURL: URL = AppBranding.ipcSocketURL) {
        self.socketURL = socketURL
    }

    public func events() -> AsyncStream<IPCBrokerEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            self.continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id: id) }
            }
        }
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    public func start() throws {
        guard serverFD == -1 else { return }

        // Prevent SIGPIPE from terminating the app if a hook peer closes its socket mid-write.
        signal(SIGPIPE, SIG_IGN)

        let parentDir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketURL.path.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            close(fd)
            throw POSIXError(.ENAMETOOLONG)
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
            pathBytes.withUnsafeBytes { srcPtr in
                rawPtr.copyMemory(from: srcPtr)
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        guard bindResult == 0 else {
            let err = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        chmod(socketURL.path, 0o600)

        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        self.serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            var accepted: [Int32] = []
            while true {
                var clientAddr = sockaddr_un()
                var len = socklen_t(MemoryLayout<sockaddr_un>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        accept(fd, sockPtr, &len)
                    }
                }
                if clientFD < 0 {
                    if errno == EINTR { continue }
                    break
                }
                accepted.append(clientFD)
            }
            guard !accepted.isEmpty else { return }
            guard let self else {
                for clientFD in accepted { close(clientFD) }
                return
            }
            Task {
                await self.registerAcceptedClients(accepted)
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        self.acceptSource = source
        NotchLogger.ipc.info("IPC broker listening at \(self.socketURL.path, privacy: .public)")
    }

    public func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        serverFD = -1

        let connections = Array(activeConnections.values)
        activeConnections.removeAll()
        pendingClients.removeAll()
        for conn in connections {
            conn.cancel()
        }

        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()

        unlink(socketURL.path)
    }

    public func sendResponse(_ data: Data, for correlationId: String) {
        guard let conn = pendingClients.removeValue(forKey: correlationId) else { return }
        activeConnections.removeValue(forKey: ObjectIdentifier(conn))
        var frame = data
        if frame.last != UInt8(ascii: "\n") {
            frame.append(UInt8(ascii: "\n"))
        }
        let fd = conn.fd
        frame.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var sent = 0
            while sent < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: sent), rawBuffer.count - sent)
                if n > 0 {
                    sent += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pollRes = poll(&pfd, 1, 200)
                    if pollRes <= 0 { break }
                } else {
                    break
                }
            }
        }
        conn.cancel()
    }

    private func registerAcceptedClients(_ clientFDs: [Int32]) {
        guard serverFD >= 0 else {
            for fd in clientFDs { close(fd) }
            return
        }
        for fd in clientFDs {
            handleClient(fd: fd)
        }
    }

    private func handleClient(fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        let conn = ClientConnection(fd: fd, source: source)
        activeConnections[ObjectIdentifier(conn)] = conn

        source.setEventHandler { [weak self] in
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                if conn.data.count + count > Self.maxReadBufferBytes {
                    conn.cancel()
                    let cid = conn.correlationId
                    let broker = self
                    Task { await broker?.handleDisconnect(conn: conn, correlationId: cid) }
                    return
                }
                conn.data.append(contentsOf: chunk[0..<count])
                while let newlineIndex = conn.data.firstIndex(of: UInt8(ascii: "\n")) {
                    let lineData = conn.data[..<newlineIndex]
                    conn.data.removeSubrange(...newlineIndex)
                    guard !lineData.isEmpty else { continue }
                    if let envelope = try? JSONDecoder().decode(IPCEnvelope.self, from: Data(lineData)) {
                        conn.correlationId = envelope.correlationId
                        let broker = self
                        Task { await broker?.dispatchEnvelope(envelope, conn: conn) }
                    } else {
                        conn.cancel()
                        let cid = conn.correlationId
                        let broker = self
                        Task { await broker?.handleDisconnect(conn: conn, correlationId: cid) }
                        return
                    }
                }
            } else if count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                conn.cancel()
                let cid = conn.correlationId
                let broker = self
                Task { await broker?.handleDisconnect(conn: conn, correlationId: cid) }
            }
        }
        source.setCancelHandler {
            close(fd)
            conn.clearSource()
        }
        source.resume()
    }

    private func dispatchEnvelope(_ envelope: IPCEnvelope, conn: ClientConnection) {
        if envelope.mode == .request, let cid = envelope.correlationId {
            if continuations.isEmpty {
                // No subscribers attached yet; close cleanly so hook fails safe immediately.
                activeConnections.removeValue(forKey: ObjectIdentifier(conn))
                conn.cancel()
                return
            }
            pendingClients[cid] = conn
        } else {
            activeConnections.removeValue(forKey: ObjectIdentifier(conn))
            conn.cancel()
        }

        for continuation in continuations.values {
            continuation.yield(.envelope(envelope))
        }
    }

    private func handleDisconnect(conn: ClientConnection, correlationId: String?) {
        activeConnections.removeValue(forKey: ObjectIdentifier(conn))
        if let cid = correlationId,
           let pending = pendingClients[cid],
           pending === conn {
            pendingClients.removeValue(forKey: cid)
            for continuation in continuations.values {
                continuation.yield(.clientDisconnected(correlationId: cid))
            }
        }
    }
}

private final class ClientConnection: @unchecked Sendable {
    let fd: Int32
    var data = Data()
    var correlationId: String?
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var isCancelled = false

    init(fd: Int32, source: DispatchSourceRead) {
        self.fd = fd
        self.source = source
    }

    func cancel() {
        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            return
        }
        isCancelled = true
        let src = source
        lock.unlock()
        src?.cancel()
    }

    func clearSource() {
        lock.lock()
        source = nil
        lock.unlock()
    }
}
