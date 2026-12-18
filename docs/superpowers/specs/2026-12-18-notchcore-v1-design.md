# NotchCore v1 — Design Specification

**Date:** 2026-12-18
**Status:** Approved
**Codename:** `NotchCore` (display name centralized in `NotchCoreKit/Branding.swift` and `Info.plist` for easy rebranding)
**Target Platform:** macOS 15.0+ (Sequoia), native Liquid Glass on macOS 26.0+ (Tahoe), Apple Silicon primary (universal compatible)
**Distribution Model:** Unsandboxed direct distribution (Developer ID signed & notarized DMG, Sparkle-ready in future phase)

---

## 1. Product Vision & Scope

**NotchCore** is a 100% native SwiftUI macOS Dynamic Island / Notch command center combining **Notchy's** sleek multi-activity pill, tabbed deep tools, and developer hooks with **Notchfy's** modular card dashboard.

### 1.1 v1 Milestone Scope
This specification covers **Milestone 1 (Core Shell + Dev & AI Suite + Daily Essentials)**:
1. **Core Shell & Multi-Live-Activity Engine** (`NotchCoreKit`, `NotchShell`)
2. **AI Usage Tracker** (`AIUsageModule`) — Claude Code, Codex, Cursor, GitHub Copilot
3. **Agent Activity & Approvals** (`AgentActivityModule` + `notchcore-hook` CLI) — Claude Code & Codex hooks
4. **Shell Activity** (`ShellActivityModule`) — opt-in `zsh` `preexec`/`precmd` hook
5. **Notch Terminal** (`TerminalModule`) — persistent VT100/xterm PTY login shell via `SwiftTerm`
6. **Now Playing** (`NowPlayingModule`) — Spotify & Apple Music + Peek on Hover
7. **Clipboard History** (`ClipboardModule`) — SQLite FTS5, Smart Actions, Permanent Pins, Apple Vision OCR
8. **Face Unlock** (`FaceUnlockModule`) — on-device Apple Vision + liveness + Keychain

### 1.2 Explicitly Deferred (Future Milestones)
All other items from the broader roadmap (Raycast integration/Command Palette, File Shelf, AirDrop, Image/Audio Converter, Screenshot Shelf, Sound Mixer / CoreAudio Process Taps, Synced Lyrics, System HUDs, AirPods/Bluetooth Manager, Pomodoro/Calendar/Reminders, Camera Mirror, Teleprompter, Window Snapping, Knock to Control, Hyper Key, Menu Bar Icon Hiding, DDC/Extra Brightness, Call/Message Island, Notification Mirror, Desktop/Lock Screen Widgets, Developer HTTP API / MCP Server, Sparkle auto-updates) are **out of scope for v1**, but the `NotchCoreKit` module protocols are specifically designed so every one of them plugs in later without modifying `NotchShell`.

---

## 2. Repository & Package Architecture

Approach: **Thin macOS `.app` Shell + Local SwiftPM Feature Packages** managed via `XcodeGen` (`project.yml`).

```text
notch/
├── project.yml                         # XcodeGen spec generating NotchCore.xcodeproj
├── App/
│   ├── NotchCoreApp.swift              # @main entry point, AppDelegate, MenuBarExtra, module wiring
│   ├── Info.plist                      # LSUIElement = YES, usage descriptions (Camera, AppleEvents)
│   └── NotchCore.entitlements          # Unsandboxed (com.apple.security.app-sandbox = false)
├── Helpers/
│   └── notchcore-hook/                 # Tiny native Swift CLI executable bundled in Contents/Helpers/
│       └── main.swift                  # Unix-socket IPC client for Claude Code, Codex & zsh hooks
├── Packages/
│   ├── NotchCoreKit/                   # Core protocols, theme, Keychain, IPC, permissions, logging
│   ├── NotchShell/                     # NSPanel overlay, hardware notch/virtual pill, Live Activities, tabs
│   ├── AIUsageModule/                  # Incremental CLI log parsers, API providers, charts, limit alerts
│   ├── AgentActivityModule/            # Agent lifecycle events, blocking approvals/questions, hook installer
│   ├── ShellActivityModule/            # zsh preexec/precmd hook manager + long-command live activities
│   ├── TerminalModule/                 # SwiftTerm LocalProcessTerminalView + persistent multi-session PTY
│   ├── NowPlayingModule/               # Spotify & Apple Music AppleEvents/DistributedNotifications
│   ├── ClipboardModule/                # NSPasteboard monitor, SQLite FTS5, Smart Actions, Vision OCR
│   └── FaceUnlockModule/               # AVFoundation + Vision enrollment, liveness state machine, Keychain unlock
└── docs/
    └── superpowers/specs/
```

