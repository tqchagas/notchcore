import AudioToolbox
import CoreAudio
import Foundation
import NotchCoreKit
import SwiftUI

@MainActor
@Observable
public final class SystemHUDModule: InteractiveOverlayProvider {
    public let id = "system-hud"
    public let displayName = "System HUDs"
    public let iconSystemName = "speaker.wave.2.fill"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public private(set) var volumeScalar: Float = 0.5
    public private(set) var isMuted: Bool = false

    @ObservationIgnored private var overlayContinuation: AsyncStream<OverlayRequest?>.Continuation?
    @ObservationIgnored public let overlayStream: AsyncStream<OverlayRequest?>
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var observedDeviceID: AudioDeviceID = kAudioObjectUnknown
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    public init() {
        let ov = AsyncStream.makeStream(of: OverlayRequest?.self)
        self.overlayStream = ov.stream
        self.overlayContinuation = ov.continuation
    }

    public func start() async {
        guard state != .running else { return }
        state = .running

        let initial = readDefaultOutputVolume()
        volumeScalar = initial.volume
        isMuted = initial.muted

        // Lightweight CoreAudio change monitor (reads two Float/UInt32 properties, near-zero CPU)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled, let self else { break }
                let current = self.readDefaultOutputVolume()
                if abs(current.volume - self.volumeScalar) > 0.008 || current.muted != self.isMuted {
                    self.volumeScalar = current.volume
                    self.isMuted = current.muted
                    self.showVolumeHUD(volume: current.volume, muted: current.muted)
                }
            }
        }
    }

    public func stop() async {
        pollTask?.cancel()
        pollTask = nil
        dismissTask?.cancel()
        dismissTask = nil
        overlayContinuation?.yield(nil)
        state = .stopped
    }

    private func showVolumeHUD(volume: Float, muted: Bool) {
        let effective = muted ? 0 : volume
        let icon: String = {
            if muted || effective <= 0.001 { return "speaker.slash.fill" }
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
            AnyView(NotchVolumeHUDView(icon: icon, level: Double(effective)))
        }
        overlayContinuation?.yield(req)

        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            self?.overlayContinuation?.yield(nil)
        }
    }

    private func readDefaultOutputVolume() -> (volume: Float, muted: Bool) {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            return (volumeScalar, isMuted)
        }
        observedDeviceID = deviceID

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
        return (min(1, max(0, volume)), mutedInt != 0)
    }
}

private struct NotchVolumeHUDView: View {
    let icon: String
    let level: Double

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
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 36, alignment: .trailing)
        }
        .padding(.vertical, 6)
    }
}
