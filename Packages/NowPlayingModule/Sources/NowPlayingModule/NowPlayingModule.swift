import AppKit
import Foundation
import NotchCoreKit
import SwiftUI

public enum MediaPlayerKind: String, Sendable {
    case spotify = "Spotify"
    case appleMusic = "Music"
}

public struct NowPlayingTrack: Equatable, Sendable {
    public var player: MediaPlayerKind
    public var title: String
    public var artist: String
    public var album: String
    public var duration: Double
    public var position: Double
    public var isPlaying: Bool
    public var isShuffled: Bool
    public var isFavorited: Bool
    public var appVolume: Double // 0...100
    public var artworkURL: URL?

    public init(
        player: MediaPlayerKind,
        title: String,
        artist: String,
        album: String = "",
        duration: Double = 0,
        position: Double = 0,
        isPlaying: Bool = false,
        isShuffled: Bool = false,
        isFavorited: Bool = false,
        appVolume: Double = 80,
        artworkURL: URL? = nil
    ) {
        self.player = player
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.position = position
        self.isPlaying = isPlaying
        self.isShuffled = isShuffled
        self.isFavorited = isFavorited
        self.appVolume = appVolume
        self.artworkURL = artworkURL
    }
}

@MainActor
@Observable
public final class NowPlayingModule: LiveActivityProvider, PeekContentProvider, HomeCardProvider, NotchTabProvider, SettingsSectionProvider {
    public let id = "now-playing"
    public let displayName = "Now Playing"
    public let iconSystemName = "music.note"
    public let requiredPermissions: [PermissionKind] = [.automation]
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 10
    public let cardSize: HomeCardSize = .wide
    public let tabID = "music"
    public let tabTitle = "Music"
    public let tabIcon = "play.fill"
    public let defaultTabOrder = 10
    public let requiresKeyFocus = false
    public let settingsOrder = 10

    /// Seconds to keep a paused track visible on the collapsed notch before retracting (0 = never hide).
    public var pausedHideDelaySeconds: Int = 45 {
        didSet {
            UserDefaults.standard.set(pausedHideDelaySeconds, forKey: "notchcore.nowplaying.pausedHideDelay")
            schedulePausedRetractIfNeeded()
        }
    }

    public private(set) var currentTrack: NowPlayingTrack?
    public private(set) var artworkImage: NSImage?
    public private(set) var currentLyrics: TrackLyrics?
    public private(set) var isLoadingLyrics: Bool = false
    public let audioOutput = AudioOutputManager()
    private var artworkData: Data?
    private var isHiddenFromPillDueToPause: Bool = false
    private var lastLyricsTrackKey: String?
    private let lyricsClient = LRCLIBClient()

    @ObservationIgnored private nonisolated(unsafe) var spotifyObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var musicObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var terminateObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var progressTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var pausedHideTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var artworkTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var lyricsTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var seekDebounceTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var volumeDebounceTask: Task<Void, Never>?
    @ObservationIgnored private let scriptQueue = DispatchQueue(label: "com.notchcore.nowplaying.applescript", qos: .userInitiated)

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>

    public init() {
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        if UserDefaults.standard.object(forKey: "notchcore.nowplaying.pausedHideDelay") != nil {
            self.pausedHideDelaySeconds = UserDefaults.standard.integer(forKey: "notchcore.nowplaying.pausedHideDelay")
        }
    }