- **`NotchCoreKit`** (zero heavy UI dependencies):
  - Core module & UI composition protocols (`NotchModule`, `LiveActivityProvider`, `PeekContentProvider`, `InteractiveOverlayProvider`, `HomeCardProvider`, `NotchTabProvider`, `NotchTabSectionProvider`, `SettingsSectionProvider`).
  - `LiveActivityCoordinator` (pure state machine: priority ranking, slot budgeting, expiry, and interactive overlay requests — rendered by `NotchShell`).
  - Shared `ModelPricingCatalog` & lightweight JSONL usage-record parser (so both `AIUsageModule` and `AgentActivityModule` compute turn/session costs with zero horizontal module coupling).
  - Services: `KeychainStore`, `PermissionCenter`, `SettingsStore`, `LocalIPCBroker`, `AdaptiveGlassModifier`, structured `os.Logger`.

### 2.1 Dependency Graph & Code-Signing Rules
- **No horizontal feature coupling:** Feature modules depend **only** on `NotchCoreKit` (and third-party packages like `SwiftTerm` exclusively inside `TerminalModule`). Feature modules never import each other.
- `NotchShell` depends **only** on `NotchCoreKit` (never on concrete feature modules).
- `App` is the single composition root that instantiates feature modules and registers them into `ModuleRegistry`.
- **Signing & Hardened Runtime:** Configured with Hardened Runtime enabled (for Developer ID notarization) and a consistent local Apple Development signing identity in `project.yml` so `KeychainStore` items and macOS TCC permissions (Camera, Accessibility, Automation) persist across local rebuilds without resetting.

---

## 3. Core Shell & Module Contracts (`NotchCoreKit` + `NotchShell`)

### 3.1 Module Protocols (`NotchCoreKit`)
Every feature conforms to `NotchModule` and opts into UI/activity extension points:

```swift
public enum ModuleState: Equatable, Sendable {
    case stopped
    case running
    case needsPermission(PermissionKind)
    case degraded(reason: String)
}

@MainActor
public protocol NotchModule: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var iconSystemName: String { get }
    var requiredPermissions: [PermissionKind] { get }
    var state: ModuleState { get }
    var isEnabledByDefault: Bool { get }

    func start() async
    func stop() async
}

@MainActor
public protocol LiveActivityProvider: NotchModule {
    var activitiesStream: AsyncStream<[LiveActivityItem]> { get }
}

@MainActor
public protocol PeekContentProvider: NotchModule {
    /// Returns a compact peek view for the given active Live Activity, or nil if not applicable.
    func makePeekView(for activityID: String) -> AnyView?
}

@MainActor
public protocol InteractiveOverlayProvider: NotchModule {
    /// Emits urgent below-notch interactive overlays (e.g., Agent Allow/Deny approval island).
    /// `OverlayRequest` includes `id`, `priority`, `requiresKeyFocus: Bool`, and a view factory.
    var overlayStream: AsyncStream<OverlayRequest?> { get }
}

@MainActor
public protocol HomeCardProvider: NotchModule {
    var defaultCardOrder: Int { get }
    var cardSize: HomeCardSize { get } // .compact, .wide
    func makeHomeCardView() -> AnyView
}

@MainActor
public protocol NotchTabProvider: NotchModule {
    var tabID: String { get }
    var tabTitle: String { get }
    var tabIcon: String { get }
    var defaultTabOrder: Int { get }
    var requiresKeyFocus: Bool { get } // true for Terminal & Clipboard search
    func makeTabView() -> AnyView
}

public enum SharedTabHost: String, Sendable {
    case ai // Hosted by NotchShell; aggregates sections from AIUsageModule & AgentActivityModule
}

@MainActor
public protocol NotchTabSectionProvider: NotchModule {
    var targetTab: SharedTabHost { get }
    var defaultSectionOrder: Int { get }
    func makeSectionView() -> AnyView
}

@MainActor
public protocol SettingsSectionProvider: NotchModule {
    var settingsOrder: Int { get }
    func makeSettingsView() -> AnyView
}
```

