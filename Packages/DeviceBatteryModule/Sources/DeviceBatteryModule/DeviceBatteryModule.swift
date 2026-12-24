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

private extension Notification.Name {
    static let notchCorePowerSourceDidChange = Notification.Name("com.notchcore.powerSourceDidChange")
}

private func notchCorePowerSourceCallback(_ context: UnsafeMutableRawPointer?) {
    DispatchQueue.main.async {
        NotificationCenter.default.post(name: .notchCorePowerSourceDidChange, object: nil)
    }
}

@MainActor
@Observable
public final class DeviceBatteryModule: LiveActivityProvider, ToastProvider, HomeCardProvider, SettingsSectionProvider {
    public let id = "device-battery"
    public let displayName = "AirPods & Batteries"
    public let iconSystemName = "airpodspro"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 22
    public let cardSize: HomeCardSize = .compact
    public let settingsOrder = 25

    private static let keepChargingKey = "notchcore.battery.keepChargingPersistent"

    /// When true, keeps the Charging Live Activity visible in the notch while plugged in.
    /// When false (default), shows a 5-second Dynamic Island-style pulse on plug-in.
    public var keepChargingActivityPersistent: Bool = false {
        didSet {
            UserDefaults.standard.set(keepChargingActivityPersistent, forKey: Self.keepChargingKey)
            syncChargingLiveActivityFromCurrentState()
        }
    }

    public private(set) var devices: [DevicePowerInfo] = []
    public private(set) var busyDeviceIDs: Set<String> = []
    public var busyDeviceID: String? { busyDeviceIDs.first }

    @ObservationIgnored private nonisolated(unsafe) var pollTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var powerRunLoopSource: CFRunLoopSource?
    @ObservationIgnored private nonisolated(unsafe) var powerNotificationObserver: NSObjectProtocol?
    @ObservationIgnored private var knownConnectedBT: Set<String> = []
    @ObservationIgnored private var lastKnownChargingState: Bool?
    @ObservationIgnored private var notifiedLowBattery = false
    @ObservationIgnored private var notifiedFullCharge = false
    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init() {
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
        self.keepChargingActivityPersistent = UserDefaults.standard.bool(forKey: Self.keepChargingKey)
    }

