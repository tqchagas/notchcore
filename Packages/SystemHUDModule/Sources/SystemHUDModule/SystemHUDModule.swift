import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import Foundation
import NotchCoreKit
import SwiftUI

@MainActor
@Observable
public final class SystemHUDModule: InteractiveOverlayProvider, SettingsSectionProvider {
    public let id = "system-hud"
    public let displayName = "System HUDs"
    public let iconSystemName = "speaker.wave.2.fill"
    public let requiredPermissions: [PermissionKind] = [.accessibility]
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true
    public let settingsOrder = 35

    public private(set) var volumeScalar: Float = 0.5
    public private(set) var isMuted: Bool = false
    public private(set) var outputDeviceName: String = ""
    public private(set) var isInterceptingSystemHUD: Bool = false

    public var replaceSystemVolumeHUD: Bool = true {
        didSet {
            UserDefaults.standard.set(replaceSystemVolumeHUD, forKey: "notchcore.hud.replaceSystemVolume")
            if state == .running {
                if replaceSystemVolumeHUD {
                    installMediaKeyTap()
                } else {
                    removeMediaKeyTap()
                }
            }
        }
    }

    @ObservationIgnored private var overlayContinuation: AsyncStream<OverlayRequest?>.Continuation?
    @ObservationIgnored public let overlayStream: AsyncStream<OverlayRequest?>
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?

    public init() {
        let ov = AsyncStream.makeStream(of: OverlayRequest?.self)
        self.overlayStream = ov.stream
        self.overlayContinuation = ov.continuation
        if UserDefaults.standard.object(forKey: "notchcore.hud.replaceSystemVolume") != nil {
            self.replaceSystemVolumeHUD = UserDefaults.standard.bool(forKey: "notchcore.hud.replaceSystemVolume")
        }
    }

