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

    @ObservationIgnored private nonisolated(unsafe) var pollTask: Task<Void, Never>?
    @ObservationIgnored private var prevCPUTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?

    public init() {}

    deinit {
        pollTask?.cancel()
    }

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
        prevCPUTicks = nil
        state = .stopped
    }

    private func sampleNow() {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        let cpu = readCPUPercent(host: host)
        let mem = readMemoryStats(host: host)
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

    private func readCPUPercent(host: host_t) -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(host, HOST_CPU_LOAD_INFO, intPtr, &count)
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

    private func readMemoryStats(host: host_t) -> (percent: Double, usedGB: Double, totalGB: Double) {
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        let totalGB = totalBytes / 1_073_741_824.0

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(host, HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0, totalGB) }

        var pageSize: vm_size_t = 0
        host_page_size(host, &pageSize)
        let page = Double(pageSize)
        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let usedPages = appPages + UInt64(vmStats.wire_count) + UInt64(vmStats.compressor_page_count)
        let usedBytes = Double(usedPages) * page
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
            NotchCardHeader("System", icon: "gauge.with.dots.needle.33percent", tint: NotchTheme.amber)

            Spacer(minLength: 2)

            HStack(spacing: 12) {
                ringStat(
                    title: "CPU",
                    percent: module.snapshot.cpuPercent,
                    icon: "cpu",
                    color: NotchTheme.amber,
                    subtitle: "Live load"
                )
                ringStat(
                    title: "Memory",
                    percent: module.snapshot.memoryPercent,
                    icon: "memorychip",
                    color: NotchTheme.purple,
                    subtitle: String(format: "%.1f / %.0f GB", module.snapshot.memoryUsedGB, module.snapshot.memoryTotalGB)
                )
            }

            if module.memoryHistory.count >= 2 {
                SparklineView(values: module.memoryHistory, color: NotchTheme.purple)
                    .frame(height: 24)
            }
        }
    }

    private func ringStat(title: String, percent: Double, icon: String, color: Color, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .stroke(color.opacity(0.20), lineWidth: 4)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(1, max(0, percent / 100.0))))
                        .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.4), value: percent)
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(color)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 0) {
                    Text("\(Int(round(percent)))%")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text(title)
                        .font(.system(size: 10))
                        .foregroundStyle(NotchTheme.textSecondary)
                }
            }
            Text(subtitle)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(NotchTheme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SparklineView: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let stepX = w / CGFloat(max(1, values.count - 1))

            let linePath = Path { path in
                guard values.count >= 2 else { return }
                for (i, val) in values.enumerated() {
                    let x = CGFloat(i) * stepX
                    let normalized = CGFloat(min(100, max(0, val)) / 100.0)
                    let y = h * (1.0 - normalized)
                    if i == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }

            let fillPath = Path { path in
                guard values.count >= 2 else { return }
                path.addPath(linePath)
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
            }

            ZStack {
                fillPath.fill(
                    LinearGradient(
                        colors: [color.opacity(0.28), color.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                linePath.stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
