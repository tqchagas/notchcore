import Foundation
import NotchCoreKit

public struct FileCheckpoint: Codable, Equatable, Sendable {
    public var inode: UInt64
    public var offset: UInt64
    public var trailingBytes: Data

    public init(inode: UInt64, offset: UInt64, trailingBuffer: String = "") {
        self.inode = inode
        self.offset = offset
        self.trailingBytes = Data(trailingBuffer.utf8)
    }

    public init(inode: UInt64, offset: UInt64, trailingBytes: Data) {
        self.inode = inode
        self.offset = offset
        self.trailingBytes = trailingBytes
    }
}

public final class IncrementalJSONLTailer: @unchecked Sendable {
    private let lock = NSLock()
    private var checkpoints: [String: FileCheckpoint] = [:]

    public init(checkpoints: [String: FileCheckpoint] = [:]) {
        self.checkpoints = checkpoints
    }

    public func pruneMissingFiles() {
        lock.lock()
        let keys = Array(checkpoints.keys)
        lock.unlock()

        let missing = keys.filter { !FileManager.default.fileExists(atPath: $0) }
        guard !missing.isEmpty else { return }

        lock.lock()
        for path in missing {
            checkpoints.removeValue(forKey: path)
        }
        lock.unlock()
    }

    public func readNewRecords(from fileURL: URL) -> [TokenUsageRecord] {
        let path = fileURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let fileSize = (attrs[.size] as? NSNumber)?.uint64Value else {
            return []
        }
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0

        lock.lock()
        var cp = checkpoints[path] ?? FileCheckpoint(inode: inode, offset: 0, trailingBytes: Data())
        lock.unlock()

        if cp.inode != inode || fileSize < cp.offset {
            cp = FileCheckpoint(inode: inode, offset: 0, trailingBytes: Data())
        }

        guard fileSize > cp.offset,
              let handle = try? FileHandle(forReadingFrom: fileURL) else {
            lock.lock()
            checkpoints[path] = cp
            lock.unlock()
            return []
        }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: cp.offset)
            let data = try handle.readToEnd() ?? Data()
            cp.offset += UInt64(data.count)

            var combined = cp.trailingBytes
            combined.append(data)

            // Split on raw UTF-8 newline byte (0x0A) BEFORE decoding so split multi-byte UTF-8
            // sequences at EOF or a single corrupt byte never drop an entire batch of lines.
            var records: [TokenUsageRecord] = []
            var cursor = combined.startIndex
            let newline = UInt8(ascii: "\n")

            while let nlIdx = combined[cursor...].firstIndex(of: newline) {
                let lineData = combined[cursor..<nlIdx]
                cursor = combined.index(after: nlIdx)
                guard !lineData.isEmpty else { continue }
                let line = String(decoding: lineData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty, let record = JSONLUsageParser.parseLine(line) {
                    records.append(record)
                }
            }

            cp.trailingBytes = cursor < combined.endIndex ? Data(combined[cursor...]) : Data()

            lock.lock()
            checkpoints[path] = cp
            lock.unlock()
            return records
        } catch {
            return []
        }
    }
}
