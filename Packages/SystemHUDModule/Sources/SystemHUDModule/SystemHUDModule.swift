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
    @ObservationIgnored private nonisolated(unsafe) var dismissTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var pollTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var eventTap: CFMachPort?
    @ObservationIgnored private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private nonisolated(unsafe) var cachedDeviceSupportsVolumeControl: Bool = true

    public init() {
        let ov = AsyncStream.makeStream(of: OverlayRequest?.self)
        self.overlayStream = ov.stream
        self.overlayContinuation = ov.continuation
        if UserDefaults.standard.object(forKey: "notchcore.hud.replaceSystemVolume") != nil {
            self.replaceSystemVolumeHUD = UserDefaults.standard.bool(forKey: "notchcore.hud.replaceSystemVolume")
        }
    }

    deinit {
        pollTask?.cancel()
        dismissTask?.cancel()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
    }

    public func start() async {
        guard state != .running else { return }
        state = .running

        let initial = await Task.detached(priority: .utility) {
            Self.readDefaultOutputStateOffMain(fallbackVolume: 0.5, fallbackMuted: false, fallbackName: "")
        }.value
        volumeScalar = initial.volume
        isMuted = initial.muted
        outputDeviceName = initial.deviceName
        cachedDeviceSupportsVolumeControl = initial.canControlVolume

        if replaceSystemVolumeHUD {
            installMediaKeyTap()
        }

        // Passive fallback for volume changes triggered outside hardware keys (off main thread to avoid CoreAudio stalls).
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let intervalMs = (self?.isInterceptingSystemHUD == true) ? 700 : 400
                try? await Task.sleep(for: .milliseconds(intervalMs))
                guard !Task.isCancelled, let self else { break }
                if self.replaceSystemVolumeHUD && !self.isInterceptingSystemHUD && AXIsProcessTrusted() {
                    self.installMediaKeyTap()
                }
                let fallbackVol = self.volumeScalar
                let fallbackMuted = self.isMuted
                let fallbackName = self.outputDeviceName
                let current = await Task.detached(priority: .utility) {
                    Self.readDefaultOutputStateOffMain(fallbackVolume: fallbackVol, fallbackMuted: fallbackMuted, fallbackName: fallbackName)
                }.value
                guard !Task.isCancelled else { break }
                self.cachedDeviceSupportsVolumeControl = current.canControlVolume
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

                let module = Unmanaged<SystemHUDModule>.fromOpaque(userInfo).takeUnretainedValue()
                // Pass through unmodified if the active output device (e.g., HDMI/USB DAC) does not support software volume control.
                guard module.cachedDeviceSupportsVolumeControl else {
                    return Unmanaged.passUnretained(cgEvent)
                }

                // Swallow both keyDown and keyUp so macOS never shows the stock HUD
                if keyPressed {
                    // Ignore key repeats for mute toggle
                    if keyCode == 7 && isRepeat {
                        return nil
                    }
                    let fineStep = cgEvent.flags.contains(.maskAlternate) && cgEvent.flags.contains(.maskShift)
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
        let current = Self.readDefaultOutputStateOffMain(fallbackVolume: volumeScalar, fallbackMuted: isMuted, fallbackName: outputDeviceName)
        cachedDeviceSupportsVolumeControl = current.canControlVolume
        guard current.canControlVolume else { return }

        let step: Float = fineStep ? (1.0 / 64.0) : (1.0 / 16.0)
        var newVol = current.volume
        var newMuted = current.muted

        switch keyCode {
        case 0: // Volume Up
            newVol = min(1.0, current.volume + step)
            newMuted = false
            guard Self.setDefaultOutputVolumeOffMain(newVol, muted: false) else { return }
        case 1: // Volume Down
            newVol = max(0.0, current.volume - step)
            newMuted = newVol <= 0.001
            guard Self.setDefaultOutputVolumeOffMain(newVol, muted: newMuted) else { return }
        case 7: // Mute toggle
            newMuted = !current.muted
            guard Self.setDefaultOutputVolumeOffMain(current.volume, muted: newMuted) else { return }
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

    private nonisolated static func defaultOutputDeviceIDOffMain() -> AudioDeviceID {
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

    private nonisolated static func readDefaultOutputStateOffMain(
        fallbackVolume: Float,
        fallbackMuted: Bool,
        fallbackName: String
    ) -> (volume: Float, muted: Bool, deviceName: String, canControlVolume: Bool) {
        let deviceID = defaultOutputDeviceIDOffMain()
        guard deviceID != kAudioObjectUnknown else {
            return (fallbackVolume, fallbackMuted, fallbackName, false)
        }

        var volume: Float32 = fallbackVolume
        var volSize = UInt32(MemoryLayout<Float32>.size)
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var canSetVolume = false
        if AudioObjectHasProperty(deviceID, &volAddr) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &volAddr, &settable) == noErr && settable.boolValue {
                canSetVolume = true
            }
            _ = AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &volSize, &volume)
        } else {
            var ch1Addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: 1
            )
            if AudioObjectHasProperty(deviceID, &ch1Addr) {
                var settable: DarwinBoolean = false
                if AudioObjectIsPropertySettable(deviceID, &ch1Addr, &settable) == noErr && settable.boolValue {
                    canSetVolume = true
                }
                _ = AudioObjectGetPropertyData(deviceID, &ch1Addr, 0, nil, &volSize, &volume)
            }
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

        return (min(1, max(0, volume)), mutedInt != 0, name, canSetVolume)
    }

    private nonisolated static func setDefaultOutputVolumeOffMain(_ volume: Float, muted: Bool) -> Bool {
        let deviceID = defaultOutputDeviceIDOffMain()
        guard deviceID != kAudioObjectUnknown else { return false }

        var vol = Float32(min(1, max(0, volume)))
        let volSize = UInt32(MemoryLayout<Float32>.size)
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var applied = false
        if AudioObjectHasProperty(deviceID, &volAddr) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &volAddr, &settable) == noErr, settable.boolValue,
               AudioObjectSetPropertyData(deviceID, &volAddr, 0, nil, volSize, &vol) == noErr {
                applied = true
            }
        }
        if !applied {
            for ch: UInt32 in [1, 2] {
                var chAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: ch
                )
                var settable: DarwinBoolean = false
                if AudioObjectHasProperty(deviceID, &chAddr),
                   AudioObjectIsPropertySettable(deviceID, &chAddr, &settable) == noErr,
                   settable.boolValue,
                   AudioObjectSetPropertyData(deviceID, &chAddr, 0, nil, volSize, &vol) == noErr {
                    applied = true
                }
            }
        }

        var muteVal: UInt32 = muted ? 1 : 0
        let muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &muteAddr, &settable) == noErr,
               settable.boolValue,
               AudioObjectSetPropertyData(deviceID, &muteAddr, 0, nil, muteSize, &muteVal) == noErr {
                applied = true
            }
        }
        return applied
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