    deinit {
        let center = DistributedNotificationCenter.default()
        if let spotifyObserver { center.removeObserver(spotifyObserver) }
        if let musicObserver { center.removeObserver(musicObserver) }
        if let terminateObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminateObserver) }
        progressTask?.cancel()
        pausedHideTask?.cancel()
        artworkTask?.cancel()
        lyricsTask?.cancel()
        seekDebounceTask?.cancel()
        volumeDebounceTask?.cancel()
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        audioOutput.start()

        let center = DistributedNotificationCenter.default()
        spotifyObserver = center.addObserver(
            forName: Notification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let info = note.userInfo ?? [:]
            let stateStr = (info["Player State"] as? String) ?? ""
            let title = (info["Name"] as? String) ?? "Unknown"
            let artist = (info["Artist"] as? String) ?? ""
            let album = (info["Album"] as? String) ?? ""
            let durationMs = (info["Duration"] as? Double) ?? 0
            let pos = (info["Playback Position"] as? Double) ?? 0
            let artStr = info["Artwork URL"] as? String
            Task { @MainActor in
                self?.handleSpotifyFields(stateStr: stateStr, title: title, artist: artist, album: album, durationMs: durationMs, pos: pos, artStr: artStr)
            }
        }

        musicObserver = center.addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let info = note.userInfo ?? [:]
            let stateStr = (info["Player State"] as? String) ?? ""
            let title = (info["Name"] as? String) ?? "Unknown"
            let artist = (info["Artist"] as? String) ?? ""
            let album = (info["Album"] as? String) ?? ""
            let totalTimeMs = (info["Total Time"] as? Double) ?? 0
            Task { @MainActor in
                self?.handleMusicFields(stateStr: stateStr, title: title, artist: artist, album: album, totalTimeMs: totalTimeMs)
            }
        }

        terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor in
                self?.handleAppTerminated(bundleID: bundleID)
            }
        }

        await refreshActivePlayer()
    }

    public func stop() async {
        let center = DistributedNotificationCenter.default()
        if let spotifyObserver { center.removeObserver(spotifyObserver) }
        if let musicObserver { center.removeObserver(musicObserver) }
        if let terminateObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminateObserver) }
        spotifyObserver = nil
        musicObserver = nil
        terminateObserver = nil
        progressTask?.cancel()
        progressTask = nil
        pausedHideTask?.cancel()
        pausedHideTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        seekDebounceTask?.cancel()
        seekDebounceTask = nil
        volumeDebounceTask?.cancel()
        volumeDebounceTask = nil
        audioOutput.stop()
        currentTrack = nil
        artworkImage = nil
        artworkData = nil
        currentLyrics = nil
        isLoadingLyrics = false
        lastLyricsTrackKey = nil
        isHiddenFromPillDueToPause = false
        state = .stopped
        activitiesContinuation?.yield([])
    }

    private func handleAppTerminated(bundleID: String?) {
        guard let bundleID, let track = currentTrack else { return }
        if (track.player == .spotify && bundleID == "com.spotify.client")
            || (track.player == .appleMusic && bundleID == "com.apple.Music") {
            pausedHideTask?.cancel()
            pausedHideTask = nil
            progressTask?.cancel()
            progressTask = nil
            currentTrack = nil
            artworkImage = nil
            artworkData = nil
            isHiddenFromPillDueToPause = false
            activitiesContinuation?.yield([])
        }
    }

    private func schedulePausedRetractIfNeeded() {
        pausedHideTask?.cancel()
        pausedHideTask = nil

        guard let track = currentTrack else {
            isHiddenFromPillDueToPause = false
            return
        }

        if track.isPlaying {
            isHiddenFromPillDueToPause = false
            return
        }

        guard pausedHideDelaySeconds > 0 else {
            isHiddenFromPillDueToPause = false
            return
        }

        let delay = pausedHideDelaySeconds
        pausedHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            if self.currentTrack?.isPlaying == false {
                self.isHiddenFromPillDueToPause = true
                self.publishLiveActivity()
            }
        }
    }

    public func togglePlayPause() {
        guard let player = currentTrack?.player else { return }
        runAppleScript(for: player, command: "playpause")
        currentTrack?.isPlaying.toggle()
        isHiddenFromPillDueToPause = false
        syncProgressTimer()
        schedulePausedRetractIfNeeded()
        publishLiveActivity()
    }

    public func nextTrack() {
        guard let player = currentTrack?.player else { return }
        runAppleScript(for: player, command: "next track")
    }

    public func previousTrack() {
        guard let player = currentTrack?.player else { return }
        runAppleScript(for: player, command: "previous track")
    }

    public func seek(to seconds: Double) {
        guard let track = currentTrack, seconds.isFinite else { return }
        let clamped = min(max(0, seconds), max(0, track.duration))
        currentTrack?.position = clamped
        let player = track.player
        seekDebounceTask?.cancel()
        seekDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.runAppleScript(for: player, command: String(format: "set player position to %.2f", clamped))
        }
    }

    public func setAppVolume(_ volume: Double) {
        guard let player = currentTrack?.player, volume.isFinite else { return }
        let clamped = min(100, max(0, volume))
        currentTrack?.appVolume = clamped
        volumeDebounceTask?.cancel()
        volumeDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            self?.runAppleScript(for: player, command: "set sound volume to \(Int(round(clamped)))")
        }
    }

    public func toggleShuffle() {
        guard let track = currentTrack else { return }
        let next = !track.isShuffled
        currentTrack?.isShuffled = next
        if track.player == .spotify {
            runAppleScript(for: .spotify, command: "set shuffling to \(next)")
        } else {
            runAppleScript(for: .appleMusic, command: "set shuffle enabled to \(next)")
        }
    }

    public func toggleFavoriteAppleMusic() {
        guard let track = currentTrack, track.player == .appleMusic else { return }
        let next = !track.isFavorited
        currentTrack?.isFavorited = next
        runAppleScript(for: .appleMusic, command: "set favorited of current track to \(next)")
    }

    private func clearTrackState() {
        progressTask?.cancel()
        progressTask = nil
        pausedHideTask?.cancel()
        pausedHideTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        currentTrack = nil
        artworkImage = nil
        artworkData = nil
        currentLyrics = nil
        isLoadingLyrics = false
        lastLyricsTrackKey = nil
        isHiddenFromPillDueToPause = false
        publishLiveActivity()
    }

    private func handleSpotifyFields(stateStr: String, title: String, artist: String, album: String, durationMs: Double, pos: Double, artStr: String?) {
        if stateStr == "Stopped" {
            clearTrackState()
            return
        }
        let artURL = artStr.flatMap(URL.init(string:))
        let prev = currentTrack?.player == .spotify ? currentTrack : nil
        let sameArt = prev?.artworkURL == artURL

        currentTrack = NowPlayingTrack(
            player: .spotify,
            title: title,
            artist: artist,
            album: album,
            duration: max(0, durationMs / 1000.0),
            position: max(0, pos),
            isPlaying: stateStr == "Playing",
            isShuffled: prev?.isShuffled ?? false,
            isFavorited: false,
            appVolume: prev?.appVolume ?? 80,
            artworkURL: artURL
        )
        isHiddenFromPillDueToPause = false
        if !sameArt {
            loadArtwork(url: artURL)
        }
        fetchLyricsIfNeeded()
        syncProgressTimer()
        schedulePausedRetractIfNeeded()
        publishLiveActivity()
    }

    private func handleMusicFields(stateStr: String, title: String, artist: String, album: String, totalTimeMs: Double) {
        if stateStr == "Stopped" {
            clearTrackState()
            return
        }
        let prev = currentTrack?.player == .appleMusic ? currentTrack : nil
        let sameTrack = prev?.title == title && prev?.artist == artist
        if currentTrack?.player != .appleMusic {
            artworkTask?.cancel()
            artworkTask = nil
            artworkImage = nil
            artworkData = nil
        }

        currentTrack = NowPlayingTrack(
            player: .appleMusic,
            title: title,
            artist: artist,
            album: album,
            duration: max(0, totalTimeMs / 1000.0),
            position: sameTrack ? (prev?.position ?? 0) : 0,
            isPlaying: stateStr == "Playing",
            isShuffled: prev?.isShuffled ?? false,
            isFavorited: sameTrack ? (prev?.isFavorited ?? false) : false,
            appVolume: prev?.appVolume ?? 80
        )
        isHiddenFromPillDueToPause = false
        if !sameTrack || artworkImage == nil {
            loadAppleMusicArtworkFallback(title: title, artist: artist)
        }
        fetchLyricsIfNeeded()
        syncProgressTimer()
        schedulePausedRetractIfNeeded()
        publishLiveActivity()
    }

    private func refreshActivePlayer() async {
        // Lightweight check only if Spotify or Music is already running
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        if running.contains("com.spotify.client") {
            queryPlayerState(player: .spotify)
        } else if running.contains("com.apple.Music") {
            queryPlayerState(player: .appleMusic)
        }
    }

    private func queryPlayerState(player: MediaPlayerKind) {
        // Return a structured AppleScript list (locale-independent doubles, immune to title delimiter collisions).
        let script = """
        tell application "\(player.rawValue)"
            if player state is not stopped then
                return {name of current track, artist of current track, duration of current track, player position, player state as string, sound volume}
            end if
        end tell
        """
        scriptQueue.async { [weak self] in
            var error: NSDictionary?
            let compiled = NSAppleScript(source: script)
            guard let desc = compiled?.executeAndReturnError(&error),
                  desc.numberOfItems >= 6 else { return }
            let title = desc.atIndex(1)?.stringValue ?? "Unknown"
            let artist = desc.atIndex(2)?.stringValue ?? ""
            let rawDuration = desc.atIndex(3)?.doubleValue ?? 0
            let duration = player == .spotify ? (rawDuration / 1000.0) : rawDuration
            let position = desc.atIndex(4)?.doubleValue ?? 0
            let stateStr = desc.atIndex(5)?.stringValue ?? ""
            let vol = Double(desc.atIndex(6)?.int32Value ?? 80)

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentTrack = NowPlayingTrack(
                    player: player,
                    title: title,
                    artist: artist,
                    duration: max(0, duration),
                    position: max(0, position),
                    isPlaying: stateStr.lowercased() == "playing",
                    appVolume: min(100, max(0, vol))
                )
                self.fetchLyricsIfNeeded()
                if player == .appleMusic && self.artworkImage == nil {
                    self.loadAppleMusicArtworkFallback(title: title, artist: artist)
                }
                self.syncProgressTimer()
                self.schedulePausedRetractIfNeeded()
                self.publishLiveActivity()
            }
        }
    }

    private func loadArtwork(url: URL?) {
        artworkTask?.cancel()
        artworkTask = nil
        guard let url else {
            artworkImage = nil
            artworkData = nil
            return
        }
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !Task.isCancelled,
                  let img = NSImage(data: data) else { return }
            guard let self, self.currentTrack?.artworkURL == url else { return }
            self.artworkImage = img
            self.artworkData = data
            self.publishLiveActivity()
        }
    }

    public func retryLyrics() {
        lastLyricsTrackKey = nil
        fetchLyricsIfNeeded()
    }

    private func fetchLyricsIfNeeded() {
        guard let track = currentTrack else {
            lyricsTask?.cancel()
            lyricsTask = nil
            currentLyrics = nil
            isLoadingLyrics = false
            lastLyricsTrackKey = nil
            return
        }
        let key = "\(track.artist.lowercased())|\(track.title.lowercased())"
        if key == lastLyricsTrackKey {
            return
        }
        lastLyricsTrackKey = key
        lyricsTask?.cancel()
        currentLyrics = nil
        isLoadingLyrics = true

        let title = track.title
        let artist = track.artist
        let album = track.album
        let duration = track.duration
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            let fetched = await self.lyricsClient.fetchLyrics(
                title: title,
                artist: artist,
                album: album,
                duration: duration
            )
            guard !Task.isCancelled else { return }
            let currentKey = self.currentTrack.map { "\($0.artist.lowercased())|\($0.title.lowercased())" }
            guard currentKey == key else { return }
            self.currentLyrics = fetched
            self.isLoadingLyrics = false
        }
    }

    private func loadAppleMusicArtworkFallback(title: String, artist: String) {
        artworkTask?.cancel()
        artworkTask = nil
        let query = [title, artist].filter { !$0.isEmpty }.joined(separator: " ")
        guard !query.isEmpty else { return }
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "1")
        ]
        guard let searchURL = components?.url else { return }
        let expectedKey = "\(artist.lowercased())|\(title.lowercased())"

        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: searchURL),
                  !Task.isCancelled,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]],
                  let rawArt = results.first?["artworkUrl100"] as? String,
                  let artURL = URL(string: rawArt.replacingOccurrences(of: "100x100", with: "300x300")),
                  let (imgData, _) = try? await URLSession.shared.data(from: artURL),
                  !Task.isCancelled,
                  let img = NSImage(data: imgData) else { return }
            guard let self else { return }
            let currentKey = self.currentTrack.map { "\($0.artist.lowercased())|\($0.title.lowercased())" }
            guard currentKey == expectedKey else { return }
            self.artworkImage = img
            self.artworkData = imgData
            self.publishLiveActivity()
        }
    }

    private func syncProgressTimer() {
        progressTask?.cancel()
        progressTask = nil
        guard currentTrack?.isPlaying == true else { return }
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self else { break }
                if var track = self.currentTrack, track.isPlaying {
                    track.position = min(track.duration, track.position + 0.25)
                    self.currentTrack = track
                }
            }
        }
    }

    private func publishLiveActivity() {
        guard let track = currentTrack, !isHiddenFromPillDueToPause else {
            activitiesContinuation?.yield([])
            return
        }
        activitiesContinuation?.yield([
            LiveActivityItem(
                id: "now-playing-active",
                moduleID: id,
                title: track.title,
                subtitle: track.isPlaying ? "▶" : "❚❚",
                iconSystemName: "music.note",
                accentColorName: "green",
                priority: .media,
                isAnimated: track.isPlaying,
                artworkData: artworkData
            )
        ])
    }

    private func runAppleScript(for player: MediaPlayerKind, command: String) {
        let source = """
        tell application "\(player.rawValue)"
            \(command)
        end tell
        """
        executeAppleScript(source, completion: nil)
    }

    private func executeAppleScript(_ source: String, completion: (@Sendable (String?) -> Void)?) {
        scriptQueue.async {
            var error: NSDictionary?
            let script = NSAppleScript(source: source)
            let result = script?.executeAndReturnError(&error)
            completion?(result?.stringValue)
        }
    }

    public func makePeekView(for activityID: String) -> AnyView? {
        AnyView(NowPlayingPeekView(module: self))
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(NowPlayingHomeCardView(module: self))
    }

    public func makeTabView() -> AnyView {
        AnyView(NowPlayingMusicTabView(module: self))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(NowPlayingSettingsView(module: self))
    }
}

