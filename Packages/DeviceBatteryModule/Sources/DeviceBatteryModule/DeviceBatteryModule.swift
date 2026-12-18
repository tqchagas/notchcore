import Foundation
import IOBluetooth
import IOKit.ps
import NotchCoreKit
import SwiftUI

public struct DevicePowerInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let iconSystemName: String
    public let percent: Int
    public let isCharging: Bool
    public let isConnected: Bool
    public let isBluetoothAudio: Bool
    public let leftPercent: Int?
    public let rightPercent: Int?
    public let casePercent: Int?
    public let detail: String?

    public init(
        id: String,
        name: String,
        iconSystemName: String,
        percent: Int,
        isCharging: Bool = false,
        isConnected: Bool = true,
        isBluetoothAudio: Bool = false,
        leftPercent: Int? = nil,
        rightPercent: Int? = nil,
        casePercent: Int? = nil,
        detail: String? = nil
    ) {
        self.id = id
        self.name = name
        self.iconSystemName = iconSystemName
        self.percent = min(100, max(0, percent))
        self.isCharging = isCharging
        self.isConnected = isConnected
        self.isBluetoothAudio = isBluetoothAudio
        self.leftPercent = leftPercent
        self.rightPercent = rightPercent
        self.casePercent = casePercent
        self.detail = detail
    }
}

@MainActor
@Observable
public final class DeviceBatteryModule: ToastProvider, HomeCardProvider {
    public let id = "device-battery"
    public let displayName = "AirPods & Batteries"
    public let iconSystemName = "airpodspro"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 22
    public let cardSize: HomeCardSize = .compact

    public private(set) var devices: [DevicePowerInfo] = []
    public private(set) var busyDeviceID: String?

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var knownConnectedBT: Set<String> = []
    @ObservationIgnored private var notifiedLowBattery = false
    @ObservationIgnored private var notifiedFullCharge = false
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
        refresh(emitToasts: false)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self else { break }
                self.refresh(emitToasts: true)
            }
        }
    }

    public func stop() async {
        pollTask?.cancel()
        pollTask = nil
        state = .stopped
    }

    public func toggleBluetoothConnection(deviceID: String) {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
              let dev = paired.first(where: { ($0.addressString ?? $0.name) == deviceID }) else {
            return
        }
        let currentlyConnected = dev.isConnected()
        let name = dev.name ?? "AirPods"
        busyDeviceID = deviceID

        DispatchQueue.global(qos: .userInitiated).async {
            if let list = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
               let target = list.first(where: { ($0.addressString ?? $0.name) == deviceID }) {
                if currentlyConnected {
                    _ = target.closeConnection()
                } else {
                    _ = target.openConnection()
                }
            }
            Thread.sleep(forTimeInterval: 0.7)
            Task { @MainActor [weak self] in
                self?.busyDeviceID = nil
                self?.refresh(emitToasts: false)
                self?.toastContinuation?.yield(NotchToast(
                    title: name,
                    subtitle: currentlyConnected ? "Disconnected" : "Connected",
                    iconSystemName: "airpodspro",
                    accentColorName: currentlyConnected ? "blue" : "green",
                    targetTabID: "home",
                    duration: 2.4
                ))
            }
        }
    }

    private func refresh(emitToasts: Bool) {
        var list: [DevicePowerInfo] = []

        if let mac = readMacBattery() {
            list.append(mac)
            if emitToasts {
                if !mac.isCharging && mac.percent <= 20 && !notifiedLowBattery {
                    notifiedLowBattery = true
                    toastContinuation?.yield(NotchToast(
                        title: "Low Battery — \(mac.percent)%",
                        subtitle: "Plug in your MacBook soon",
                        iconSystemName: "battery.25percent",
                        accentColorName: "red",
                        targetTabID: "home",
                        duration: 3.5
                    ))
                } else if mac.percent > 25 {
                    notifiedLowBattery = false
                }

                if mac.isCharging && mac.percent >= 98 && !notifiedFullCharge {
                    notifiedFullCharge = true
                    toastContinuation?.yield(NotchToast(
                        title: "Mac Charged — \(mac.percent)%",
                        subtitle: "Safe to unplug",
                        iconSystemName: "battery.100percent.bolt",
                        accentColorName: "green",
                        targetTabID: "home",
                        duration: 3.2
                    ))
                } else if mac.percent < 95 {
                    notifiedFullCharge = false
                }
            }
        }

        let btDevices = readPairedBluetoothDevices()
        let connectedIDs = Set(btDevices.filter(\.isConnected).map(\.id))
        if emitToasts {
            for dev in btDevices where dev.isConnected && !knownConnectedBT.contains(dev.id) {
                toastContinuation?.yield(NotchToast(
                    title: dev.name,
                    subtitle: dev.detail ?? "\(dev.percent)% • Connected",
                    iconSystemName: dev.iconSystemName,
                    accentColorName: "green",
                    targetTabID: "home",
                    duration: 3.5
                ))
            }
        }
        knownConnectedBT = connectedIDs
        list.append(contentsOf: btDevices)
        devices = list
    }

    private func readMacBattery() -> DevicePowerInfo? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any],
                  let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                  maxCap > 0 else { continue }
            let pct = Int(round(Double(current) / Double(maxCap) * 100.0))
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            let stateStr = (desc[kIOPSPowerSourceStateKey as String] as? String) ?? ""
            let plugged = isCharging || stateStr == kIOPSACPowerValue
            return DevicePowerInfo(
                id: "mac-battery",
                name: "MacBook",
                iconSystemName: plugged ? "battery.100percent.bolt" : "laptopcomputer",
                percent: pct,
                isCharging: plugged,
                isConnected: true,
                isBluetoothAudio: false,
                detail: plugged ? "Charging" : "On battery"
            )
        }
        return nil
    }

    private func readPairedBluetoothDevices() -> [DevicePowerInfo] {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return []
        }
        var result: [DevicePowerInfo] = []
        for dev in paired {
            let name = dev.name ?? "Bluetooth Device"
            let lower = name.lowercased()
            let connected = dev.isConnected()
            let isAudio = lower.contains("airpods") || lower.contains("buds") || lower.contains("beats") || lower.contains("headphone") || lower.contains("sony") || lower.contains("bose") || lower.contains("jbl")

            // Show all connected devices + paired audio devices (for 1-tap Connect!)
            guard connected || isAudio else { continue }

            let icon: String
            if lower.contains("airpods") {
                icon = "airpodspro"
            } else if lower.contains("mouse") {
                icon = "magicmouse"
            } else if lower.contains("keyboard") {
                icon = "keyboard"
            } else if lower.contains("trackpad") {
                icon = "trackpad"
            } else {
                icon = "headphones"
            }

            let single = dev.value(forKey: "batteryPercentSingle") as? Int
            let combined = dev.value(forKey: "batteryPercentCombined") as? Int
            let left = (dev.value(forKey: "batteryPercentLeft") as? Int).flatMap { $0 > 0 ? $0 : nil }
            let right = (dev.value(forKey: "batteryPercentRight") as? Int).flatMap { $0 > 0 ? $0 : nil }
            let casePct = (dev.value(forKey: "batteryPercentCase") as? Int).flatMap { $0 > 0 ? $0 : nil }

            var detailParts: [String] = []
            if let left { detailParts.append("L \(left)%") }
            if let right { detailParts.append("R \(right)%") }
            if let casePct { detailParts.append("Case \(casePct)%") }

            let pct = (single ?? combined ?? left ?? right ?? 100)
            result.append(DevicePowerInfo(
                id: dev.addressString ?? name,
                name: name,
                iconSystemName: icon,
                percent: pct > 0 ? pct : 100,
                isCharging: false,
                isConnected: connected,
                isBluetoothAudio: isAudio,
                leftPercent: left,
                rightPercent: right,
                casePercent: casePct,
                detail: connected ? (detailParts.isEmpty ? "Connected" : detailParts.joined(separator: "  ")) : "Tap to connect"
            ))
        }
        return result.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected && !rhs.isConnected }
            return lhs.name < rhs.name
        }
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(DeviceBatteryHomeCardView(module: self))
    }
}