    public func start() async {
        guard state != .running else { return }
        state = .running

        let initial = readDefaultOutputState()
        volumeScalar = initial.volume
        isMuted = initial.muted
        outputDeviceName = initial.deviceName

        if replaceSystemVolumeHUD {
            installMediaKeyTap()
        }

        // Passive fallback for volume changes triggered outside hardware keys (e.g. Control Center / AirPods stem)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { break }
                if self.replaceSystemVolumeHUD && !self.isInterceptingSystemHUD && AXIsProcessTrusted() {
                    self.installMediaKeyTap()
                }
                let current = self.readDefaultOutputState()
                if abs(current.volume - self.volumeScalar) > 0.008 || current.muted != self.isMuted {
                    self.volumeScalar = current.volume
                    self.isMuted = current.muted
                    self.outputDeviceName = current.deviceName
                    self.showVolumeHUD(volume: current.volume, muted: current.muted, deviceName: current.deviceName)
                }
            }
        }
    }

    public func stop() async {
        removeMediaKeyTap()
        pollTask?.cancel()
        pollTask = nil
        dismissTask?.cancel()
        dismissTask = nil
        overlayContinuation?.yield(nil)
        state = .stopped
    }

    public func requestAccessibilityAndInstallTap() {
        NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            self?.installMediaKeyTap()
        }
    }

    private func installMediaKeyTap() {
        removeMediaKeyTap()
        guard AXIsProcessTrusted() else {
            isInterceptingSystemHUD = false
            return
        }

        // NX_SYSDEFINED = 14 (system media keys: Volume Up, Volume Down, Mute)
        let sysDefinedMask: CGEventMask = 1 << 14
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: sysDefinedMask,
            callback: { _, type, cgEvent, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(cgEvent) }
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    let module = Unmanaged<SystemHUDModule>.fromOpaque(userInfo).takeUnretainedValue()
                    Task { @MainActor in
                        if let t = module.eventTap {
                            CGEvent.tapEnable(tap: t, enable: true)
                        }
                    }
                    return Unmanaged.passUnretained(cgEvent)
                }

                guard type.rawValue == 14,
                      let nsEvent = NSEvent(cgEvent: cgEvent),
                      nsEvent.subtype.rawValue == 8 else {
                    return Unmanaged.passUnretained(cgEvent)
                }

                let data1 = nsEvent.data1
                let keyCode = Int((data1 & 0xFFFF0000) >> 16)
                let keyFlags = data1 & 0x0000FFFF
                let keyPressed = ((keyFlags & 0xFF00) >> 8) == 0x0A
                let isRepeat = (keyFlags & 0x1) != 0

                // NX_KEYTYPE_SOUND_UP (0), NX_KEYTYPE_SOUND_DOWN (1), NX_KEYTYPE_MUTE (7)
                guard keyCode == 0 || keyCode == 1 || keyCode == 7 else {
                    return Unmanaged.passUnretained(cgEvent)
                }

                // Swallow both keyDown and keyUp so macOS never shows the stock HUD
                if keyPressed {
                    // Ignore key repeats for mute toggle
                    if keyCode == 7 && isRepeat {
                        return nil
                    }
                    let fineStep = cgEvent.flags.contains(.maskAlternate) && cgEvent.flags.contains(.maskShift)
                    let module = Unmanaged<SystemHUDModule>.fromOpaque(userInfo).takeUnretainedValue()
                    Task { @MainActor in
                        module.handleInterceptedVolumeKey(keyCode: keyCode, fineStep: fineStep)
                    }
                }
                return nil
            },
            userInfo: selfPtr
        ) else {
            isInterceptingSystemHUD = false
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        isInterceptingSystemHUD = true
    }

    private func removeMediaKeyTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        eventTap = nil
        runLoopSource = nil
        isInterceptingSystemHUD = false
    }

    private func handleInterceptedVolumeKey(keyCode: Int, fineStep: Bool) {
        let current = readDefaultOutputState()
        let step: Float = fineStep ? (1.0 / 64.0) : (1.0 / 16.0)
        var newVol = current.volume
        var newMuted = current.muted

        switch keyCode {
        case 0: // Volume Up
            newVol = min(1.0, current.volume + step)
            newMuted = false
            setDefaultOutputVolume(newVol, muted: false)
        case 1: // Volume Down
            newVol = max(0.0, current.volume - step)
            newMuted = newVol <= 0.001
            setDefaultOutputVolume(newVol, muted: newMuted)
        case 7: // Mute toggle
            newMuted = !current.muted
            setDefaultOutputVolume(current.volume, muted: newMuted)
        default:
            return
        }

        volumeScalar = newVol
        isMuted = newMuted
        outputDeviceName = current.deviceName
        showVolumeHUD(volume: newVol, muted: newMuted, deviceName: current.deviceName)
    }

    private func showVolumeHUD(volume: Float, muted: Bool, deviceName: String) {
        let effective = muted ? 0 : volume
        let lowerDev = deviceName.lowercased()
        let icon: String = {
            if muted || effective <= 0.001 { return "speaker.slash.fill" }
            if lowerDev.contains("airpods") { return "airpodspro" }
            if effective < 0.34 { return "speaker.wave.1.fill" }
            if effective < 0.68 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        }()

        let req = OverlayRequest(
            id: "hud-volume",
            moduleID: id,
            priority: .alert,
            requiresKeyFocus: false
        ) {
            AnyView(NotchVolumeHUDView(icon: icon, level: Double(effective), deviceName: deviceName))
        }
        overlayContinuation?.yield(req)

        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            self?.overlayContinuation?.yield(nil)
        }
    }

    private func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private func readDefaultOutputState() -> (volume: Float, muted: Bool, deviceName: String) {
        let deviceID = defaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else {
            return (volumeScalar, isMuted, outputDeviceName)
        }

        var volume: Float32 = volumeScalar
        var volSize = UInt32(MemoryLayout<Float32>.size)
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &volAddr) {
            _ = AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &volSize, &volume)
        }

        var mutedInt: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            _ = AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &muteSize, &mutedInt)
        }

        var cfName: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name = ""
        if AudioObjectGetPropertyData(deviceID, &nameAddr, 0, nil, &nameSize, &cfName) == noErr,
           let resolved = cfName?.takeRetainedValue() as String? {
            name = resolved
        }

        return (min(1, max(0, volume)), mutedInt != 0, name)
    }

    private func setDefaultOutputVolume(_ volume: Float, muted: Bool) {
        let deviceID = defaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else { return }

        var vol = Float32(min(1, max(0, volume)))
        let volSize = UInt32(MemoryLayout<Float32>.size)
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &volAddr) {
            _ = AudioObjectSetPropertyData(deviceID, &volAddr, 0, nil, volSize, &vol)
        }

        var muteVal: UInt32 = muted ? 1 : 0
        let muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            _ = AudioObjectSetPropertyData(deviceID, &muteAddr, 0, nil, muteSize, &muteVal)
        }
    }

    public func makeSettingsView() -> AnyView {
        AnyView(SystemHUDSettingsView(module: self))
    }
}

private struct NotchVolumeHUDView: View {
    let icon: String
    let level: Double
    let deviceName: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 20)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(0, geo.size.width * CGFloat(min(1, max(0, level)))))
                }
            }
            .frame(height: 6)

            Text("\(Int(round(level * 100)))%")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 36, alignment: .trailing)
        }
        .padding(.vertical, 6)
    }
}

private struct SystemHUDSettingsView: View {
    @Bindable var module: SystemHUDModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("System HUDs")
                .font(.headline)
                .foregroundStyle(.white)

            Toggle("Hide macOS stock Volume HUD (show only NotchCore HUD)", isOn: $module.replaceSystemVolumeHUD)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.9))

            if module.replaceSystemVolumeHUD && !module.isInterceptingSystemHUD {
                HStack {
                    Text("Accessibility permission is required to intercept hardware volume keys.")
                        .font(.caption)
                        .foregroundStyle(NotchTheme.amber)
                    Spacer()
                    Button("Grant Accessibility") {
                        module.requestAccessibilityAndInstallTap()
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.amber, isProminent: true))
                }
            }
        }
    }
}
