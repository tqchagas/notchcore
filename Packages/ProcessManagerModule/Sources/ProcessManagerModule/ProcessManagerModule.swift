import AppKit
import Darwin
import Foundation
import NotchCoreKit
import SwiftUI

@MainActor
@Observable
public final class ProcessManagerModule: NotchTabProvider, ToastProvider {
    public let id = "process-manager"
    public let displayName = "Kill Process"
    public let iconSystemName = "xmark.octagon"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let tabID = "processes"
    public let tabTitle = "Kill"
    public let tabIcon = "xmark.octagon"
    public let defaultTabOrder = 32
    public let requiresKeyFocus = true

    public var searchQuery: String = ""
    public var sortOrder: ProcessSortOrder = .cpu
    public var appsOnly: Bool = false
    public private(set) var processes: [RunningProcessItem] = []
    public private(set) var isRefreshing: Bool = false

    @ObservationIgnored private var appIconsByPID: [Int32: NSImage] = [:]
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init() {
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        refreshProcesses()
    }

    public func stop() async {
        state = .stopped
    }

    public func icon(for pid: Int32) -> NSImage? {
        appIconsByPID[pid]
    }

    public func filteredProcesses(matching customQuery: String? = nil) -> [RunningProcessItem] {
        let q = (customQuery ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = appsOnly ? processes.filter(\.isGUIApp) : processes
        let matched: [RunningProcessItem]
        if q.isEmpty {
            matched = base
        } else {
            matched = base.filter {
                $0.name.lowercased().contains(q)
                    || $0.commandPath.lowercased().contains(q)
                    || String($0.pid).contains(q)
            }
        }
        return ProcessListParser.sort(matched, by: sortOrder)
    }

    public func refreshProcesses() {
        guard !isRefreshing else { return }
        isRefreshing = true

        // Snapshot GUI running applications on MainActor
        let runningApps = NSWorkspace.shared.runningApplications
        var guiPIDs = Set<Int32>()
        var guiNames: [Int32: String] = [:]
        var icons: [Int32: NSImage] = [:]
        for app in runningApps where app.activationPolicy == .regular {
            let pid = app.processIdentifier
            guiPIDs.insert(pid)
            if let name = app.localizedName, !name.isEmpty {
                guiNames[pid] = name
            }
            if let icon = app.icon {
                icons[pid] = icon
            }
        }
        self.appIconsByPID = icons

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let snapshotPIDs = guiPIDs
        let snapshotNames = guiNames

        DispatchQueue.global(qos: .userInitiated).async {
            let output = Self.runPSCommand()
            let parsed = ProcessListParser.parse(
                psOutput: output,
                guiAppPIDs: snapshotPIDs,
                guiAppNames: snapshotNames,
                excludingPID: selfPID
            )
            Task { @MainActor [weak self] in
                self?.processes = parsed
                self?.isRefreshing = false
            }
        }
    }

    @discardableResult
    public func killProcess(_ item: RunningProcessItem, force: Bool = false) -> Bool {
        // Defensive guard: never allow pid <= 1 (0 kills own process group, -1 kills all user processes!) or self.
        let selfPID = ProcessInfo.processInfo.processIdentifier
        guard item.pid > 1, item.pid != selfPID else { return false }

        // Guard against TOCTOU PID reuse by verifying live executable path matches snapshot.
        if let livePath = Self.liveExecutablePath(for: item.pid) {
            let liveBase = URL(fileURLWithPath: livePath).lastPathComponent.lowercased()
            let expectedBase = URL(fileURLWithPath: item.commandPath).lastPathComponent.lowercased()
            let expectedName = item.name.lowercased()
            if !livePath.lowercased().contains(expectedBase) && liveBase != expectedBase && !livePath.lowercased().contains(expectedName) {
                toastContinuation?.yield(NotchToast(
                    title: "Process list was stale",
                    subtitle: "PID \(item.pid) changed — refreshing list",
                    iconSystemName: "arrow.clockwise.circle.fill",
                    accentColorName: "orange",
                    targetTabID: tabID,
                    duration: 2.5
                ))
                refreshProcesses()
                return false
            }
        }

        let sig: Int32 = force ? SIGKILL : SIGTERM
        let status = Darwin.kill(item.pid, sig)
        if status == 0 {
            processes.removeAll { $0.pid == item.pid }
            toastContinuation?.yield(NotchToast(
                title: force ? "Force killed \(item.name)" : "Killed \(item.name)",
                subtitle: "PID \(item.pid) • \(force ? "SIGKILL" : "SIGTERM")",
                iconSystemName: force ? "bolt.circle.fill" : "xmark.octagon.fill",
                accentColorName: force ? "red" : "orange",
                targetTabID: tabID,
                duration: 2.2
            ))
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                self?.refreshProcesses()
            }
            return true
        } else {
            let errMsg = String(cString: strerror(errno))
            toastContinuation?.yield(NotchToast(
                title: "Could not kill \(item.name)",
                subtitle: "PID \(item.pid) • \(errMsg)",
                iconSystemName: "exclamationmark.triangle.fill",
                accentColorName: "red",
                targetTabID: tabID,
                duration: 3.0
            ))
            return false
        }
    }

    private nonisolated static func liveExecutablePath(for pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(len)), as: UTF8.self)
    }

    private nonisolated static func runPSCommand() -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-Aceo", "pid=,%cpu=,rss=,comm="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        defer { try? pipe.fileHandleForReading.close() }
        do {
            try proc.run()
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            proc.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return ""
        }
    }

    public func makeTabView() -> AnyView {
        AnyView(ProcessManagerTabView(module: self))
    }
}

private struct ProcessManagerTabView: View {
    @Bindable var module: ProcessManagerModule
    @FocusState private var searchFocused: Bool

    var body: some View {
        let rows = module.filteredProcesses()

        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.white.opacity(0.55))
                    TextField("Filter by process name or PID…", text: $module.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .focused($searchFocused)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                Picker("", selection: $module.sortOrder) {
                    ForEach(ProcessSortOrder.allCases, id: \.self) { order in
                        Text(order.rawValue).tag(order)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 170)

                Toggle("Apps", isOn: $module.appsOnly)
                    .toggleStyle(.button)
                    .controlSize(.small)

                Button {
                    module.refreshProcesses()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Reload process list")
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(rows.prefix(40)) { item in
                        ProcessRowView(item: item, icon: module.icon(for: item.pid)) {
                            module.killProcess(item, force: false)
                        } onForceKill: {
                            module.killProcess(item, force: true)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
        .onAppear {
            module.refreshProcesses()
            searchFocused = true
        }
    }
}

private struct ProcessRowView: View {
    let item: RunningProcessItem
    let icon: NSImage?
    let onKill: () -> Void
    let onForceKill: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: item.isGUIApp ? "app.fill" : "terminal.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("PID \(item.pid)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }
                Text(item.commandPath)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            HStack(spacing: 10) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(item.formattedCPU)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(item.cpuPercent >= 50 ? .orange : .white.opacity(0.85))
                    Text(item.formattedMemory)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.purple.opacity(0.9))
                }

                Button("Kill") {
                    onKill()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Graceful kill (SIGTERM)")

                Button {
                    onForceKill()
                } label: {
                    Image(systemName: "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.mini)
                .help("Force kill (SIGKILL)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(red: 0.145, green: 0.145, blue: 0.155), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5)
        }
    }
}
