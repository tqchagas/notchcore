# Stage 1: Live Activities & Detached Mini-Island Design

**Date:** 2026-12-23
**Scope:** Shell foundation for Dynamic-Island-style Live Activities — detached circular secondary mini-island, semantic compact notch wings, slim expanded Live Activity banners, instant IOKit Charging live activity, AirPods circular battery banner, Pomodoro compact polish, and new EventKit `CalendarModule`.

---

## 1. Goals & Visual Direction

Align NotchCore's collapsed and transient notch states with the reference designs:
1. **Detached Circular Mini-Island:** When 2+ live activities are active while collapsed, the highest-priority activity occupies the main notch wings and the second activity renders as a detached `32×32pt` circular pill (`8pt` to the right of the notch) showing its artwork (e.g. album art) or icon.
2. **Charging Live Activity:** Instant IOKit power-source listener shows `⚡ Charging` on the left wing and `81% [battery]` in green on the right wing for 5 seconds when plugging in (with an optional persistent toggle in Settings).
3. **Countdown Live Activity (Calendar + Pomodoro):** Compact left icon (coral/orange) and monospaced countdown (`0:05`) on the right wing, pushing secondary media to the detached mini-island.
4. **Slim Expanded Live Activity Banners:** Polished `~410pt × (notchHeight + 66pt)` banner for AirPods/Bluetooth connection (`Connected` / `Maya's AirPods Pro` + green circular battery ring `82`), reusable in Stage 3 for Agent Finished (`checkmarkRing`) and Agent Permission cards.

---

## 2. Architecture & Component Changes

### 2.1 `NotchCoreKit` (`ModuleProtocols.swift`, `PermissionCenter.swift`)
- Add `.calendar` case to `PermissionKind` (`displayName: "Calendar"`).
- Add `LiveActivityTrailingAccessory: Equatable, Sendable`:
  - `.auto` (default — preserves current equalizer / agent wave / subtitle behavior)
  - `.battery(percent: Int, isCharging: Bool)`
  - `.text(String)`
- Extend `LiveActivityItem` with default-valued parameters (backwards-compatible):
  - `trailingAccessory: LiveActivityTrailingAccessory = .auto`
  - `compactTitleHidden: Bool = false`
- Add `NotchToastTrailingStyle: Equatable, Sendable`:
  - `.chevron` (default)
  - `.batteryRing(percent: Int)`
  - `.checkmarkRing`
- Extend `NotchToast` with default-valued parameters (backwards-compatible):
  - `trailingStyle: NotchToastTrailingStyle = .chevron`
  - `subtitleAboveTitle: Bool = false`

### 2.2 `NotchShell` (`NotchGeometry.swift`, `NotchRootView.swift`, `NotchWindowController.swift`)
- **Symmetrical Detached Mini-Island Geometry:**
  - `NotchGeometry.detachedIslandDiameter: CGFloat = 32`
  - `NotchGeometry.detachedIslandGap: CGFloat = 8`
  - `NotchGeometry.detachedIslandSlotWidth: CGFloat = 40` (`32 + 8`)
  - When `activityCount >= 2` in `.collapsed` state (no toast/overlay/peek), `NotchGeometry.collapsedSize` reserves `detachedIslandSlotWidth` on both left and right sides of the main notch body so the main notch remains pixel-centered over the physical hardware camera cutout.
  - `NotchGeometry.collapsedMainBodySize(metrics:hasPrimaryActivity:)` computes the exact width of the main notch body (independent of the detached bubble).
  - In `NotchRootView`:
    - When collapsed with `activities.count >= 2` and `!hasDropdownSurface`, wrap the main notch body in an `HStack(spacing: 0)`:
      - Left transparent spacer of width `detachedIslandSlotWidth` (`allowsHitTesting(false)`)
      - Centered main notch body (`collapsedMainBodySize`)
      - Right slot (`8pt` gap + `32×32pt` circular black pill with subtle `white 14%` border, displaying `activities[1]` artwork or icon, clickable to expand notch).
    - Right wing of main notch renders ONLY the primary activity (`activities[0]`), using `trailingAccessory`:
      - `.battery(percent, isCharging)` → green percentage text + capsule battery icon filled proportionally to `percent`.
      - `.auto` / `.text` → existing equalizer / agent wave / monospaced subtitle.
    - Left wing of main notch respects `compactTitleHidden`:
      - When `compactTitleHidden == true`, renders only the icon (no text) so countdown activities stay crisp and uncluttered.
      - When `trailingAccessory` is `.battery`, renders `bolt.fill` (green) + `"Charging"` (white) cleanly without a circle background.