### 3.2 Shared Services (`NotchCoreKit`)
- **`KeychainStore`:** Thin wrapper around Security.framework (`SecItemAdd` / `SecItemCopyMatching` / `SecItemUpdate` / `SecItemDelete`) with service `com.notchcore.app` and `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Used for AI API keys, Face Unlock feature prints, and Face Unlock login password.
- **`PermissionCenter`:** Unified status checker & deep-link opener for Camera (`AVCaptureDevice`), Accessibility (`AXIsProcessTrustedWithOptions`), and Automation/AppleEvents (Spotify / Apple Music).
- **`SettingsStore`:** Typed `@Observable` persistence over `UserDefaults` (module toggles, panel size, pill offsets, Home card order, AI provider order, Face Unlock toggles).
- **`LocalIPCBroker`:** Async Unix Domain Socket server at `~/Library/Application Support/NotchCore/ipc.sock` (file mode `0600`, user-only). Uses newline-delimited JSON frames (`IPCEnvelope`) with two patterns:
  - **Fire-and-forget (`mode: "event"`):** Used by `ShellActivity` and non-blocking `AgentActivity` telemetry.
  - **Request-response (`mode: "request"`, `correlationId`):** Used by blocking `AgentActivity` approvals/questions. If the client disconnects (EOF), the broker emits a `clientDisconnected(correlationId)` event immediately so pending UI prompts auto-clear.
- **`AdaptiveGlassModifier`:**
  - On `#available(macOS 26.0, *)`: applies native SwiftUI **Liquid Glass** (`.glassEffect(.regular.interactive(), in: shape)` with `GlassEffectContainer` for morphing transitions between collapsed pill and expanded panel).
  - On macOS 15.x: applies dark `NSVisualEffectView` (`.hudWindow` + deep obsidian tint + subtle 1px top/inner specular stroke) matching the same geometry and spring animations.

### 3.3 `NotchShell` Windowing, Geometry & Interaction
- **`NotchWindowController`:** Manages a borderless `NSPanel`:
  - `level = .statusBar + 3` (renders cleanly over notch/menu bar), `collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`.
  - **Key-focus policy:** Defaults to `.nonactivatingPanel` so hovering/clicking media or cards never steals focus from the active app. When a tab with `requiresKeyFocus == true` (Terminal, Clipboard search, Agent question input) receives click focus, the panel promotes to key window (`makeKeyAndOrderFront`) and restores previous app focus on collapse.
  - **Screen Capture Privacy:** Optional toggle sets `panel.sharingType = .none` (hidden from standard screen-sharing/recording captures).
- **Hardware Notch vs *Pill on Any Mac*:**
  - Reads `NSScreen.auxiliaryTopLeftArea` and `auxiliaryTopRightArea` on the target display.
  - If hardware notch exists: anchors seamlessly to the notch silhouette (top flush at screen top, concave outer ears + rounded bottom corners).
  - If no notch (Mac mini, iMac, external monitor): renders a floating virtual pill anchored at top-center with configurable width, vertical offset, target display selection, and fullscreen hide/show preference.
