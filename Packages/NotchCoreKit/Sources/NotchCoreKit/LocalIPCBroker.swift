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
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let ioQueue = DispatchQueue(label: "com.notchcore.ipc", qos: .userInitiated)
    private var pendingClients: [String: Int32] = [:]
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

        let parentDir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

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
            guard let self else { return }
            Task { await self.acceptPendingConnections() }
        }
        source.resume()
        self.acceptSource = source
        NotchLogger.ipc.info("IPC broker listening at \(self.socketURL.path, privacy: .public)")
    }

    public func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        for (_, fd) in pendingClients {
            close(fd)
        }
        pendingClients.removeAll()
        unlink(socketURL.path)
    }

    public func sendResponse(_ data: Data, for correlationId: String) {
        guard let clientFD = pendingClients.removeValue(forKey: correlationId) else { return }
        var frame = data
        if frame.last != UInt8(ascii: "\n") {
            frame.append(UInt8(ascii: "\n"))
        }
        frame.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var sent = 0
            while sent < rawBuffer.count {
                let n = Darwin.write(clientFD, base.advanced(by: sent), rawBuffer.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
        close(clientFD)
    }

    private func acceptPendingConnections() {
        while serverFD >= 0 {
            var clientAddr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(serverFD, sockPtr, &len)
                }
            }
            if clientFD < 0 {
                if errno == EWOULDBLOCK || errno == EAGAIN {
                    break
                }
                break
            }
            handleClient(fd: clientFD)
        }
    }

    private func handleClient(fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        let buffer = ClientReadBuffer()

        source.setEventHandler { [weak self] in
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                buffer.data.append(contentsOf: chunk[0..<count])
                while let newlineIndex = buffer.data.firstIndex(of: UInt8(ascii: "\n")) {
                    let lineData = buffer.data[..<newlineIndex]
                    buffer.data.removeSubrange(...newlineIndex)
                    if !lineData.isEmpty,
                       let envelope = try? JSONDecoder().decode(IPCEnvelope.self, from: Data(lineData)) {
                        buffer.correlationId = envelope.correlationId
                        let broker = self
                        Task { await broker?.dispatchEnvelope(envelope, clientFD: fd, source: source, buffer: buffer) }
                    }
                }
            } else if count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
                source.cancel()
                let cid = buffer.correlationId
                let broker = self
                Task { await broker?.handleDisconnect(clientFD: fd, correlationId: cid) }
            }
        }
        source.resume()
        buffer.source = source
    }

    private func dispatchEnvelope(
        _ envelope: IPCEnvelope,
        clientFD: Int32,
        source: DispatchSourceRead,
        buffer: ClientReadBuffer
    ) {
        if envelope.mode == .request, let cid = envelope.correlationId {
            pendingClients[cid] = clientFD
        } else {
            source.cancel()
            close(clientFD)
        }

        for continuation in continuations.values {
            continuation.yield(.envelope(envelope))
        }
    }

    private func handleDisconnect(clientFD: Int32, correlationId: String?) {
        close(clientFD)
        if let cid = correlationId, pendingClients.removeValue(forKey: cid) != nil {
            for continuation in continuations.values {
                continuation.yield(.clientDisconnected(correlationId: cid))
            }
        }
    }
}

private final class ClientReadBuffer: @unchecked Sendable {
    var data = Data()
    var correlationId: String?
    var source: DispatchSourceRead?
}
