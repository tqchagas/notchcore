import Darwin
import Foundation
import NotchCoreKit
import SwiftUI

public struct SystemMetricsSnapshot: Equatable, Sendable {
    public let cpuPercent: Double
    public let memoryPercent: Double
    public let memoryUsedGB: Double
    public let memoryTotalGB: Double

    public init(cpuPercent: Double = 0, memoryPercent: Double = 0, memoryUsedGB: Double = 0, memoryTotalGB: Double = 0) {
        self.cpuPercent = cpuPercent
        self.memoryPercent = memoryPercent
        self.memoryUsedGB = memoryUsedGB
        self.memoryTotalGB = memoryTotalGB
    }
}

@MainActor
@Observable
public final class SystemStatsModule: HomeCardProvider {
    public let id = "system-stats"
    public let displayName = "System Stats"
    public let iconSystemName = "gauge.with.dots.needle.33percent"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 25
    public let cardSize: HomeCardSize = .compact

    public private(set) var snapshot = SystemMetricsSnapshot()
    public private(set) var memoryHistory: [Double] = []

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var prevCPUTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?

    public init() {}

    public func start() async {
        guard state != .running else { return }
        state = .running
        sampleNow()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                self?.sampleNow()
            }
        }
    }

    public func stop() async {
        pollTask?.cancel()
        pollTask = nil
        state = .stopped
    }

    private func sampleNow() {
        let cpu = readCPUPercent()
        let mem = readMemoryStats()
        snapshot = SystemMetricsSnapshot(
            cpuPercent: cpu,
            memoryPercent: mem.percent,
            memoryUsedGB: mem.usedGB,
            memoryTotalGB: mem.totalGB
        )
        memoryHistory.append(mem.percent)
        if memoryHistory.count > 24 {
            memoryHistory.removeFirst(memoryHistory.count - 24)
        }
    }

    private func readCPUPercent() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return snapshot.cpuPercent }

        let user = info.cpu_ticks.0
        let system = info.cpu_ticks.1
        let idle = info.cpu_ticks.2
        let nice = info.cpu_ticks.3
        defer { prevCPUTicks = (user, system, idle, nice) }

        guard let prev = prevCPUTicks else { return 0 }
        let dUser = Double(user &- prev.user)
        let dSys = Double(system &- prev.system)
        let dIdle = Double(idle &- prev.idle)
        let dNice = Double(nice &- prev.nice)
        let total = dUser + dSys + dIdle + dNice
        guard total > 0 else { return 0 }
        return min(100, max(0, ((dUser + dSys + dNice) / total) * 100.0))
    }

    private func readMemoryStats() -> (percent: Double, usedGB: Double, totalGB: Double) {
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        let totalGB = totalBytes / 1_073_741_824.0

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0, totalGB) }

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = Double(pageSize)
        let usedBytes = Double(vmStats.active_count + vmStats.wire_count + vmStats.compressor_page_count) * page
        let usedGB = min(totalGB, usedBytes / 1_073_741_824.0)
        let pct = totalGB > 0 ? min(100, max(0, (usedGB / totalGB) * 100.0)) : 0
        return (pct, usedGB, totalGB)
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(SystemStatsHomeCardView(module: self))
    }
}

private struct SystemStatsHomeCardView: View {
    let module: SystemStatsModule

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("System", systemImage: "gauge.with.dots.needle.33percent")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)

            HStack(spacing: 14) {
                ringStat(
                    title: "CPU",
                    percent: module.snapshot.cpuPercent,
                    icon: "cpu",
                    color: .orange,
                    subtitle: "Live load"
                )
                ringStat(
                    title: "Memory",
                    percent: module.snapshot.memoryPercent,
                    icon: "memorychip",
                    color: .purple,
                    subtitle: String(format: "%.1f / %.0f GB", module.snapshot.memoryUsedGB, module.snapshot.memoryTotalGB)
                )
            }

            if module.memoryHistory.count >= 2 {
                SparklineView(values: module.memoryHistory, color: .purple)
                    .frame(height: 18)
            }
        }
    }

    private func ringStat(title: String, percent: Double, icon: String, color: Color, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .stroke(color.opacity(0.22), lineWidth: 3.5)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(1, max(0, percent / 100.0))))
                        .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(color)
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 1) {
                    Text("\(Int(round(percent)))%")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Text(subtitle)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SparklineView: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            Path { path in
                guard values.count >= 2 else { return }
                let stepX = geo.size.width / CGFloat(values.count - 1)
                for (i, val) in values.enumerated() {
                    let x = CGFloat(i) * stepX
                    let normalized = CGFloat(min(100, max(0, val)) / 100.0)
                    let y = geo.size.height * (1.0 - normalized)
                    if i == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }
            .stroke(color.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}