    deinit {
        pollTask?.cancel()
        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        if let powerNotificationObserver {
            NotificationCenter.default.removeObserver(powerNotificationObserver)
        }
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        installPowerSourceMonitor()
        await refreshAsync(emitToasts: false)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self else { break }
                await self.refreshAsync(emitToasts: true)
            }
        }
    }

    public func stop() async {
        pollTask?.cancel()
        pollTask = nil
        removePowerSourceMonitor()
        lastKnownChargingState = nil
        activitiesContinuation?.yield([])
        state = .stopped
    }

    private func installPowerSourceMonitor() {
        removePowerSourceMonitor()
        powerNotificationObserver = NotificationCenter.default.addObserver(
            forName: .notchCorePowerSourceDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshAsync(emitToasts: true)
            }
        }
        if let source = IOPSNotificationCreateRunLoopSource(notchCorePowerSourceCallback, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerRunLoopSource = source
        }
    }

    private func removePowerSourceMonitor() {
        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            powerRunLoopSource = nil
        }
        if let powerNotificationObserver {
            NotificationCenter.default.removeObserver(powerNotificationObserver)
            self.powerNotificationObserver = nil
        }
    }

    private func syncChargingLiveActivityFromCurrentState() {
        guard let mac = devices.first(where: { $0.id == "mac-battery" }) else {
            activitiesContinuation?.yield([])
            return
        }
        if mac.isCharging && keepChargingActivityPersistent {
            publishChargingActivity(percent: mac.percent, persistent: true)
        } else {
            activitiesContinuation?.yield([])
        }
    }

    private func publishChargingActivity(percent: Int, persistent: Bool) {
        let item = LiveActivityItem(
            id: "mac-charging",
            moduleID: id,
            title: "Charging",
            subtitle: "\(percent)%",
            iconSystemName: "bolt.fill",
            accentColorName: "green",
            priority: .alert,
            isAnimated: false,
            expiresAt: persistent ? nil : Date().addingTimeInterval(5.0),
            trailingAccessory: .battery(percent: percent, isCharging: true)
        )
        activitiesContinuation?.yield([item])
    }

    public func toggleBluetoothConnection(deviceID: String) {
        guard !busyDeviceIDs.contains(deviceID) else { return }
        busyDeviceIDs.insert(deviceID)

        Task { [weak self] in
            let outcome: (name: String, targetConnect: Bool, succeeded: Bool)? = await Task.detached(priority: .userInitiated) { () -> (String, Bool, Bool)? in
                guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
                      let target = paired.first(where: { ($0.addressString ?? $0.name) == deviceID }) else {
                    return nil
                }
                let currentlyConnected = target.isConnected()
                let name = target.name ?? "AirPods"
                let status: IOReturn = currentlyConnected ? target.closeConnection() : target.openConnection()
                return (name, !currentlyConnected, status == kIOReturnSuccess)
            }.value

            try? await Task.sleep(for: .milliseconds(700))
            guard let self else { return }
            self.busyDeviceIDs.remove(deviceID)
            await self.refreshAsync(emitToasts: false)

            guard let outcome else { return }
            let matchedDev = self.devices.first(where: { $0.id == deviceID })
            let nowConnected = matchedDev?.isConnected ?? false
            let ok = outcome.succeeded && (nowConnected == outcome.targetConnect)
            if ok {
                let pct = matchedDev?.percent ?? 0
                self.toastContinuation?.yield(NotchToast(
                    title: outcome.name,
                    subtitle: outcome.targetConnect ? "Connected" : "Disconnected",
                    iconSystemName: matchedDev?.iconSystemName ?? "airpodspro",
                    accentColorName: outcome.targetConnect ? "green" : "blue",
                    targetTabID: "home",
                    duration: 3.4,
                    trailingStyle: (outcome.targetConnect && pct > 0) ? .batteryRing(percent: pct) : .chevron,
                    subtitleAboveTitle: outcome.targetConnect
                ))
            } else {
                self.toastContinuation?.yield(NotchToast(
                    title: outcome.name,
                    subtitle: outcome.targetConnect ? "Could not connect — ensure device is awake" : "Could not disconnect",
                    iconSystemName: "exclamationmark.triangle.fill",
                    accentColorName: "orange",
                    targetTabID: "home",
                    duration: 2.8
                ))
            }
        }
    }

    private func refreshAsync(emitToasts: Bool) async {
        let (mac, btDevices) = await Task.detached(priority: .utility) { () -> (DevicePowerInfo?, [DevicePowerInfo]) in
            (Self.readMacBatteryOffMain(), Self.readPairedBluetoothDevicesOffMain())
        }.value

        var list: [DevicePowerInfo] = []
        if let mac {
            list.append(mac)
            let previousCharging = lastKnownChargingState
            lastKnownChargingState = mac.isCharging

            if !mac.isCharging {
                activitiesContinuation?.yield([])
            } else if emitToasts && previousCharging == false {
                publishChargingActivity(percent: mac.percent, persistent: keepChargingActivityPersistent)
            } else if keepChargingActivityPersistent {
                publishChargingActivity(percent: mac.percent, persistent: true)
            }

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

        let connectedIDs = Set(btDevices.filter(\.isConnected).map(\.id))
        if emitToasts {
            for dev in btDevices where dev.isConnected && !knownConnectedBT.contains(dev.id) {
                toastContinuation?.yield(NotchToast(
                    title: dev.name,
                    subtitle: "Connected",
                    iconSystemName: dev.iconSystemName,
                    accentColorName: "green",
                    targetTabID: "home",
                    duration: 3.8,
                    trailingStyle: dev.percent > 0 ? .batteryRing(percent: dev.percent) : .chevron,
                    subtitleAboveTitle: true
                ))
            }
        }
        knownConnectedBT = connectedIDs
        list.append(contentsOf: btDevices)
        devices = list
    }

    private nonisolated static func readMacBatteryOffMain() -> DevicePowerInfo? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey as String] as? String) == kIOPSInternalBatteryType,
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

    private nonisolated static func safeBatteryInt(_ dev: IOBluetoothDevice, key: String) -> Int? {
        guard dev.responds(to: NSSelectorFromString(key)),
              let val = dev.value(forKey: key) as? Int,
              val > 0 else {
            return nil
        }
        return val
    }

    private nonisolated static func readPairedBluetoothDevicesOffMain() -> [DevicePowerInfo] {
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

            let single = safeBatteryInt(dev, key: "batteryPercentSingle")
            let combined = safeBatteryInt(dev, key: "batteryPercentCombined")
            let left = safeBatteryInt(dev, key: "batteryPercentLeft")
            let right = safeBatteryInt(dev, key: "batteryPercentRight")
            let casePct = safeBatteryInt(dev, key: "batteryPercentCase")

            var detailParts: [String] = []
            if let left { detailParts.append("L \(left)%") }
            if let right { detailParts.append("R \(right)%") }
            if let casePct { detailParts.append("Case \(casePct)%") }

            let budsMin: Int? = {
                if let left, let right { return min(left, right) }
                return left ?? right
            }()
            let pct = single ?? combined ?? budsMin ?? casePct ?? 0

            result.append(DevicePowerInfo(
                id: dev.addressString ?? name,
                name: name,
                iconSystemName: icon,
                percent: pct,
                isCharging: false,
                isConnected: connected,
                isBluetoothAudio: isAudio,
                leftPercent: left,
                rightPercent: right,
                casePercent: casePct,
                detail: connected ? (detailParts.isEmpty ? (pct > 0 ? "\(pct)% • Connected" : "Connected") : detailParts.joined(separator: "  ")) : "Tap to connect"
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

    public func makeSettingsView() -> AnyView {
        AnyView(DeviceBatterySettingsView(module: self))
    }
}

private struct DeviceBatterySettingsView: View {
    @Bindable var module: DeviceBatteryModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NotchCardHeader("Charging & Batteries", icon: "bolt.fill", tint: NotchTheme.green)

            Toggle("Keep Charging Live Activity visible while plugged in", isOn: $module.keepChargingActivityPersistent)
                .toggleStyle(.switch)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.9))

            Text("When disabled, plugging in shows a 5-second Charging pulse in the notch.")
                .font(.system(size: 10.5))
                .foregroundStyle(NotchTheme.textSecondary)
        }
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
                    let isBusy = module.busyDeviceIDs.contains(dev.id)
                    let tint = !dev.isConnected ? NotchTheme.textTertiary : ((dev.percent > 0 && dev.percent <= 20) ? NotchTheme.red : NotchTheme.green)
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
                            Button(isBusy ? "…" : (dev.isConnected ? "Disconnect" : "Connect")) {
                                module.toggleBluetoothConnection(deviceID: dev.id)
                            }
                            .buttonStyle(NotchPillButtonStyle(tint: dev.isConnected ? nil : NotchTheme.green, isProminent: !dev.isConnected))
                            .disabled(isBusy)
                        } else if dev.percent > 0 {
                            NotchMicroBadge("\(dev.percent)%", tint: dev.percent <= 20 ? NotchTheme.red : NotchTheme.green)
                        }
                    }
                }
            }
        }
    }
}