- **Interaction States:**
  - `collapsed`: Idle notch or multi-slot Live Activities pill.
  - `peek`: Hovering the collapsed pill (> 180ms debounce) reveals a compact inline preview (e.g., Now Playing mini transport controls or active agent status) without opening the full panel.
  - `expanded`: Resizable hybrid panel (user-adjustable width/height with live preview slider in Settings). Contains:
    - Compact top tab strip: `Home`, `AI`, `Terminal`, `Clipboard`, `Settings` (switchable via click, `⌘1–9`, or horizontal two-finger trackpad swipe).
    - **Home Tab (Notchfy-style):** 2-column modular card grid composed dynamically from all registered `HomeCardProvider`s (`NowPlayingModule`, `AIUsageModule`, `AgentActivityModule`, `ShellActivityModule`), each toggleable and reorderable independently without horizontal imports.
    - **Dedicated Tabs (Notchy-style):** Full-width focused workspaces: `AI` (a `SharedTabHost.ai` container stacking `NotchTabSectionProvider` views from `AIUsageModule` and `AgentActivityModule`), `Terminal` (`TerminalModule`), `Clipboard` (`ClipboardModule`), and `Settings` (aggregating `SettingsSectionProvider` views from all registered modules).
  - **Interactive Overlay Layer:** Renders active `OverlayRequest` items from `InteractiveOverlayProvider` directly below the collapsed notch (e.g., Agent Approval Island / `AskUserQuestion`), escalating `NSPanel` key focus automatically when `request.requiresKeyFocus == true`.
  - Auto-collapse on outside click (configurable) or `Esc` (unless Terminal or a key-focused overlay has active focus, where `Esc` goes to the active input and `⌘W` / clicking outside collapses).
- **Multi-Live-Activity Engine (`LiveActivityCoordinator` in `NotchCoreKit`, rendered by `NotchShell`):**
  - Priority ranks: `100: criticalApproval` (agent waiting for Allow/Deny) > `80: alert` (AI limit warning) > `60: activeAgent` (agent turn running) > `50: runningShell` (long zsh command) > `30: media` (Now Playing).
  - Displays up to `maxVisibleSlots` (default 3, constrained dynamically by available space between notch edge and menu-bar items) side by side on the expanded collapsed-pill wings, widening smoothly with spring physics.

---

## 4. Dev & AI Suite Specifications

### 4.1 `AIUsageModule` — AI Usage Tracker
- **Providers (`AIUsageProvider` protocol):**
  1. **Claude Code:** Incremental JSONL tailer on `~/.claude/projects/**/*.jsonl` (extracts `usage.input_tokens`, `usage.output_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`, model ID, timestamps). Optional Anthropic Admin/API key in Keychain for org usage/rate limits. Tracks 5-hour rolling window & 7-day totals.
  2. **Codex:** Incremental JSONL tailer on `~/.codex/sessions/**/*.jsonl` + optional OpenAI API key in Keychain.
  3. **Cursor:** Reads local auth/plan metadata from `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb` (SQLite `ItemTable` keys for Cursor auth/membership) and/or an optional user-supplied Cursor session/Admin API token in `KeychainStore`, querying `https://cursor.com/api/usage` (or team usage API when Admin key is provided). If the local DB format changes or no token is available, enters `.degraded("Connect Cursor token in Settings")` gracefully.
  4. **GitHub Copilot:** Reads local OAuth credentials from `~/.config/github-copilot/hosts.json` or `~/.config/github-copilot/apps.json` (when present) or an optional user-provided GitHub token in `KeychainStore`, querying `https://api.github.com/copilot_internal/user` for premium-request quota and reset date. If unauthorized/missing scope, prompts for token configuration in Settings rather than failing silently.
- **Incremental Indexing Engine:**
  - Watches directories via `FSEvents` / `DispatchSourceFileSystemObject`.
  - Maintains a lightweight JSON checkpoint map `[filePath: (inode, byteOffset)]` so only appended bytes are ever parsed. Corrupted/partial trailing JSONL lines are buffered until newline completion.
  - Cost estimation uses an embedded, user-editable `model-pricing.json` table (input, output, cache-read, cache-write per 1M tokens).
- **Rate-Limit Alerts:** Configurable warning thresholds (default 80% and 95%) emit a `.alert` Live Activity pill with reset countdown.
- **UI:**
  - **Home Card:** Compact summary of active/top providers with progress bars and today's cost.
  - **AI Tab (Usage section):** Swift Charts bar/area token & cost chart (24h / 7d), per-provider rate-limit window meters, show/hide toggles, and drag-to-reorder provider sections.

