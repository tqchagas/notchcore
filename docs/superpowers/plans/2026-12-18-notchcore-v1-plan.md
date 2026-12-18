# NotchCore v1 — Implementation Plan

**Spec:** [2026-12-18-notchcore-v1-design.md](../specs/2026-12-18-notchcore-v1-design.md)
**Target:** macOS 15.0+ (Sequoia) with native Liquid Glass on macOS 26.0+ (Tahoe), Apple Silicon primary, unsandboxed `.app` + SwiftPM local packages.

---

## Tooling Prerequisites
- `Xcode 26.2` + `Swift 6.2` (verified)
- `XcodeGen` (`brew install xcodegen` if not present) to generate `NotchCore.xcodeproj` from `project.yml`.

---

## Phase 1 — Foundation (`NotchCoreKit`, `NotchShell`, `App`)

### 1.1 `Packages/NotchCoreKit`
Create SwiftPM package (`macOS(.v15)`, Swift 6 strict concurrency) with targets `NotchCoreKit` and `NotchCoreKitTests`:
- `Branding.swift`: centralized `AppBranding.displayName`, `bundleIdentifier`, `appSupportSubdirectory`, `keychainService`.
- `ModuleProtocols.swift`: `ModuleState`, `PermissionKind`, `NotchModule`, `LiveActivityItem`, `LiveActivityPriority`, `LiveActivityProvider`, `PeekContentProvider`, `OverlayRequest`, `InteractiveOverlayProvider`, `HomeCardSize`, `HomeCardProvider`, `NotchTabProvider`, `SharedTabHost`, `NotchTabSectionProvider`, `SettingsSectionProvider`.
- `ModuleRegistry.swift`: `@MainActor @Observable` registry holding registered modules, aggregating `homeCards`, `tabs`, `tabSections(for:)`, `settingsSections`, and coordinating `start()` / `stop()` per `SettingsStore` enabled toggles.
- `LiveActivityCoordinator.swift`: pure state machine managing active `LiveActivityItem`s, priority ranking (`criticalApproval > alert > activeAgent > runningShell > media`), `maxVisibleSlots` budgeting, automatic expiry, and active `OverlayRequest` selection.
- `KeychainStore.swift`: Security.framework CRUD (`SecItemAdd`, `SecItemCopyMatching`, `SecItemUpdate`, `SecItemDelete`) using `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
- `PermissionCenter.swift`: status checks and System Settings deep-links for `.camera`, `.accessibility`, `.automation`.
- `SettingsStore.swift`: `@Observable` typed wrapper over `UserDefaults` (module enabled flags, panel width/height, virtual pill width/offset/target display/fullscreen behavior, screen-capture privacy toggle, Home card order, AI provider order).
- `LocalIPCBroker.swift`: async Unix Domain Socket server (`~/Library/Application Support/NotchCore/ipc.sock`, mode `0600`) handling newline-delimited JSON `IPCEnvelope` (`event` vs `request` with `correlationId`) and emitting `clientDisconnected(correlationId)` on EOF.
- `ModelPricingCatalog.swift` & `JSONLUsageParser.swift`: embedded default model pricing table (Claude, OpenAI/Codex) + lightweight single-line JSONL usage record extractor shared cleanly between `AIUsageModule` and `AgentActivityModule`.
- `AdaptiveGlassModifier.swift`: `#available(macOS 26.0, *)` native `.glassEffect(.regular.interactive(), in: shape)` + `GlassEffectContainer`, with macOS 15 `NSVisualEffectView` (`.hudWindow` + obsidian tint + specular border) fallback.
- `Logging.swift`: `os.Logger` factory per subsystem (`com.notchcore.*`).
- **Tests (`NotchCoreKitTests`):** `LiveActivityCoordinatorTests`, `LocalIPCBrokerTests`, `ModelPricingCatalogTests`, `JSONLUsageParserTests`.

### 1.2 `Packages/NotchShell`
Create SwiftPM package depending only on `NotchCoreKit` (`NotchShell` + `NotchShellTests`):
- `NotchGeometry.swift`: computes hardware notch frame via `NSScreen.auxiliaryTopLeftArea` / `auxiliaryTopRightArea`, or virtual pill frame (*Pill on Any Mac*) with configurable width, vertical offset, and target display.
- `NotchWindowController.swift`: borderless `NSPanel` (`.statusBar + 3`, `.nonactivatingPanel`, `.canJoinAllSpaces`, `.fullScreenAuxiliary`), key-focus escalation when `requiresKeyFocus` is active, previous-app capture (`frontmostApplication`) for Auto-Paste restoration, and `sharingType = .none` privacy toggle.
- `NotchRootView.swift`: manages `collapsed`, `peek`, and `expanded` states with spring morphing transitions:
  - **Collapsed Pill:** multi-slot Live Activities bar widening dynamically within available menu-bar space.
  - **Peek Overlay:** hover-debounced (>180ms) compact preview rendered via `PeekContentProvider`.
  - **Expanded Hybrid Panel:** top tab strip (`Home`, `AI`, `Terminal`, `Clipboard`, `Settings`) with click, `⌘1–9`, and horizontal swipe; **Home** 2-column modular card grid (`HomeCardProvider`); **AI** `SharedTabHost.ai` container (`NotchTabSectionProvider`); **Settings** container (`SettingsSectionProvider`) + shell geometry/privacy controls.
  - **Interactive Overlay Layer:** renders active `OverlayRequest` directly below the notch (`InteractiveOverlayProvider`).

