import Foundation
import NotchCoreKit

public struct FileCheckpoint: Codable, Equatable, Sendable {
    public var inode: UInt64
    public var offset: UInt64
    public var trailingBuffer: String

    public init(inode: UInt64, offset: UInt64, trailingBuffer: String = "") {
        self.inode = inode
        self.offset = offset
        self.trailingBuffer = trailingBuffer
    }
}

public final class IncrementalJSONLTailer: @unchecked Sendable {
    private var checkpoints: [String: FileCheckpoint] = [:]

    public init(checkpoints: [String: FileCheckpoint] = [:]) {
        self.checkpoints = checkpoints
    }

    public func readNewRecords(from fileURL: URL) -> [TokenUsageRecord] {
        let path = fileURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let fileSize = (attrs[.size] as? NSNumber)?.uint64Value else {
            return []
        }
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0

        var cp = checkpoints[path] ?? FileCheckpoint(inode: inode, offset: 0, trailingBuffer: "")
        if cp.inode != inode || fileSize < cp.offset {
            cp = FileCheckpoint(inode: inode, offset: 0, trailingBuffer: "")
        }

        guard fileSize > cp.offset,
              let handle = try? FileHandle(forReadingFrom: fileURL) else {
            checkpoints[path] = cp
            return []
        }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: cp.offset)
            let data = try handle.readToEnd() ?? Data()
            cp.offset += UInt64(data.count)

            let chunk = String(data: data, encoding: .utf8) ?? ""
            let combined = cp.trailingBuffer + chunk

            var lines = combined.components(separatedBy: "\n")
            if !combined.hasSuffix("\n") {
                cp.trailingBuffer = lines.popLast() ?? ""
            } else {
                cp.trailingBuffer = ""
            }

            checkpoints[path] = cp
            return lines.compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return JSONLUsageParser.parseLine(trimmed)
            }
        } catch {
            return []
        }
    }
}