### 4.2 `AgentActivityModule` & `notchcore-hook` — Agent Activity & Approvals
- **Bundled CLI Helper (`notchcore-hook`):**
  - Invoked by Claude Code / Codex hooks with subcommand flags (e.g., `notchcore-hook claude --event PreToolUse` or `--event PermissionRequest`, reading hook JSON from `stdin`).
  - Connects to `ipc.sock` with a short connect timeout (250ms). **Fail-safe guarantee:** if NotchCore is not running or socket is unreachable, exits cleanly (`exit 0`, empty stdout) so it never blocks or breaks the user's CLI agent.
  - For non-blocking events (`SessionStart`, `PreToolUse`, `PostToolUse`, `Stop`/`TurnEnd`): writes single JSON frame and exits immediately (< 5ms).
  - For blocking events (`PermissionRequest`, `AskUserQuestion`): writes `mode: "request"` frame and blocks reading response from `ipc.sock`. When the user clicks **Allow**, **Deny**, or submits an answer in the notch, `notchcore-hook` prints the expected hook decision JSON to `stdout` and exits.
  - **Auto-clear on terminal response:** If the user answers directly in the terminal, Claude Code/Codex terminates the hook process, closing the socket. `LocalIPCBroker` detects EOF and `AgentActivityModule` immediately dismisses the approval island.
  - **Per-turn cost without horizontal coupling:** Claude Code hook payloads include `transcript_path`; `AgentActivityModule` tails only the active turn's tail entries using the shared `ModelPricingCatalog` and lightweight JSONL usage parser in `NotchCoreKit` (never importing `AIUsageModule`).
- **Hook Installer / Uninstaller (`SettingsSectionProvider`):**
  - **Claude Code (`~/.claude/settings.json`):** JSON AST mutation with automatic `.bak` backup before first write; merges/removes only NotchCore-tagged entries for `SessionStart`, `PreToolUse`, `PostToolUse`, `Stop`, `PermissionRequest`, and `AskUserQuestion` (full live activity + blocking approvals).
  - **Codex CLI (`~/.codex/config.toml`):** TOML-safe fenced/key updater with automatic `.bak` backup; configures Codex's `notify` hook to invoke `notchcore-hook codex --event notify` for turn activity and cost telemetry. Blocking approvals for Codex are activated only if the installed Codex CLI exposes a compatible pre-tool/approval hook contract; otherwise Codex operates cleanly in live-telemetry mode without breaking CLI execution.
- **UI:**
  - Collapsed pill shows live agent spinner + active tool + turn cost (`LiveActivityProvider`) and hover status (`PeekContentProvider`).
  - Blocking approval emits an `OverlayRequest` (`InteractiveOverlayProvider`) directly below the notch showing agent name, workspace/project, requested command/tool, and **Allow** / **Deny** buttons (plus `requiresKeyFocus = true` answer input for `AskUserQuestion`).
  - Contributes an Agent Feed card to Home (`HomeCardProvider`) and an Agent Activity section to the shared `AI` tab (`NotchTabSectionProvider`).

### 4.3 `ShellActivityModule` — Opt-in `zsh` Shell Activity
- **Installer:** Opt-in toggle adds a fenced block (`# >>> NotchCore Shell Activity >>>` ... `# <<< NotchCore Shell Activity <<<`) to `~/.zshrc` (with backup) that defines `preexec` and `precmd` hooks calling `notchcore-hook shell start|end` asynchronously (`&!`) so prompt latency is **0ms**. Disabling removes the fenced block cleanly.
- **Behavior:**
  - Ignores interactive programs via configurable denylist (`vim`, `nvim`, `nano`, `less`, `man`, `top`, `htop`, `btop`, `ssh`, `tmux`, `claude`, `codex`, `lazygit`).
  - Surfaces a Live Activity pill once execution exceeds `minimumDurationSeconds` (default `3s`) displaying command name + live elapsed time.
  - On `precmd` completion: transitions to a 4-second completion pill (green checkmark or red exit code + total duration) then auto-dismisses.

