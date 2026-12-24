import CoreAudio
import Foundation

public struct AudioOutputDevice: Identifiable, Equatable, Sendable {
    public let id: AudioDeviceID
    public let name: String
    public let iconSystemName: String
    public let isDefault: Bool

    public init(id: AudioDeviceID, name: String, iconSystemName: String, isDefault: Bool) {
        self.id = id
        self.name = name
        self.iconSystemName = iconSystemName
        self.isDefault = isDefault
    }
}

private extension Notification.Name {
    static let notchCoreAudioDevicesChanged = Notification.Name("com.notchcore.audioDevicesChanged")
}

private func notchCoreAudioListener(
    _ inObjectID: AudioObjectID,
    _ inNumberAddresses: UInt32,
    _ inAddresses: UnsafePointer<AudioObjectPropertyAddress>,
    _ inClientData: UnsafeMutableRawPointer?
) -> OSStatus {
    DispatchQueue.main.async {
        NotificationCenter.default.post(name: .notchCoreAudioDevicesChanged, object: nil)
    }
    return noErr
}

@MainActor
@Observable
public final class AudioOutputManager {
    public private(set) var outputDevices: [AudioOutputDevice] = []
    public var currentOutputDevice: AudioOutputDevice? {
        outputDevices.first(where: \.isDefault) ?? outputDevices.first
    }

    @ObservationIgnored private nonisolated(unsafe) var observer: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var isListening = false

    public init() {}

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if isListening {
            var devicesAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var defaultAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, notchCoreAudioListener, nil)
            AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, notchCoreAudioListener, nil)
        }
    }

    public func start() {
        guard !isListening else {
            refresh()
            return
        }
        observer = NotificationCenter.default.addObserver(
            forName: .notchCoreAudioDevicesChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, notchCoreAudioListener, nil)
        AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, notchCoreAudioListener, nil)
        isListening = true
        refresh()
    }

    public func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        if isListening {
            var devicesAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var defaultAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, notchCoreAudioListener, nil)
            AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, notchCoreAudioListener, nil)
            isListening = false
        }
    }

    public func refresh() {
        outputDevices = Self.queryOutputDevices()
    }

    public func setDefaultOutput(deviceID: AudioDeviceID) {
        var mutableID = deviceID
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            size,
            &mutableID
        )
        refresh()
    }

    private static func queryOutputDevices() -> [AudioOutputDevice] {
        let systemObj = AudioObjectID(kAudioObjectSystemObject)
        let defaultID = readDefaultOutputDeviceID(systemObj: systemObj)

        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObj, &devicesAddr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObj, &devicesAddr, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }

        var result: [AudioOutputDevice] = []
        for id in ids {
            guard hasOutputChannels(deviceID: id) else { continue }
            guard let name = readDeviceName(deviceID: id), !name.isEmpty else { continue }
            let transport = readTransportType(deviceID: id)
            let icon = iconForDevice(name: name, transport: transport)
            result.append(AudioOutputDevice(
                id: id,
                name: name,
                iconSystemName: icon,
                isDefault: id == defaultID
            ))
        }

        return result.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault && !rhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private static func readDefaultOutputDeviceID(systemObj: AudioObjectID) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObj, &address, 0, nil, &size, &deviceID) == noErr else {
            return 0
        }
        return deviceID
    }

    private static func hasOutputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return false
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPtr) == noErr else {
            return false
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawPtr.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.contains { $0.mNumberChannels > 0 }
    }

    private static func readDeviceName(deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name) == noErr,
              let cfName = name?.takeRetainedValue() else {
            return nil
        }
        return cfName as String
    }

    private static func readTransportType(deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return 0
        }
        return transport
    }

    private static func iconForDevice(name: String, transport: UInt32) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods") { return "airpodspro" }
        if lower.contains("homepod") { return "homepod.fill" }
        if lower.contains("headphone") || lower.contains("beats") || lower.contains("bose") || lower.contains("sony") {
            return "headphones"
        }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "display"
        case kAudioDeviceTransportTypeBuiltIn:
            return lower.contains("speaker") ? "laptopcomputer" : "hifispeaker.fill"
        default:
            return "speaker.wave.2.fill"
        }
    }
}
