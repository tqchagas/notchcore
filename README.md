# NotchCore

A 100% native SwiftUI macOS Dynamic Island & developer command center for Apple Silicon (macOS 15+ Sequoia, native Liquid Glass support on macOS 26+ Tahoe).

Built with a modular **Core + Feature Packages** SwiftPM architecture so every capability lives in an isolated, independently testable package.

## Features Included

### Core Shell & Windowing
- **Hardware-Integrated Notch & *Pill on Any Mac*:** Pitch-black `#000000` concave-ear `NotchShape` seamlessly fused with MacBook hardware notches, plus a floating virtual pill on non-notch/external displays.
- **Multi-Live-Activity Engine:** Priority-ranked concurrent activities flanking the camera cutout with animated audio equalizer bars and Peek on Hover.
- **Notch Drop-Down Toasts:** Transient below-notch alerts (clipboard copies, AI rate-limit warnings, AirPods connections, shell command completion) that jump directly to the relevant tab on click.
- **Menu Bar Detach:** Pop any notch tab (`Home`, `AI`, `Search`, `Shelf`, `Clipboard`, `Terminal`, `Mirror`) out into a standalone macOS menu-bar popover, plus a 1-click **Caffeine** button beside the clock.
- **Global Shortcuts:** `⌃⌥K` (Command Palette), `⌃⌥V` (Clipboard History), `⌘1–9` (tab switching), `⌘W` / `Esc` (collapse).

### Raycast-Style Command Palette (`⌃⌥K`)
- **Quick Math & Percentages:** Instant recursive-descent calculator supporting arithmetic, parentheses, PT-BR decimal commas (`12,50 * 4`), and percentages (`15% of 890`, `25% de 400`, `200 + 15%`), with calculation history and Enter-to-copy.
- **Custom Quicklinks:** Built-in and user-defined site shortcuts with `{query}` search placeholders (`g`, `gh`, `yt`, `gpt`, `claude`, `fig`, `mail`, `cal`, plus custom links in Settings).
- **App Launcher, Clipboard Search & Actions:** Launch macOS apps, search clipboard history, and execute any NotchCore action in one keystroke.

### Dev & AI Suite
- **AI Usage Tracker & Proactive Alerts:** Tracks **Claude Code**, **Codex** (live `wham/usage` 5h/7d windows + rollout JSONL), **Google Gemini** (Developer API key / Cloud Code quota), **Cursor**, and **GitHub Copilot** with Swift Charts and 3-tier limit alerts (**70% / 85% / 95%** + chime).
- **Agent Activity & Approvals (`notchcore-hook`):** Bundled native CLI helper over Unix socket (`ipc.sock`) for Claude Code (`~/.claude/settings.json`) and Codex (`~/.codex/config.toml`), supporting live tool turns, turn cost, and blocking Allow/Deny/Answer overlays with instant EOF auto-clear.
- **Shell Activity:** Opt-in `zsh` `preexec`/`precmd` hook turning long-running commands into live notch pills with 0ms prompt latency.
- **Notch Terminal:** Persistent multi-tab VT100/xterm login shell powered by `SwiftTerm` that survives tab switches and notch collapses.

### Daily Essentials & Hardware Utilities
- **Now Playing:** Spotify & Apple Music controls with circular album art, animated equalizer bars, Peek on Hover, cover swipe, scrubbing, shuffle, per-app volume, and Apple Music Favorite.
- **Clipboard History & Smart Actions:** SQLite FTS5 search, permanent Pins surviving Clear, concealed password-manager filtering, async URL `<title>` cards, live hex color swatches, Apple Vision on-device screenshot OCR, filter chips, and optional Auto-Paste.
- **Screenshot Shelf:** Watches macOS screenshots + 1-tap interactive capture (`screencapture -i`), draggable thumbnails, and floating always-on-top Pin windows.
- **System HUDs:** Intercepts hardware volume/mute keys (`CGEventTap`) to replace the stock macOS Tahoe HUD with a pure-black notch bar (supports `⌥⇧` fine steps and AirPods icon).
- **AirPods & Device Batteries:** MacBook battery alerts + paired AirPods/Bluetooth L/R/Case battery readouts with 1-tap Connect/Disconnect.
- **System Stats:** Live CPU & Memory circular ring gauges with rolling sparkline on Home.
- **Pomodoro & Stopwatch:** Focus presets, drift-free wall-clock stopwatch, live notch countdown, and completion chime.
- **Keep Awake (Caffeine):** Native `IOPMAssertion` presets (`15m`, `30m`, `1h`, `2h`, `∞`) + 1-click menu bar icon.
- **Camera Mirror:** Local mirrored webcam check that turns off the camera immediately on leave.
- **Keyboard Backlight:** Dynamic `CoreBrightness` keyboard illumination control + notch HUD.
- **Keyboard Cleaning Lock & Clean Screen:** Locks all keyboard input (`⌘⎋` instant unlock) + optional all-display blackout screen.
- **Face Unlock:** On-device Apple Vision feature prints + multi-frame blink/pose liveness + Keychain storage behind a pluggable `ScreenUnlockDriver`.

## Building & Running

Prerequisites: macOS 15+ (tested on macOS 26.2), Xcode 16+/26+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
# Generate the Xcode project from project.yml
xcodegen generate

# Build NotchCore.app (includes embedded notchcore-hook helper)
xcodebuild -project NotchCore.xcodeproj -scheme NotchCore -configuration Debug -derivedDataPath .build-xcode -skipPackagePluginValidation build

# Launch
open .build-xcode/Build/Products/Debug/NotchCore.app
```

## Running Unit Tests

```bash
for pkg in NotchCoreKit NotchShell AgentActivityModule ShellActivityModule AIUsageModule ClipboardModule FaceUnlockModule PomodoroModule KeepAwakeModule CommandPaletteModule; do
  swift test --package-path "Packages/$pkg"
done
```