### 1.3 `App/` & `project.yml`
- `project.yml`: XcodeGen spec with `NotchCore` macOS app target (`LSUIElement = YES`, `com.apple.security.app-sandbox = false`, Hardened Runtime enabled, consistent local signing config), linking all local SwiftPM packages and embedding `notchcore-hook` in `Contents/Helpers/`.
- `App/NotchCoreApp.swift`: `@main` app, `MenuBarExtra` quick toggle & quit, instantiates `ModuleRegistry`, registers modules, starts `NotchWindowController`.

---

## Phase 2 — IPC & Live Hooks (`notchcore-hook`, `AgentActivityModule`, `ShellActivityModule`)

### 2.1 `Helpers/notchcore-hook`
- Standalone Swift executable (`Package.swift` or XcodeGen CLI target) with zero heavy dependencies.
- Subcommands:
  - `notchcore-hook claude --event <EventName>`: reads hook JSON from `stdin`, connects to `ipc.sock` with 250ms timeout (exits `0` silently if NotchCore is not running). Sends `event` for `SessionStart`, `PreToolUse`, `PostToolUse`, `Stop`; sends `request` and blocks for `stdout` decision JSON for `PermissionRequest` / `AskUserQuestion`.
  - `notchcore-hook codex --event notify`: forwards Codex JSON payload as non-blocking `event`.
  - `notchcore-hook shell start|end --cmd <cmd> --exit <code>`: sends lightweight shell lifecycle event.

### 2.2 `Packages/AgentActivityModule`
- Consumes `LocalIPCBroker` stream for `claude` and `codex` events/requests.
- Tails active `transcript_path` tail using `NotchCoreKit.JSONLUsageParser` + `ModelPricingCatalog` for live per-turn cost.
- Publishes active agent spinner + tool + turn cost via `LiveActivityProvider` and hover summary via `PeekContentProvider`.
- Publishes blocking `PermissionRequest` / `AskUserQuestion` via `InteractiveOverlayProvider` (Allow / Deny / answer input with `requiresKeyFocus = true`), auto-dismissing immediately on `clientDisconnected(correlationId)`.
- Contributes Home card (`HomeCardProvider`), `AI` tab feed (`NotchTabSectionProvider` for `.ai`), and Hook Installer/Uninstaller (`SettingsSectionProvider`) patching `~/.claude/settings.json` (JSON AST + `.bak`) and `~/.codex/config.toml` (TOML updater + `.bak`).
- **Tests (`AgentActivityModuleTests`):** approval request/response + EOF dismiss, Claude JSON patcher idempotency, Codex TOML patcher idempotency.

### 2.3 `Packages/ShellActivityModule`
- Listens to `shell` IPC events, filters interactive commands (`vim`, `nvim`, `ssh`, `claude`, `codex`, `top`, `btop`, `lazygit`, etc.), promotes to `LiveActivityProvider` after `minimumDurationSeconds` (default `3s`), shows 4s completion pill on finish.
- Contributes opt-in `~/.zshrc` fenced-block installer/uninstaller (`SettingsSectionProvider`) and recent shell runs (`HomeCardProvider`).
- **Tests (`ShellActivityModuleTests`):** denylist filtering, duration threshold, `~/.zshrc` fenced-block install/uninstall idempotency.

---

## Phase 3 — Dev Core (`AIUsageModule`, `TerminalModule`)

### 3.1 `Packages/AIUsageModule`
- `AIUsageProvider` implementations:
  1. `ClaudeCodeUsageProvider`: incremental `FSEvents` / `DispatchSource` byte-offset tailer on `~/.claude/projects/**/*.jsonl` + optional Anthropic Admin/API key in `KeychainStore`.
  2. `CodexUsageProvider`: incremental byte-offset tailer on `~/.codex/sessions/**/*.jsonl` + optional OpenAI API key in `KeychainStore`.
  3. `CursorUsageProvider`: reads `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb` + optional Cursor token in `KeychainStore` (`https://cursor.com/api/usage`).
  4. `CopilotUsageProvider`: reads `~/.config/github-copilot/hosts.json` / `apps.json` + optional GitHub token in `KeychainStore` (`https://api.github.com/copilot_internal/user`).