### 4.4 `TerminalModule` — Notch Terminal
- Powered by **`SwiftTerm`** (`LocalProcessTerminalView`) inside an `NSViewRepresentable` host.
- **Lifecycle Ownership:** `TerminalSessionManager` (owned by `TerminalModule`, independent of SwiftUI view hierarchy) holds active `TerminalSession` instances running `$SHELL -l` in a real PTY (`TERM=xterm-256color`, UTF-8 locale, user's full login environment). Switching tabs or collapsing the notch detaches/reattaches the `NSView` without killing the child process.
- Supports multiple terminal sub-tabs (`+` / `⌘T`, close `⌘W`), configurable font family/size, copy-on-select / `⌘C` / `⌘V`, and clean process termination (`SIGHUP`) on explicit tab close or app quit.

---

## 5. Daily Essentials Specifications

### 5.1 `NowPlayingModule` — Spotify & Apple Music
- **Integration Strategy:** Uses `DistributedNotificationCenter` (`com.spotify.client.PlaybackStateChanged`, `com.apple.Music.playerInfo`) + lightweight AppleEvents (`NSAppleScript` / `ScriptingBridge` on a dedicated serial background queue so UI never stalls). Avoids restricted private `MediaRemote` APIs on macOS 15.4+/26.
- **Capabilities:**
  - Metadata: track title, artist, album, duration, playback state, artwork (`artworkUrl` cached for Spotify; raw image data for Apple Music).
  - Controls: play/pause, previous/next (plus horizontal swipe gesture on album art), seek/scrubbing, shuffle toggle, repeat mode cycle, per-app volume slider (0–100%), and one-tap **Favorite** (`favorited`) in Apple Music.
- **Surfaces & Idle Policy:**
  - Collapsed pill slot: mini album art + subtle animated bars while playing.
  - **Peek on Hover:** compact transport overlay without opening the full panel.
  - **Home Card:** full interactive player with artwork-tinted glass accents.
  - Scrubber interpolation timer runs **only** while `isPlaying == true` AND `(shellState == .expanded || shellState == .peek)`.

### 5.2 `ClipboardModule` — Clipboard History + Smart Actions + Vision OCR
- **Monitor:** Checks `NSPasteboard.general.changeCount` every 400ms (single integer compare, paused if module disabled). Immediately skips pasteboard entries containing `org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType`, or configurable ignored bundle IDs (e.g., 1Password, Keychain Access, Bitwarden).
- **Storage (`ClipboardStore`):**
  - Embedded SQLite (`libsqlite3`) at `~/Library/Application Support/NotchCore/clipboard.sqlite` with an **FTS5** virtual table indexing `plainText`, `pageTitle`, and `ocrText`.
  - Image blobs saved as compressed PNG/JPEG + thumbnails under `Clipboard/media/` with automatic cleanup when unpinned items are pruned.
  - **Retention & Pins:** Configurable max unpinned history (default 200 items). Pinned items (`isPinned = 1`) are exempt from auto-pruning and survive "Clear History".
- **Smart Actions Detector:**
  - `url`: validates `http/https`, asynchronously fetches `<title>` (optional setting, 3s timeout, size-capped HTML head read), displays title card + 1-tap Open.
  - `color`: matches `#RGB`, `#RRGGBB`, `#RRGGBBAA`, `rgb(...)`, `hsl(...)` → displays live color swatch + copy hex/RGB actions.
  - `email`: matches email addresses → 1-tap Compose (`mailto:`).
  - `text`: computes and displays character & word count for long text (> 100 chars).
- **On-Device OCR (`VisionOCRWorker`):**
  - Runs `VNRecognizeTextRequest` (`.accurate`, automatic language detection) on a background serial queue (`.utility` QoS) whenever an image is captured.
  - Saves extracted text into SQLite FTS5 so searching in the **Clipboard tab** instantly matches text inside copied screenshots.
- **Paste Action:** Before expanding the notch, `NotchShell` records `NSWorkspace.shared.frontmostApplication`. Clicking a clipboard entry writes it to `NSPasteboard.general` (tagged internally to prevent duplicate re-capture); optional **Auto-Paste** collapses the notch, reactivates the previously frontmost app, waits for app activation (~60ms timeout-guarded), and then posts `⌘V` via `CGEvent` (requires Accessibility permission).

### 5.3 `FaceUnlockModule` — On-Device Face Unlock
- **Guided Enrollment (~1 min):**
  - Interactive sheet inside Settings guides the user through capturing 5 samples (front, slight left, slight right, slight up, slight down) via `AVCaptureSession` + `VNDetectFaceRectanglesRequest` + `VNDetectFaceLandmarksRequest`.
  - For each aligned face crop, computes a `VNFeaturePrintObservation` (`VNGenerateImageFeaturePrintRequest`) and serializes the feature-print vectors into `KeychainStore`. **Raw camera frames are never written to disk.**
  - User enters their macOS login password once during setup, stored exclusively in `KeychainStore` (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
- **Trigger & Power Hygiene:**
  - Observes `DistributedNotificationCenter` (`com.apple.screenIsLocked`, `com.apple.screenIsUnlocked`) and `NSWorkspace.screensDidWakeNotification`.
  - Camera session starts **only** when `isScreenLocked && isDisplayAwake && !isClamshellClosed && elapsedSinceLock >= manualLockGracePeriod` (default `5s`, preventing immediate re-unlock when manually locking the Mac).
  - Hard camera timeout of `8s` per wake attempt so the camera LED never stays on indefinitely.
- **Liveness & Verification Pipeline (`FaceMatcher`):**
  - Requires at least 2 distinct checks over a short sliding window (~0.8–2.0s):
    1. **Feature-print similarity:** minimum distance below configurable strictness threshold against enrolled feature prints.
    2. **Liveness check:** verifies continuous face presence + either natural eye-blink ratio change (eye landmark EAR delta) OR subtle 3D yaw/pitch pose micro-variation across consecutive frames (defeats static printed/phone photos).
- **Unlock Mechanism & Phase 5 Feasibility Gate (`ScreenUnlockDriver` protocol):**
  - **macOS 15+/26+ Security Reality:** On modern macOS, `loginwindow` / `SecurityAgent` isolates the lock screen from standard user-space `CGEventPost` injection and may suspend user-session `AVCaptureSession` while locked. To avoid building a non-functional feature, Face Unlock isolates the unlock transport behind a `ScreenUnlockDriver` protocol and requires a **mandatory time-boxed feasibility spike at the start of Phase 5** on macOS 26.2:
    1. **Driver A (User-space spike):** Test whether an unsandboxed app with Accessibility can run `AVCaptureSession` while locked and wake/unlock via HID/CGEvent on macOS 26.2.
    2. **Driver B (Production fallback — Authorization Plugin):** If Driver A is blocked by `SecurityAgent` isolation, implement a dedicated macOS `AuthorizationPlugin` bundle (`/Library/Security/SecurityAgentPlugins/NotchCoreAuth.bundle`, installed opt-in via admin authorization in Settings) registered in `system.login.screensaver` / `system.login.console`. `SecurityAgent` invokes the plugin natively on the lock screen with full camera/credential handoff without `CGEvent` hacks.
  - **Safeguards (both drivers):** max 3 failed/timeout cycles followed by a 15s cooldown; hard 8s camera timeout; instant master disable toggle in Settings and Menu Bar; zero raw photos persisted.

---

## 6. Error Handling, Privacy & Observability

| Failure Scenario | Expected Behavior |
|---|---|
| Missing macOS permission (Camera, Accessibility, Automation) | Module enters `.needsPermission(kind)` and shows an inline banner with a 1-click button opening the exact System Settings pane. Other modules keep running normally. |
| `notchcore-hook` called when app is closed or unresponsive | Connect timeout (250ms) → exits `0` cleanly; never freezes `zsh`, Claude Code, or Codex. |
| User answers agent approval in terminal instead of notch | Hook process terminates → Unix socket EOF → `AgentActivityModule` removes the approval island immediately. |
| Corrupted/partial JSONL line in Claude/Codex logs | Byte-offset parser holds incomplete line in buffer and skips malformed JSON lines with a structured warning, without resetting total stats. |
| Spotify / Apple Music not running or AppleEvent denied | `NowPlayingModule` stays idle silently (or `.needsPermission(.automation)` if denied); zero background AppleScript spam. |
| Sensitive clipboard copy (password manager) | Skipped completely before memory/SQLite persistence. |
| Face Unlock false wake or dark room | Camera automatically shuts off after 8s timeout; user unlocks normally via Touch ID or password. |

- **Logging:** Structured `os.Logger` per subsystem (`com.notchcore.shell`, `com.notchcore.aiusage`, `com.notchcore.clipboard`, `com.notchcore.faceunlock`). Sensitive payloads (API keys, passwords, clipboard text, face vectors) are **never** logged (enforced via `.private` / omission).

---

## 7. Testing Strategy

Each SwiftPM package includes its own **Swift Testing** suite runnable via `swift test` without launching the GUI app:
1. **`NotchCoreKitTests`:**
   - `LiveActivityCoordinator`: priority ordering, tie-breaking, slot overflow capping, automatic removal on expiry.
   - `LocalIPCBroker`: fire-and-forget events, correlated request/response round-trip, and EOF cancellation callbacks.
   - `ModelPricingCatalog` & lightweight JSONL usage parser: cost math, cache token pricing, partial/malformed line handling.
2. **`AIUsageModuleTests`:**
   - Incremental JSONL parser with multi-chunk appends, partial trailing lines, malformed lines, inode rotation, rolling 5h window aggregation, and USD cost calculation.
3. **`AgentActivityModuleTests` & `ShellActivityModuleTests`:**
   - Approval lifecycle (request → allow/deny → response JSON) and EOF auto-dismiss.
   - Hook config patcher/uninstaller idempotency for both Claude Code (`~/.claude/settings.json` JSON AST) and Codex (`~/.codex/config.toml` TOML updater), preserving unrelated user hooks.
   - `zsh` fenced-block installer/uninstaller idempotency, minimum duration threshold, and interactive command denylist.
4. **`ClipboardModuleTests`:**
   - SQLite FTS5 search over text + OCR text, pin survival across cap pruning and Clear, concealed pasteboard filtering, and Smart Action classification (URL/color/email/long text).
5. **`FaceUnlockModuleTests`:**
   - Synthetic feature-print distance matching, liveness state machine (rejects static identical frames, accepts blink/head-pose delta), manual-lock grace period, and cooldown enforcement.
6. **Manual Verification Checklist (on macOS 26.2 Mac):**
   - Hardware notch alignment & virtual pill on external display; Liquid Glass appearance; hover peek & swipe tab switching.
   - Real `Claude Code` permission prompt answered from notch AND answered from terminal (verifying auto-clear).
   - Real `zsh` `sleep 5` command surfacing and completing on pill.
   - Real `SwiftTerm` running `nvim` / `btop` surviving tab switch & collapse.
   - Real Spotify & Apple Music playback, scrub, app volume, Favorite.
   - Real screenshot OCR search in Clipboard & Face Unlock enrollment + lock/unlock flow.

---

## 8. Implementation Phasing (for `writing-plans`)

1. **Phase 1 — Foundation:** `XcodeGen` project + `NotchCoreKit` + `NotchShell` (adaptive Liquid Glass, notch/virtual pill, gestures, Home grid, tabs, Live Activity engine, Settings shell).
2. **Phase 2 — IPC & Live Hooks:** `LocalIPCBroker` + `notchcore-hook` binary + `AgentActivityModule` + `ShellActivityModule`.
3. **Phase 3 — Dev Core:** `AIUsageModule` (parsers + Keychain + Swift Charts + alerts) + `TerminalModule` (`SwiftTerm` persistent PTY).
4. **Phase 4 — Daily Essentials:** `NowPlayingModule` (Spotify + Apple Music + Peek) + `ClipboardModule` (SQLite FTS5 + Smart Actions + Vision OCR).
5. **Phase 5 — Biometrics & Polish:** `FaceUnlockModule` (guided enrollment + Vision liveness + Keychain + lock-screen unlock) + end-to-end verification + `.app` build.
