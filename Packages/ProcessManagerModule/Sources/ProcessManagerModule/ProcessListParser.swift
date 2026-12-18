import AppKit
import Darwin
import Foundation

public struct RunningProcessItem: Identifiable, Equatable, Sendable {
    public let id: Int32
    public let pid: Int32
    public let name: String
    public let commandPath: String
    public let cpuPercent: Double
    public let memoryMB: Double
    public let isGUIApp: Bool

    public init(
        pid: Int32,
        name: String,
        commandPath: String,
        cpuPercent: Double,
        memoryMB: Double,
        isGUIApp: Bool = false
    ) {
        self.id = pid
        self.pid = pid
        self.name = name
        self.commandPath = commandPath
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
        self.isGUIApp = isGUIApp
    }

    public var formattedMemory: String {
        if memoryMB >= 1024 {
            return String(format: "%.1f GB", memoryMB / 1024.0)
        }
        return String(format: "%.0f MB", memoryMB)
    }

    public var formattedCPU: String {
        String(format: "%.1f%%", cpuPercent)
    }
}

public enum ProcessSortOrder: String, CaseIterable, Sendable {
    case cpu = "CPU"
    case memory = "Memory"
    case name = "Name"
}

public enum ProcessListParser {
    /// Parses output of `/bin/ps -Aceo pid=,%cpu=,rss=,comm=` into `RunningProcessItem` values.
    public static func parse(
        psOutput: String,
        guiAppPIDs: Set<Int32> = [],
        guiAppNames: [Int32: String] = [:],
        excludingPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> [RunningProcessItem] {
        var result: [RunningProcessItem] = []

        for rawLine in psOutput.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            // Format: "<pid> <%cpu> <rss_kb> <command path...>"
            let parts = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count == 4,
                  let pid = Int32(parts[0]),
                  pid != excludingPID,
                  pid > 1,
                  let cpu = Double(parts[1].replacingOccurrences(of: ",", with: ".")),
                  let rssKB = Double(parts[2]) else {
                continue
            }

            let commandPath = String(parts[3]).trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = URL(fileURLWithPath: commandPath).lastPathComponent
            let name = guiAppNames[pid] ?? (fallbackName.isEmpty ? commandPath : fallbackName)

            result.append(RunningProcessItem(
                pid: pid,
                name: name,
                commandPath: commandPath,
                cpuPercent: max(0, cpu),
                memoryMB: max(0, rssKB / 1024.0),
                isGUIApp: guiAppPIDs.contains(pid)
            ))
        }

        return result
    }

    public static func sort(_ items: [RunningProcessItem], by order: ProcessSortOrder) -> [RunningProcessItem] {
        items.sorted { lhs, rhs in
            switch order {
            case .cpu:
                if abs(lhs.cpuPercent - rhs.cpuPercent) > 0.05 { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.memoryMB > rhs.memoryMB
            case .memory:
                if abs(lhs.memoryMB - rhs.memoryMB) > 0.5 { return lhs.memoryMB > rhs.memoryMB }
                return lhs.cpuPercent > rhs.cpuPercent
            case .name:
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }
}
