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
    public let detail: String?

    public init(id: String, name: String, iconSystemName: String, percent: Int, isCharging: Bool = false, detail: String? = nil) {
        self.id = id
        self.name = name
        self.iconSystemName = iconSystemName
        self.percent = min(100, max(0, percent))
        self.isCharging = isCharging
        self.detail = detail
    }
}

@MainActor
@Observable
public final class DeviceBatteryModule: ToastProvider, HomeCardProvider {
    public let id = "device-battery"
    public let displayName = "Batteries & AirPods"
    public let iconSystemName = "battery.100percent"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 22
    public let cardSize: HomeCardSize = .compact

    public private(set) var devices: [DevicePowerInfo] = []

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
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled else { break }
                self?.refresh(emitToasts: true)
            }
        }
    }

    public func stop() async {
        pollTask?.cancel()
        pollTask = nil
        state = .stopped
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

        let btDevices = readConnectedBluetoothDevices()
        let currentNames = Set(btDevices.map(\.id))
        if emitToasts {
            for dev in btDevices where !knownConnectedBT.contains(dev.id) {
                toastContinuation?.yield(NotchToast(
                    title: dev.name,
                    subtitle: dev.detail ?? "\(dev.percent)% battery • Connected",
                    iconSystemName: dev.iconSystemName,
                    accentColorName: "green",
                    targetTabID: "home",
                    duration: 3.5
                ))
            }
        }
        knownConnectedBT = currentNames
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
                detail: plugged ? "Charging" : "On battery"
            )
        }
        return nil
    }

    private func readConnectedBluetoothDevices() -> [DevicePowerInfo] {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return []
        }
        var result: [DevicePowerInfo] = []
        for dev in paired where dev.isConnected() {
            let name = dev.name ?? "Bluetooth Device"
            let lower = name.lowercased()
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

            let pct = (dev.value(forKey: "batteryPercentSingle") as? Int)
                ?? (dev.value(forKey: "batteryPercentCombined") as? Int)
                ?? 100
            let left = dev.value(forKey: "batteryPercentLeft") as? Int
            let right = dev.value(forKey: "batteryPercentRight") as? Int
            let casePct = dev.value(forKey: "batteryPercentCase") as? Int

            var detailParts: [String] = []
            if let left, left > 0 { detailParts.append("L \(left)%") }
            if let right, right > 0 { detailParts.append("R \(right)%") }
            if let casePct, casePct > 0 { detailParts.append("Case \(casePct)%") }

            result.append(DevicePowerInfo(
                id: dev.addressString ?? name,
                name: name,
                iconSystemName: icon,
                percent: pct > 0 ? pct : (left ?? right ?? 100),
                isCharging: false,
                detail: detailParts.isEmpty ? "Connected" : detailParts.joined(separator: "  ")
            ))
        }
        return result
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(DeviceBatteryHomeCardView(module: self))
    }
}

private struct DeviceBatteryHomeCardView: View {
    let module: DeviceBatteryModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Batteries", systemImage: "battery.100percent")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)

            if module.devices.isEmpty {
                Text("No battery devices detected.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
            } else {
                ForEach(module.devices.prefix(3)) { dev in
                    HStack(spacing: 8) {
                        Image(systemName: dev.iconSystemName)
                            .font(.caption)
                            .foregroundStyle(dev.percent <= 20 ? .red : .green)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(dev.name)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if let detail = dev.detail {
                                Text(detail)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.6))
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("\(dev.percent)%")
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(dev.percent <= 20 ? .red : .green)
                    }
                }
            }
        }
    }
}
