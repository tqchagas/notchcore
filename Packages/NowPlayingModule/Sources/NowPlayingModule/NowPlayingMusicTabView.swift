import AppKit
import NotchCoreKit
import SwiftUI

private enum MusicRightPanelMode {
    case lyrics
    case audioOutput
}

struct NowPlayingMusicTabView: View {
    let module: NowPlayingModule
    @State private var rightMode: MusicRightPanelMode = .lyrics
    @State private var lyricsExpanded: Bool = false

    var body: some View {
        Group {
            if let track = module.currentTrack {
                if lyricsExpanded {
                    expandedLyricsView(track: track)
                } else {
                    twoColumnPlayerView(track: track)
                }
            } else {
                emptyPlayerView
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            module.audioOutput.refresh()
        }
    }

    // MARK: - Two-Column Layout (Reference Img 2)

    private func twoColumnPlayerView(track: NowPlayingTrack) -> some View {
        HStack(spacing: 0) {
            // LEFT COLUMN: Artwork, Title + L badge, Waveform, Scrubber, Controls, Audio Output toggle
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    artworkView(size: 64, cornerRadius: 12)
                        .gesture(
                            DragGesture(minimumDistance: 20)
                                .onEnded { value in
                                    if value.translation.width < -20 {
                                        module.nextTrack()
                                    } else if value.translation.width > 20 {
                                        module.previousTrack()
                                    }
                                }
                        )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(track.title)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)

                            if module.currentLyrics?.hasSyncedLyrics == true {
                                Button {
                                    withAnimation(NotchTheme.snappySpring) {
                                        rightMode = .lyrics
                                    }
                                } label: {
                                    Text("L")
                                        .font(.system(size: 9.5, weight: .black, design: .rounded))
                                        .foregroundStyle(.black)
                                        .frame(width: 15, height: 15)
                                        .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .help("Synced lyrics available")
                            }
                        }

                        Text(track.artist.isEmpty ? track.player.rawValue : track.artist)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    MusicWaveformBars(isPlaying: track.isPlaying)
                }

                // Scrubber + timestamps
                if track.duration > 0 {
                    VStack(spacing: 4) {
                        NotchCapsuleBar(
                            value: track.position / max(1, track.duration),
                            tint: .white.opacity(0.92),
                            height: 4
                        ) { ratio in
                            module.seek(to: ratio * track.duration)
                        }
                        HStack {
                            Text(formatTime(track.position))
                            Spacer()
                            Text(formatTime(track.duration))
                        }
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.42))
                    }
                }

                // Large centered playback controls (matching Img 2)
                HStack(spacing: 30) {
                    Spacer()
                    Button { module.previousTrack() } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 36, height: 36)
                            .contentShape(Circle())
                    }

                    Button { module.togglePlayPause() } label: {
                        Image(systemName: track.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(Color.white.opacity(0.14), in: Circle())
                            .overlay {
                                Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                            }
                    }

                    Button { module.nextTrack() } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 36, height: 36)
                            .contentShape(Circle())
                    }
                    Spacer()
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                // Compact Audio Output Switcher & Shuffle row
                HStack(spacing: 8) {
                    Button {
                        withAnimation(NotchTheme.snappySpring) {
                            rightMode = (rightMode == .audioOutput) ? .lyrics : .audioOutput
                        }
                        if rightMode == .audioOutput {
                            module.audioOutput.refresh()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: module.audioOutput.currentOutputDevice?.iconSystemName ?? "airplayaudio")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(module.audioOutput.currentOutputDevice?.name ?? "Audio Output")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(rightMode == .audioOutput ? .black : .white.opacity(0.82))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            rightMode == .audioOutput ? Color.white : Color.white.opacity(0.09),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Switch macOS audio output device")

                    Spacer(minLength: 6)

                    Button { module.toggleShuffle() } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(track.isShuffled ? NotchTheme.green : .white.opacity(0.50))
                            .frame(width: 26, height: 26)
                            .background(Color.white.opacity(track.isShuffled ? 0.14 : 0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Toggle Shuffle")

                    if track.player == .appleMusic {
                        Button { module.toggleFavoriteAppleMusic() } label: {
                            Image(systemName: track.isFavorited ? "star.fill" : "star")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(track.isFavorited ? NotchTheme.amber : .white.opacity(0.50))
                                .frame(width: 26, height: 26)
                                .background(Color.white.opacity(0.06), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Favorite in Apple Music")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.trailing, 18)

            // CENTER VERTICAL DIVIDER
            Rectangle()
                .fill(Color.white.opacity(0.09))
                .frame(width: 1)
                .padding(.vertical, 8)

            // RIGHT COLUMN: Synced Lyrics or Audio Output Picker
            Group {
                if rightMode == .audioOutput {
                    audioOutputPanel
                } else {
                    lyricsPanel(track: track, isFullWidth: false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.leading, 18)
        }
    }

    // MARK: - Synced Lyrics Panel

    private func lyricsPanel(track: NowPlayingTrack, isFullWidth: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let lyrics = module.currentLyrics, lyrics.hasSyncedLyrics {
                    syncedLyricsScrollView(lines: lyrics.syncedLines, position: track.position, isFullWidth: isFullWidth)
                } else if module.isLoadingLyrics {
                    VStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white.opacity(0.6))
                        Text("Finding synced lyrics…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let lyrics = module.currentLyrics, lyrics.isInstrumental {
                    VStack(spacing: 8) {
                        Image(systemName: "music.quarternote.3")
                            .font(.system(size: 22))
                            .foregroundStyle(.white.opacity(0.45))
                        Text("Instrumental")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let lyrics = module.currentLyrics, !lyrics.plainLines.isEmpty {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 8) {
                            ForEach(Array(lyrics.plainLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.76))
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .padding(.vertical, 14)
                        .padding(.trailing, 24)
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "music.note")
                            .font(.system(size: 20))
                            .foregroundStyle(.white.opacity(0.30))
                        Text("No lyrics found for this track")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                        Button("Retry") {
                            module.retryLyrics()
                        }
                        .buttonStyle(NotchPillButtonStyle())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            Button {
                withAnimation(NotchTheme.snappySpring) {
                    lyricsExpanded.toggle()
                }
            } label: {
                Image(systemName: lyricsExpanded
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.11), in: Circle())
            }
            .buttonStyle(.plain)
            .help(lyricsExpanded ? "Collapse lyrics" : "Expand lyrics")
        }
    }

    private func syncedLyricsScrollView(lines: [LyricsLine], position: TimeInterval, isFullWidth: Bool) -> some View {
        let activeIdx = LRCParser.activeLineIndex(in: lines, at: position) ?? 0

        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: isFullWidth ? 14 : 11) {
                    Spacer(minLength: isFullWidth ? 36 : 26)

                    ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                        let distance = abs(idx - activeIdx)
                        let isActive = idx == activeIdx
                        let opacity: Double = {
                            if isActive { return 1.0 }
                            if distance == 1 { return 0.44 }
                            if distance == 2 { return 0.20 }
                            return 0.11
                        }()

                        Button {
                            module.seek(to: line.time)
                        } label: {
                            Text(line.text)
                                .font(.system(
                                    size: isActive ? (isFullWidth ? 20 : 17) : (isFullWidth ? 16 : 14.5),
                                    weight: isActive ? .bold : .semibold
                                ))
                                .foregroundStyle(.white.opacity(opacity))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 12)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                        .animation(.easeInOut(duration: 0.24), value: activeIdx)
                    }

                    Image(systemName: "music.note")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.26))
                        .padding(.top, 4)

                    Spacer(minLength: isFullWidth ? 44 : 32)
                }
            }
            .onAppear {
                if lines.indices.contains(activeIdx) {
                    proxy.scrollTo(lines[activeIdx].id, anchor: .center)
                }
            }
            .onChange(of: activeIdx) { _, newIdx in
                guard lines.indices.contains(newIdx) else { return }
                withAnimation(.easeInOut(duration: 0.32)) {
                    proxy.scrollTo(lines[newIdx].id, anchor: .center)
                }
            }
        }
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black, location: 0.16),
                    .init(color: .black, location: 0.84),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    // MARK: - Expanded Full-Width Lyrics Mode

    private func expandedLyricsView(track: NowPlayingTrack) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                artworkView(size: 32, cornerRadius: 7)

                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 14) {
                    Button { module.previousTrack() } label: {
                        Image(systemName: "backward.fill").font(.system(size: 12))
                    }
                    Button { module.togglePlayPause() } label: {
                        Image(systemName: track.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    Button { module.nextTrack() } label: {
                        Image(systemName: "forward.fill").font(.system(size: 12))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
            }

            lyricsPanel(track: track, isFullWidth: true)
        }
    }

    // MARK: - Audio Output Device Picker Panel

    private var audioOutputPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "airplayaudio")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NotchTheme.green)
                    Text("Audio Output")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Spacer()
                Button {
                    withAnimation(NotchTheme.snappySpring) {
                        rightMode = .lyrics
                    }
                } label: {
                    Text("Lyrics")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 5) {
                    ForEach(module.audioOutput.outputDevices) { device in
                        Button {
                            module.audioOutput.setDefaultOutput(deviceID: device.id)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: device.iconSystemName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(device.isDefault ? NotchTheme.green : .white.opacity(0.75))
                                    .frame(width: 24)

                                Text(device.name)
                                    .font(.system(size: 12.5, weight: device.isDefault ? .semibold : .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                Spacer()

                                if device.isDefault {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(NotchTheme.green)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                device.isDefault ? Color.white.opacity(0.12) : Color.white.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Empty State

    private var emptyPlayerView: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 56, height: 56)
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Nothing Playing")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Start playback in Spotify or Apple Music")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.52))
                    }
                }

                HStack(spacing: 8) {
                    Button("Open Spotify") {
                        launchApp(bundleID: "com.spotify.client")
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.green, isProminent: true))

                    Button("Open Music") {
                        launchApp(bundleID: "com.apple.Music")
                    }
                    .buttonStyle(NotchPillButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.trailing, 18)

            Rectangle()
                .fill(Color.white.opacity(0.09))
                .frame(width: 1)
                .padding(.vertical, 8)

            audioOutputPanel
                .padding(.leading, 18)
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func artworkView(size: CGFloat, cornerRadius: CGFloat) -> some View {
        ZStack {
            if let img = module.artworkImage {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .blur(radius: 16)
                    .opacity(0.45)
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(0.09))
                    .frame(width: size, height: size)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: size * 0.34, weight: .semibold))
                            .foregroundStyle(NotchTheme.green)
                    }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        }
    }

    private func launchApp(bundleID: String) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func formatTime(_ secs: Double) -> String {
        let total = max(0, Int(secs))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct MusicWaveformBars: View {
    let isPlaying: Bool
    @State private var animate = false

    private let restHeights: [CGFloat] = [6, 12, 8, 14, 7]
    private let activeHeightsA: [CGFloat] = [14, 7, 18, 9, 13]
    private let activeHeightsB: [CGFloat] = [7, 17, 9, 16, 6]

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(0..<5, id: \.self) { idx in
                Capsule()
                    .fill(Color.white.opacity(isPlaying ? 0.92 : 0.35))
                    .frame(
                        width: 2.5,
                        height: isPlaying
                            ? (animate ? activeHeightsA[idx] : activeHeightsB[idx])
                            : restHeights[idx]
                    )
                    .animation(
                        isPlaying
                            ? .easeInOut(duration: 0.38 + Double(idx) * 0.08).repeatForever(autoreverses: true)
                            : .easeOut(duration: 0.2),
                        value: animate
                    )
            }
        }
        .frame(height: 20)
        .onAppear { animate = isPlaying }
        .onChange(of: isPlaying) { _, playing in
            animate = playing
        }
    }
}
