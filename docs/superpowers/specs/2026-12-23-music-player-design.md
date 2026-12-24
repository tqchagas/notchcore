# Stage 2: Full Music Player, Synced Lyrics & Audio Output Switcher Design

**Date:** 2026-12-23
**Scope:** Dedicated `Music` tab in the floating dock pill matching Img 2 — two-column player with rounded artwork, `L` lyrics badge, animated 5-bar waveform, playback controls, synced lyrics via LRCLIB with click-to-seek and expand toggle, and 1-click CoreAudio output device switching.

---

## 1. Architecture & Components

### 1.1 `LyricsEngine.swift` (`NowPlayingModule`)
- `LyricsLine(id, time: TimeInterval, text: String)` and `TrackLyrics(syncedLines, plainLines, isInstrumental)`.
- `LRCParser.parse(_ lrc: String) -> [LyricsLine]`: parses `[mm:ss.xx]` / `[mm:ss.xxx]` timestamps (including multi-timestamp lines like `[00:12.00][01:04.50]Chorus`), sorts chronologically, ignores metadata tags (`[ar:]`, `[ti:]`).
- `LRCParser.activeLineIndex(in lines: [LyricsLine], at position: TimeInterval) -> Int?`: binary/linear lookup returning the latest line with `line.time <= position + 0.15`.
- `LRCLIBClient`: queries `https://lrclib.net/api/get` (track, artist, album, duration) with fallback to `https://lrclib.net/api/search?q=...`, caches results in memory keyed by normalized `artist|title`.

### 1.2 `AudioOutputManager.swift` (`NowPlayingModule`)
- Uses macOS `CoreAudio` (`AudioObjectGetPropertyData` / `AudioObjectSetPropertyData`) with zero external dependencies.
- Lists all active audio output devices (`kAudioDevicePropertyStreamConfiguration` with output channels > 0), identifies transport type (Bluetooth / AirPods, Built-in Speakers, Headphones, HDMI/DisplayPort, USB) for SF Symbol icons, tracks current `kAudioHardwarePropertyDefaultOutputDevice`, and switches output in 1 click.
- Registers a `CoreAudio` property listener on `kAudioHardwarePropertyDevices` and `kAudioHardwarePropertyDefaultOutputDevice` so AirPods/headphones hot-plugging updates live.

### 1.3 `NowPlayingModule` & Full Music Tab UI (`NotchTabProvider`)
- Conforms to `NotchTabProvider` (`tabID = "music"`, `tabTitle = "Music"`, `tabIcon = "play.fill"`).
- Progress ticker upgraded to `250ms` cadence while playing so synced lyrics highlight smoothly.
- Fetches Apple Music artwork via iTunes Search API fallback when Apple Music is active and no artwork URL is provided by `playerInfo`.
- Two-column Music tab view (`NowPlayingMusicTabView`):
  - **Left column:** `62×62` artwork, bold title + `L` badge, artist, 5-bar animated waveform, thin interactive scrubber with timestamps, large playback controls (`prev`, circular `play/pause`, `next`), and compact audio output button (`airplayaudio` + current device name) that toggles the right panel between **Lyrics** and **Audio Output**.
  - **Right column:**
    - *Lyrics mode (default):* top-right expand button (`arrow.up.left.and.arrow.down.right`) to expand lyrics across the full width; centered auto-scrolling synced lyrics with faded neighbors, bold bright active line, click-to-seek, and `♪` indicator.
    - *Audio Output mode:* clean list of CoreAudio output devices with checkmark on active output and 1-click switching.

### 1.4 `NotchShell` Dock Integration
- Add `("music", "Music", "play.fill")` to `NotchRootView.dockTabs` immediately after `Home`.
- Tapping the detached mini-island when Music is the secondary activity opens the `music` tab directly.
