<div align="center">

# NotchCore

**A 100% native SwiftUI Dynamic Island & AI developer command center for macOS.**

[![Platform](https://img.shields.io/badge/macOS-15.0%2B%20Sequoia%20%7C%2026%2B%20Tahoe-000000?style=flat-square&logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6.0%20Strict%20Concurrency-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org/)
[![UI](https://img.shields.io/badge/UI-100%25%20SwiftUI%20%2B%20AppKit-0A84FF?style=flat-square)](#visual-design--dual-looks)
[![Architecture](https://img.shields.io/badge/Architecture-18%20SwiftPM%20Modules-30D158?style=flat-square)](#architecture)
[![Privacy](https://img.shields.io/badge/Privacy-Local--First%20%7C%20Zero%20Telemetry-BF5AF2?style=flat-square)](#permissions--privacy)

</div>

---

**NotchCore** transforms the MacBook hardware notch — or a floating virtual pill on external displays and non-notch Macs — into a fast, zero-bloat productivity hub built specifically for developers and power users.

It combines **iOS-grade Dynamic Island fluid physics**, a **multi-agent AI command center** (Google Antigravity, Claude Code, OpenAI Codex, Cursor, and GitHub Copilot), **Raycast-inspired daily utilities** (Quick Math, Quicklinks, Clipboard Carousel with on-device OCR, Process Killer), and **macOS hardware controls** (Tahoe Volume HUD replacement, AirPods manager, Keep Awake, Keyboard Backlight, and Cleaning Lock) into a single native Apple Silicon app.

---

## Visual Design & Dual Looks

NotchCore is designed around hardware-bezel integration, zero clutter near the webcam cutout, and 120fps SwiftUI spring morphing:

- **Two First-Class Themes (1-Click Switcher):**
  - **Black:** Pure OLED `#000000` hardware-integrated housing with concave top ears (`NotchShape`), `#18181B` obsidian cards, and subtle specular hairlines.
  - **Liquid Glass:** Live native macOS frosted glass (`NSVisualEffectView` behind-window vibrancy) with a smooth pitch-black top bezel fade so the translucent glass still merges seamlessly into the physical MacBook camera notch.
- **6 Customizable Accent Presets:** **Mint** (default), **Purple**, **Blue**, **Amber**, **Rose**, and **White** — live-previewable straight from the `🎚` Look switcher in the notch header or Settings.
- **Floating Detached Bottom Dock Pill:** Navigation lives in a sleek floating capsule right beneath the expanded notch (`Home`, `Agents`, `Tools`, `Clipboard`, `Terminal`, `Kill`, `Captures`), keeping the top bar flanking the physical webcam airy and mathematically locked out of the camera cutout.
- **Smart Hardware Bezel Protection:**
  - Both collapsed Live Activity wings and expanded headers enforce a strict symmetrical **camera no-fly zone** derived from `NSScreen.auxiliaryTopLeftArea` / `auxiliaryTopRightArea`.
  - Automatically collapses immediately whenever macOS TCC permission dialogs (`Accessibility`, `Camera`, `Automation`, `Screen Recording`) or System Settings activate so system prompts are never obscured behind the notch.

---

## Features

### 1. AI Coding Agents Hub & Usage Quotas

Monitor every AI coding session and rate-limit window without switching windows or losing flow:

- **Google Antigravity Integration (100% Official CLI & Lifecycle Hooks):**
  - **Live Quotas (`agy usage --json`):** Tracks **Gemini Models** (5-hour & 7-day rolling limits + exact reset countdowns) and **Claude & GPT 3P pools**, plus daily local token totals parsed from documented `transcript.jsonl` logs.
  - **Live Sessions & Interactive Approvals (`~/.gemini/config/hooks.json`):** Connects globally across Antigravity App, `agy` CLI, and IDE via `SessionStart`, `PreInvocation`, `PreToolUse`, `PostToolUse`, and `Stop` hooks. Shows live tool step timelines, fires toast alerts when Antigravity asks a question or finishes a turn, and optionally lets you click **Allow** or **Deny** on shell commands & file edits straight from the notch (`Monitor Only` / `Shell Commands` / `Shell & File Edits`).
- **Multi-Agent Master-Detail Workspace:**
  - Unites **Antigravity**, **Claude Code** (`~/.claude/settings.json`), and **Codex CLI** (`~/.codex/config.toml`) in a 2-pane split view: active sessions sidebar with status dots (amber = needs interaction, mint = running, gray = finished) on the left, live step timeline and inline `Deny` / `Allow` action bar on the right.
  - Shows an **amber attention badge** on the floating dock's `Agents` icon whenever any agent is blocked on approval or waiting for your reply.
  - Displays live `5h` / `7d` quota pills right in the `Agents` top-right header.
- **Multi-Provider AI Usage Tracker & 3-Zone Proactive Alerts:**
  - Supports **Antigravity** (live `agy usage --json` Gemini Models & 3P pools), **OpenAI Codex** (live `wham/usage` 5h/7d windows + local rollout JSONL fallback), **Claude Code** (incremental JSONL tailer + cost calculation), **Cursor**, and **GitHub Copilot**.
  - **Smart 3-Zone Alert Rules:**
    - `0–69%` **Calm:** Silent (optional toggle to pin your top provider to the collapsed pill).
    - `70–84%` **Heads-up:** Transient amber drop-down toast + optional chime (no persistent pill clutter).
    - `85%+` / `95%+` **Critical:** Drop-down toast + persistent notch pill badge until reset, plus a green confirmation toast when quota refreshes.

### 2. Raycast-Style Productivity

- **Command Palette (`⌃⌥K`):**
  - **Quick Math & Percentages:** Instant recursive-descent calculator supporting parentheses, decimal commas (`12,50 * 4`), and natural percentage expressions (`15% of 890`, `25% de 400`, `200 + 15%`), with Enter-to-copy and recent history.
  - **Custom Quicklinks:** Built-in (`g`, `gh`, `yt`, `gpt`, `claude`, `fig`, `mail`, `cal`) and user-defined site shortcuts with `{query}` search substitution.
  - **App Launcher, Clipboard Search & Actions:** Launch installed apps, search past copies, trigger any NotchCore utility, or type `kill <process>` inline.
- **Process Killer (`Kill` Tab + `kill <query>` in Palette):**
  - Inspired by Raycast's `kill-process`: live CPU & RAM process inspector with Apps-only filter, sort by CPU / Memory / Name, one-click graceful **Kill** (`SIGTERM`) and **Force Kill** (`SIGKILL`), while safely protecting NotchCore itself.
- **Categorized Tools Hub (`Tools` Tab):**
  - Searchable, category-filtered (`All`, `Capture`, `Focus`, `Dev`, `System`) shortcut-badged tile grid giving one-tap access to every tool and quick toggle.

### 3. Rich Workspace Tabs

- **Clipboard History Carousel (`⌃⌥V`):**
  - Horizontal rich card carousel (with 1-click switch to compact List view) backed by **SQLite FTS5** full-text search.
  - Automatically ignores concealed/transient password-manager entries (`org.nspasteboard.ConcealedType`).
  - **Smart Actions & Previews:** Live hex color swatches, async URL page-title cards with one-tap open, email compose, word/character counters, permanent **Starred/Pinned** items that survive Clear, **Apple Vision on-device OCR** inside copied screenshots, and optional Auto-Paste.
- **Captures / Screenshot Shelf (`Captures` Tab):**
  - Watches your macOS screenshot directory automatically + provides 1-tap interactive area capture (`screencapture -i`, auto-collapsing the notch first).
  - Horizontal preview cards with pixel dimensions, drag-and-drop directly into Slack/Figma/Finder, Copy, Reveal in Finder, and **Floating Always-on-Top Pin** windows.
- **Notch Terminal (`Terminal` Tab):**
  - Real VT100/xterm login shell in a PTY powered by [`SwiftTerm`](https://github.com/migueldeicaza/SwiftTerm), supporting multiple concurrent tabs and surviving tab switches or notch collapses without terminating running processes.
- **Camera Mirror (`Mirror` Tab):**
  - Instant local mirrored webcam preview for quick pre-call checks; shuts down the camera session immediately upon leaving the tab.

### 4. Daily Essentials & Hardware Utilities

- **Now Playing:** Spotify & Apple Music controls via official `DistributedNotificationCenter` + AppleEvents — circular album art with ambient glow, animated equalizer bars, Peek on Hover, scrubbing, shuffle, per-app volume, Apple Music Favorite, instant clear on player quit, and configurable pause auto-retract (`15s` / `45s` / `2m` / `Never`).
- **System Volume HUD Replacement:** Intercepts hardware volume and mute keys (`CGEventTap` on `NX_SYSDEFINED`) to **hide the stock macOS Tahoe HUD** and render a pure-black notch volume bar instead (supports `⌥⇧` fine-step adjustments and AirPods output glyph).
- **AirPods & Device Batteries:** MacBook battery charge & low/full-charge alerts alongside paired AirPods / Bluetooth audio device readouts (L/R/Case percentages) with 1-tap Connect/Disconnect.
- **Keep Awake (Caffeine):** Native `IOPMAssertion` presets (`15m`, `30m`, `1h`, `2h`, `∞`), header quick toggle, and an independent 1-click **Caffeine** menu-bar icon beside the clock.
- **Focus Timer & Stopwatch:** Pomodoro presets (`25m`, `5m`), drift-free wall-clock stopwatch, accent-tinted Home countdown, and live collapsed notch pill.
- **System Stats:** Live CPU & Memory ring gauges with a rolling gradient area sparkline on Home.
- **Keyboard Backlight:** Dynamic `CoreBrightness` keyboard illumination control with a compact notch HUD.
- **Keyboard Cleaning Lock & Clean Screen:** Blocks all keyboard input while wiping your Mac (`⌘⎋` instant unlock) plus optional multi-display blackout mode.
- **Face Unlock:** On-device Apple Vision feature prints, multi-frame blink/pose liveness verification, and Keychain-only credential storage behind a pluggable `ScreenUnlockDriver`.
- **Shell Activity:** Opt-in `~/.zshrc` `preexec`/`precmd` hook turning long-running terminal commands (>3s) into live notch activities with zero prompt latency.
- **Menu Bar Detach:** Pop any notch tab out into a standalone macOS menu-bar popover at any time.

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌃⌥K` | Toggle **Command Palette** (Quick Math, Quicklinks, Apps, `kill <process>`) |
| `⌃⌥V` | Toggle **Clipboard History** |
| `⌘1` – `⌘7` | Jump directly to Dock tabs (`Home`, `Agents`, `Tools`, `Clipboard`, `Terminal`, `Kill`, `Captures`) |
| `⌘W` / `Esc` | Collapse the expanded notch |
| `⌘⎋` | Instant unlock during **Keyboard Cleaning Lock** |
| `⌥⇧ + Vol` | Fine-grained volume adjustment on NotchCore Volume HUD |

---

## Architecture

NotchCore uses a **Core + Feature Packages** SwiftPM architecture compiled into a thin XcodeGen host app (`NotchCore.app`) with an embedded CLI hook helper (`Contents/Helpers/notchcore-hook`):

```text
NotchCore.app (App/NotchCoreApp.swift)
├── NotchShell             # NSPanel window controller, NotchShape, Black/Liquid Glass, Floating Dock, Tools Hub
├── NotchCoreKit           # Module protocols, LiveActivityCoordinator, LocalIPCBroker, Design System, Keychain, Settings
├── Helpers/notchcore-hook # Lightweight Unix-socket CLI bridge for Antigravity, Claude Code, Codex & zsh hooks
└── Feature Packages (16 isolated local SwiftPM modules)
    ├── AIUsageModule         (Antigravity agy usage, Codex wham/usage, Claude JSONL, Cursor, Copilot)
    ├── AgentActivityModule   (Multi-session Agents hub, hooks installers, Allow/Deny IPC overlays)
    ├── ShellActivityModule   (Opt-in ~/.zshrc preexec/precmd hook)
    ├── TerminalModule        (Persistent multi-session SwiftTerm PTY)
    ├── CommandPaletteModule  (Quick Math, Quicklinks, App Launcher, inline kill mode)
    ├── ProcessManagerModule  (Live CPU/RAM process table & SIGTERM/SIGKILL)
    ├── ClipboardModule       (SQLite FTS5, Smart Actions, Vision OCR, horizontal card carousel)
    ├── ScreenshotShelfModule (Screenshot watcher, screencapture -i, floating pin windows)
    ├── NowPlayingModule      (Spotify & Apple Music controls, Peek on Hover, pause auto-retract)
    ├── SystemHUDModule       (CGEventTap hardware volume interception replacing stock Tahoe HUD)
    ├── DeviceBatteryModule   (AirPods & Bluetooth battery manager + MacBook battery alerts)
    ├── SystemStatsModule     (CPU/Memory gauges & sparkline)
    ├── PomodoroModule        (Focus presets & drift-free stopwatch)
    ├── KeepAwakeModule       (IOPMAssertion Caffeine + menu-bar toggle)
    ├── UtilitiesModule       (Camera Mirror, Keyboard Backlight, Keyboard Cleaning Lock)
    └── FaceUnlockModule      (On-device Apple Vision enrollment & liveness)
```

### Local Hook IPC Protocol (`notchcore-hook`)

Agent and shell hooks communicate with the running app over a local Unix domain socket at `~/Library/Application Support/NotchCore/ipc.sock`:

- **Fail-Open Safety:** If NotchCore is not running, `notchcore-hook` times out after `250ms` and exits cleanly (`{"decision":"allow"}` for Antigravity `PreToolUse`) so your terminal, shell prompt, or AI agent is never blocked.
- **EOF Auto-Dismiss:** If you approve or cancel a prompt directly inside your terminal/agent UI, the hook process closes its socket and NotchCore dismisses the notch overlay automatically.
- **Supported Config Files (installed/uninstalled idempotently with `.bak` backups):**
  - **Google Antigravity:** `~/.gemini/config/hooks.json`
  - **Claude Code:** `~/.claude/settings.json`
  - **Codex CLI:** `~/.codex/config.toml`
  - **Zsh Shell Activity:** `~/.zshrc`

---

## Permissions & Privacy

NotchCore is **100% local-first** with zero telemetry, zero analytics, and zero third-party cloud relays. All API keys, OAuth tokens, and face prints are stored strictly in the **macOS Keychain**.

Every macOS permission is **optional** and requested only when you enable the specific feature that needs it:

| Permission | Required By | What Happens Without It |
| :--- | :--- | :--- |
| **Accessibility** | System Volume HUD replacement, Keyboard Cleaning Lock, Clipboard Auto-Paste, Face Unlock typing | All other modules work normally; stock macOS Volume HUD stays active. |
| **Automation** | Now Playing controls for Spotify & Apple Music | Read-only metadata still works; transport controls prompt once. |
| **Camera** | Camera Mirror, Face Unlock | Camera never initializes until you open Mirror or enroll Face Unlock. |
| **Screen Recording** | Interactive Screenshot Capture (`screencapture -i`) | Folder watching of native `⌘⇧4` screenshots still works without prompt. |

---

## Download & Install

### Option 1 — Prebuilt App (`.dmg` / `.zip`)

1. Download the latest **`NotchCore-<version>-arm64.dmg`** (or `.zip`) from [**GitHub Releases**](https://github.com/tqchagas/notchcore/releases/latest).
2. Open the `.dmg` and drag **`NotchCore.app`** into **`/Applications`**.
3. **First Launch (unsigned / ad-hoc direct release):** because NotchCore is distributed directly without paid Apple Developer notarization, clear the macOS Gatekeeper quarantine flag once after copying to `/Applications`:

```bash
xattr -cr /Applications/NotchCore.app && open /Applications/NotchCore.app
```

### Option 2 — Build & Install Locally from Source

```bash
git clone https://github.com/tqchagas/notchcore.git
cd notchcore
./scripts/install.sh
```

`./scripts/install.sh` builds an optimized **Release** `NotchCore.app` (plus `.dmg`, `.zip`, and `SHA256SUMS.txt` in `dist/`), installs it to `/Applications/NotchCore.app`, and launches it.

### Launch at Login

Open **Settings** inside the notch (or click the **NotchCore** menu bar icon) and enable **Launch NotchCore at Login**. NotchCore uses Apple's native `SMAppService.mainApp` API and automatically keeps any installed Antigravity, Claude Code, Codex, and `zsh` hook paths synced to `/Applications/NotchCore.app`.

---

## Building & Running (Development)

### Prerequisites

- **macOS 15.0+ (Sequoia)** or **macOS 26+ (Tahoe)** on Apple Silicon (`arm64`)
- **Xcode 26+** (Swift 6.2)
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`)
- *(Optional)* **[Antigravity CLI (`agy`)](https://antigravity.google/)** installed and signed in (`agy login`) for live Antigravity quota tracking

### Build Release Artifacts (`.app`, `.dmg`, `.zip`)

```bash
./scripts/build-release.sh
# Outputs dist/NotchCore.app, dist/NotchCore-<version>-arm64.dmg,
# dist/NotchCore-<version>-arm64.zip, and dist/SHA256SUMS.txt
```

### Build Debug from Source

```bash
# 1. Clone the repository
git clone https://github.com/tqchagas/notchcore.git
cd notchcore

# 2. Generate the Xcode project from project.yml
xcodegen generate

# 3. Build NotchCore.app (compiles all 18 SwiftPM packages + embeds notchcore-hook)
xcodebuild \
  -project NotchCore.xcodeproj \
  -scheme NotchCore \
  -configuration Debug \
  -derivedDataPath .build-xcode \
  -skipPackagePluginValidation \
  build

# 4. Launch NotchCore
open .build-xcode/Build/Products/Debug/NotchCore.app
```

> **Note:** `-skipPackagePluginValidation` is required for non-interactive CLI builds because `SwiftTerm` runs a build-info SwiftPM plugin.

---

## Running Tests

Each core and feature package is independently testable with Swift Testing (`swift test`):

```bash
for pkg in \
  NotchCoreKit \
  NotchShell \
  AIUsageModule \
  AgentActivityModule \
  ShellActivityModule \
  ClipboardModule \
  CommandPaletteModule \
  ProcessManagerModule \
  FaceUnlockModule \
  PomodoroModule \
  KeepAwakeModule; do
  echo "=== Testing $pkg ==="
  swift test --package-path "Packages/$pkg"
done
```

---

## License

Private / personal project. See repository settings for distribution terms.
