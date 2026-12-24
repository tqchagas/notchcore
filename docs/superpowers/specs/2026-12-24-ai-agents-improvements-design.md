# Stage 3: AI Agents UX Improvements Design (Imgs 3–5)

**Date:** 2026-12-24
**Scope:** Redesign the AI Agents expanded tab into a live *Progress* workspace (matching Img 3), polish the `"<Agent> finished"` slim banner with rounded-square provider badge + green checkmark ring (matching Img 4), and upgrade the `"<Agent> needs your permission"` overlay into a sleek horizontal slim banner with `Deny` / `Allow` pills (matching Img 5).

---

## 1. Visual & Functional Changes

### 1.1 Slim Permission Banner (Img 5 — `AgentApprovalOverlayView` + `NotchShell`)
- **Overlay sizing (`NotchWindowController.swift` + `NotchRootView.swift`):**
  - When `activeOverlay` is a binary permission request (`priority == .criticalApproval && !requiresKeyFocus`), use slim banner dimensions: width `max(collapsed.width, 460pt)`, height `hardwareNotchHeight + 78pt` (instead of `+176pt`).
  - When `requiresKeyFocus == true` (text question input), keep `+136pt` height so the answer field fits comfortably.
- **Layout (`AgentApprovalOverlayView`):**
  - Left: `38×38` rounded-square (`cornerRadius: 10`) provider badge (terracotta `#D97757` for Claude, purple for Antigravity, neutral dark/green for Codex) with small bottom-right circular badge (`hand.raised.fill` in amber).
  - Center: Bold white title (`"Claude needs your permission"`) over warm-orange monospaced command preview (`npm run build`).
  - Right: `Deny` dark capsule pill + `Allow` warm-amber/terracotta capsule pill with bold black text.

### 1.2 Agent Finished Slim Banner (Img 4 — `AgentActivityModule` + `NotchRootView`)
- Turn-completion toasts emit:
  - `title`: `"<ShortBrand> finished"` (e.g., `"Claude finished"`, `"Antigravity finished"`, `"Codex finished"`).
  - `subtitle`: concise summary of completed work + step count (e.g. `"Refactored notch geometry · 3 steps"`).
  - `trailingStyle: .checkmarkRing`.
- In `NotchToastBannerView`: when `trailingStyle == .checkmarkRing`, render the left icon inside a `36×36` rounded-square badge tinted with the provider's accent color and a small green circular checkmark sub-badge at the bottom-right corner.

### 1.3 Redesigned Agents Tab — *Progress* Mode (Img 3 — `AgentTabSectionView`)
- Header strip inside the Agents card:
  - Left: `checklist` icon + `"Progress"` label (or `"Sessions"` in history mode).
  - Right: two circular toggle buttons — **Progress** (green tint when active) and **History** (all sessions master-detail view).
- **Progress view (default):**
  - Provider header row: provider icon + bold name (`Claude` / `Antigravity` / `Codex`) + `•` + current task/project title in warm accent. If multiple sessions exist, small session pills allow 1-click switching.
  - Two-column body:
    - **Left column:** Step checklist (`✓` muted completed steps + `▸` bold white currently running step).
    - **Right column:** Live command card (`>_ <command>` in warm monospace, real-time sub-second elapsed timer `0.75 seconds` via `TimelineView`, and smooth animated orange progress bar). When an approval is pending, shows inline `Deny` / `Allow` pills.
- **History view (secondary toggle):** Keeps the existing 2-pane master-detail sessions list for browsing past turns.