- Rolling rate-limit window tracker + configurable alert thresholds (80%, 95%) publishing `.alert` Live Activities.
- UI: `HomeCardProvider` summary card, `NotchTabSectionProvider` (`.ai`) with Swift Charts (24h/7d tokens & cost) + provider meters, `SettingsSectionProvider` (API keys, provider visibility & order, alert thresholds).
- **Tests (`AIUsageModuleTests`):** multi-chunk JSONL byte-offset checkpointing, partial/malformed lines, inode rotation, 5h window aggregation, cost calculation.

### 3.2 `Packages/TerminalModule`
- Depends on `SwiftTerm` (`https://github.com/migueldeicaza/SwiftTerm`).
- `TerminalSessionManager`: owns persistent `LocalProcessTerminalView` sessions (`$SHELL -l`, `TERM=xterm-256color`) outside SwiftUI view lifecycle so tab switches and notch collapses never terminate running shells.
- `NotchTabProvider` (`tabID: "terminal"`, `requiresKeyFocus: true`) with multi-tab bar (`⌘T`, `⌘W`) + `SettingsSectionProvider` (font, size).

---

## Phase 4 — Daily Essentials (`NowPlayingModule`, `ClipboardModule`)

### 4.1 `Packages/NowPlayingModule`
- `DistributedNotificationCenter` (`com.spotify.client.PlaybackStateChanged`, `com.apple.Music.playerInfo`) + serial background AppleEvents/ScriptingBridge controller.
- Controls: play/pause, next/prev (with album-art horizontal swipe), seek/scrubbing, shuffle, repeat, per-app volume, Apple Music `favorited` toggle.
- Timer runs **only** when `isPlaying && (shellState == .expanded || shellState == .peek)`.
- Surfaces: `LiveActivityProvider` (mini artwork + animated bars), `PeekContentProvider` (compact transport), `HomeCardProvider` (full interactive card).

### 4.2 `Packages/ClipboardModule`
- `NSPasteboard.general.changeCount` poller (400ms) skipping `ConcealedType`, `TransientType`, `AutoGeneratedType`, and ignored bundle IDs.
- `ClipboardStore`: embedded `libsqlite3` (`clipboard.sqlite`) with **FTS5** index over `plainText`, `pageTitle`, `ocrText`, plus disk-backed image thumbnails. Pinned items survive cap pruning and "Clear History".
- `SmartActionDetector`: URL (`<title>` fetch), color hex/RGB/HSL swatch, email (`mailto:`), long text word/char count.
- `VisionOCRWorker`: background `.utility` `VNRecognizeTextRequest` indexing copied images into FTS5.
- Auto-Paste: writes selected item (tagged to skip re-capture), collapses notch, reactivates captured `frontmostApplication`, waits up to 60ms for activation, posts `⌘V` via `CGEvent`.
- Surfaces: `NotchTabProvider` (`tabID: "clipboard"`, `requiresKeyFocus: true`) + `SettingsSectionProvider`.
- **Tests (`ClipboardModuleTests`):** FTS5 search (including OCR text), pin survival, concealed-type filtering, Smart Action detection.

---

## Phase 5 — Biometrics & Polish (`FaceUnlockModule` + Final Packaging)

### 5.1 Phase 5 Feasibility Spike (`ScreenUnlockDriver`)
- **Mandatory first step of Phase 5:** Build and test a minimal spike on macOS 26.2 verifying whether an unsandboxed user-space app (`Driver A`) can capture `AVCaptureSession` frames while `screenIsLocked` and submit credentials via `CGEvent`.
- If blocked by `SecurityAgent` isolation, implement `Driver B` (`NotchCoreAuth.bundle` `AuthorizationPlugin` installed to `/Library/Security/SecurityAgentPlugins/` with `project.yml` target & signing rules).

### 5.2 `Packages/FaceUnlockModule`
- `FaceEnrollmentView` (`SettingsSectionProvider`): guided 5-angle capture via `AVCaptureSession` + `VNDetectFaceRectanglesRequest` + `VNDetectFaceLandmarksRequest` + `VNGenerateImageFeaturePrintRequest`; stores only feature prints and login password in `KeychainStore`.
- `FaceMatcher`: multi-frame feature-print distance check + liveness state machine (eye-blink EAR delta or 3D yaw/pitch pose delta across consecutive frames).
- Triggered on `screenIsLocked` + `screensDidWakeNotification` respecting `manualLockGracePeriod` (5s), 8s hard camera timeout, and 3-attempt / 15s cooldown.
- **Tests (`FaceUnlockModuleTests`):** feature-print distance matching, liveness state machine (rejects static frames), grace period, cooldown.

### 5.3 Final Verification & Build
- Run `swift test` across all SwiftPM packages.
- Build `NotchCore.app` via `xcodegen generate && xcodebuild`.
- Execute full manual verification checklist on macOS 26.2.