private struct DeviceBatteryHomeCardView: View {
    let module: DeviceBatteryModule

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            NotchCardHeader("AirPods & Power", icon: "airpodspro", tint: NotchTheme.green)

            if module.devices.isEmpty {
                Spacer(minLength: 4)
                Text("No battery devices detected.")
                    .font(.system(size: 11))
                    .foregroundStyle(NotchTheme.textSecondary)
            } else {
                ForEach(module.devices.prefix(3)) { dev in
                    let tint = !dev.isConnected ? NotchTheme.textTertiary : (dev.percent <= 20 ? NotchTheme.red : NotchTheme.green)
                    HStack(spacing: 8) {
                        Image(systemName: dev.iconSystemName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tint)
                            .frame(width: 24, height: 24)
                            .background(tint.opacity(0.16), in: Circle())

                        VStack(alignment: .leading, spacing: 1) {
                            Text(dev.name)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if let detail = dev.detail {
                                Text(detail)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(NotchTheme.textSecondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)

                        if dev.isBluetoothAudio {
                            Button(module.busyDeviceID == dev.id ? "…" : (dev.isConnected ? "Disconnect" : "Connect")) {
                                module.toggleBluetoothConnection(deviceID: dev.id)
                            }
                            .buttonStyle(NotchPillButtonStyle(tint: dev.isConnected ? nil : NotchTheme.green, isProminent: !dev.isConnected))
                            .disabled(module.busyDeviceID == dev.id)
                        } else {
                            NotchMicroBadge("\(dev.percent)%", tint: dev.percent <= 20 ? NotchTheme.red : NotchTheme.green)
                        }
                    }
                }
            }
        }
    }
}