private struct NowPlayingSettingsView: View {
    @Bindable var module: NowPlayingModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Now Playing Behavior")
                .font(.headline)
                .foregroundStyle(.white)

            HStack {
                Text("Hide paused track from notch after")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Picker("", selection: $module.pausedHideDelaySeconds) {
                    Text("15s").tag(15)
                    Text("45s (Default)").tag(45)
                    Text("2 min").tag(120)
                    Text("Never").tag(0)
                }
                .labelsHidden()
                .frame(width: 130)
            }
        }
    }
}

private struct NowPlayingPeekView: View {
    let module: NowPlayingModule

    var body: some View {
        HStack(spacing: 10) {
            if let img = module.artworkImage {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "music.note")
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(module.currentTrack?.title ?? "Nothing Playing")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(module.currentTrack?.artist ?? "")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 8) {
                Button { module.previousTrack() } label: {
                    Image(systemName: "backward.fill")
                }
                Button { module.togglePlayPause() } label: {
                    Image(systemName: module.currentTrack?.isPlaying == true ? "pause.fill" : "play.fill")
                }
                Button { module.nextTrack() } label: {
                    Image(systemName: "forward.fill")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
        }
    }
}

private struct NowPlayingHomeCardView: View {
    let module: NowPlayingModule

    var body: some View {
        if let track = module.currentTrack {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 11) {
                    ZStack {
                        if let img = module.artworkImage {
                            Image(nsImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 46, height: 46)
                                .blur(radius: 14)
                                .opacity(0.45)
                            Image(nsImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 46, height: 46)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white.opacity(0.09))
                                .frame(width: 46, height: 46)
                                .overlay {
                                    Image(systemName: "music.note")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(NotchTheme.green)
                                }
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                    }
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

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.system(size: 11))
                            .foregroundStyle(NotchTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if track.player == .appleMusic {
                        Button {
                            module.toggleFavoriteAppleMusic()
                        } label: {
                            Image(systemName: track.isFavorited ? "star.fill" : "star")
                                .font(.system(size: 12))
                                .foregroundStyle(track.isFavorited ? NotchTheme.amber : NotchTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if track.duration > 0 {
                    VStack(spacing: 2) {
                        NotchCapsuleBar(
                            value: track.position / max(1, track.duration),
                            tint: .white,
                            height: 4.5
                        ) { ratio in
                            module.seek(to: ratio * track.duration)
                        }
                        HStack {
                            Text(formatTime(track.position))
                            Spacer()
                            Text(formatTime(track.duration))
                        }
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(NotchTheme.textTertiary)
                    }
                }

                HStack(spacing: 12) {
                    Button { module.toggleShuffle() } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(track.isShuffled ? NotchTheme.green : NotchTheme.textSecondary)
                    }

                    Spacer()

                    Button { module.previousTrack() } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 12))
                    }

                    Button { module.togglePlayPause() } label: {
                        Image(systemName: track.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 28, height: 28)
                            .background(Color.white, in: Circle())
                    }

                    Button { module.nextTrack() } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 12))
                    }

                    Spacer()

                    HStack(spacing: 4) {
                        Image(systemName: "speaker.wave.1.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(NotchTheme.textSecondary)
                        NotchCapsuleBar(
                            value: track.appVolume / 100.0,
                            tint: Color.white.opacity(0.85),
                            height: 3.5
                        ) { ratio in
                            module.setAppVolume(ratio * 100.0)
                        }
                        .frame(width: 44)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                NotchCardHeader("Now Playing", icon: "music.note", tint: NotchTheme.green)
                Spacer(minLength: 4)
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .frame(width: 40, height: 40)
                        .overlay {
                            Image(systemName: "waveform")
                                .foregroundStyle(NotchTheme.textTertiary)
                        }
                    Text("Play Spotify or Apple Music to control playback here.")
                        .font(.system(size: 11))
                        .foregroundStyle(NotchTheme.textSecondary)
                        .lineLimit(2)
                }
            }
        }
    }

    private func formatTime(_ secs: Double) -> String {
        let total = max(0, Int(secs))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