- **Slim Banner (`NotchToastBannerView`):**
  - Supports `subtitleAboveTitle` (small muted caption above bold white title).
  - Supports `trailingStyle`:
    - `.batteryRing(percent)` → `36×36pt` circular progress ring in `NotchTheme.green` with dark track and bold green/white numeric value (`82`).
    - `.checkmarkRing` → `34×34pt` green stroked circle with checkmark icon.
    - `.chevron` → existing subtle right chevron.

### 2.3 `DeviceBatteryModule`
- Conform to `LiveActivityProvider` and `SettingsSectionProvider`.
- Add `keepChargingActivityPersistent: Bool` (persisted in `UserDefaults`, default `false`).
- Register an `IOPSNotificationCreateRunLoopSource` callback on `CFRunLoopGetMain()` in `start()` (and remove in `stop()`/`deinit`) so charger plug/unplug events fire within milliseconds.
- On power-source state change (`isCharging` transitions from `false -> true`):
  - Publish `LiveActivityItem(id: "mac-charging", moduleID: id, title: "Charging", subtitle: "\(pct)%", iconSystemName: "bolt.fill", accentColorName: "green", priority: .alert, trailingAccessory: .battery(percent: pct, isCharging: true), expiresAt: keepChargingActivityPersistent ? nil : Date().addingTimeInterval(5.0))`.
- If `keepChargingActivityPersistent` is `true` while plugged in, update the percentage live without expiration; clear immediately when unplugged.
- On Bluetooth audio device connect (e.g., AirPods Pro):
  - Emit `NotchToast(title: dev.name, subtitle: "Connected", iconSystemName: dev.iconSystemName, accentColorName: "green", targetTabID: "home", duration: 3.8, trailingStyle: dev.percent > 0 ? .batteryRing(percent: dev.percent) : .chevron, subtitleAboveTitle: true)`.

### 2.4 `PomodoroModule`
- Update `publishLiveActivity()` to set `compactTitleHidden: true` so the collapsed notch displays the timer icon on the left wing and monospaced countdown (`0:05`) on the right wing, cleanly matching the reference style.

### 2.5 New `CalendarModule` (`Packages/CalendarModule`)
- Pure, testable `CalendarEventSnapshot` model and `CalendarCountdownFormatter` (extracts meeting join URLs for Zoom/Meet/Teams, selects next upcoming non-all-day event within lead window, formats `M:SS` or `Xm`).
- `CalendarModule` conforms to `LiveActivityProvider`, `PeekContentProvider`, `HomeCardProvider`, `SettingsSectionProvider`.
- Uses `EventKit` (`EKEventStore`):
  - **Opt-in authorization:** Checks `EKEventStore.authorizationStatus(for: .event)` on `start()`. Never triggers a system prompt automatically; if `.notDetermined`, sets `state = .needsPermission(.calendar)` and exposes `requestAccess()` triggered by user action in the Home card or Settings.
  - Subscribes to `Notification.Name.EKEventStoreChanged`.
  - Configurable `leadTimeMinutes: Int` (default `10`, options `5 / 10 / 15 / 30` in Settings).
  - When the next event starts within `leadTimeMinutes` (or started ≤ 2 min ago), emits a `.runningShell` `LiveActivityItem` with `iconSystemName: "calendar.badge.clock"`, `accentColorName: "orange"`, `compactTitleHidden: true`, and live countdown `M:SS`.
  - `PeekContentProvider` shows event title, start time, and a one-click **Join** button if a meeting URL is present.
- Wire into `project.yml`, `App/Info.plist` (`NSCalendarsFullAccessUsageDescription`, `NSCalendarsUsageDescription`), and `App/NotchCoreApp.swift`.

---

## 3. Verification & Testing Plan

- **Unit Tests:**
  - `NotchCoreKitTests`: verify `LiveActivityCoordinator` prioritizes `.alert` (Charging) and `.runningShell` (Timer/Calendar) above `.media` (Now Playing), and expires temporary 5s activities.
  - `NotchShellTests`: verify `NotchGeometry.collapsedSize` and `collapsedMainBodySize` preserve camera symmetry with and without the detached mini-island.
  - `CalendarModuleTests`: verify next-event filtering (ignores all-day and far-future events), `M:SS` countdown formatting, and meeting URL extraction.
- **Build & Test Verification:**
  - Regenerate Xcode project via `xcodegen generate` (if installed) and run `swift test` on affected packages + `xcodebuild` for the full `NotchCore` macOS app target.
