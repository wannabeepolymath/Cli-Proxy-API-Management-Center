# Quota menu bar app — design

## Intent
A Mac menu bar icon that lets the user see, at a glance, how much quota is left on every
subscription (all Claude / Codex / xAI / Kimi credentials) without opening the panel.
Private fork feature; never pushed upstream.

## Goals / non-goals / anti-goals
- Goal: click the icon → fresh quota for every account, with reset times. The bar title shows
  the last-fetched totals (e.g. `C 82% · X 64%`).
- Non-goal: launch at login, notifications, auto-refresh timers, quota resets from the menu.
- Anti-goal: anything running in the background. Nothing polls; quotas load **only when the
  icon is clicked**. No duplicate of the panel's per-provider parsing in Swift (it would drift
  from upstream).

## Approaches considered
- A. Menu bar icon opening the panel's Quota page in a web view: least code, not native. Rejected by user.
- **B. Native menu (picked).** A SwiftUI `MenuBarExtra`. On click it runs a one-shot Bun
  script that reuses the panel's own quota code, prints JSON and exits.
- C. Re-implement each provider's quota fetch in Swift: native but duplicates and drifts. Dropped.

## Design
1. `scripts/quota-snapshot.ts` (one-shot, exits when done)
   - Reads `CPA_BASE_URL` (default `http://localhost:8317`) and `CPA_MANAGEMENT_KEY` from env
     (env, not argv, so the key never shows in `ps`).
   - `apiClient.setConfig` → `authFilesApi` list → `classifyQuotaFiles` → each adapter's
     `fetchQuota` + `buildSuccessState` (errors become `buildErrorState`) →
     `buildProviderSummaries` → JSON on stdout. Emails masked with `maskEmailsInText`.
   - Stubs `globalThis.window` with an `EventTarget` so the client's events don't crash in Bun.
2. `macos/QuotaBar/QuotaBar.swift` (single file, `MenuBarExtra` window style)
   - On open: spawn `bun <repo>/scripts/quota-snapshot.ts`, show a spinner, render per provider:
     total (`409% of 500%`), soonest reset, one bar per account. Errors shown inline.
   - Clicking an account opens its own page (‹ back button top-left): plan badge, every limit
     window the panel shows for it (label, % left, % used, reset time), plus extras such as Claude
     extra usage or Codex credits.
   - Account actions mirror the panel's QuotaCard, reusing the panel's own action code via the
     one-shot script (no Swift re-implementation):
     - all: Refresh this account ("Open panel" lives only on the home list)
     - Claude: resets remaining + grant expiry; Reset limits (pick grant → confirm)
     - Codex: manual resets left; Reset quota (confirm); Credits after limit (Allow / Don't allow)
     - Antigravity: Open verification link when verification is required
     - xAI, Kimi, Devin, Meta, Copilot, plugins: view only (same as panel)
   - Management key: asked once, stored in Keychain. List buttons: Refresh, Open panel (no Quit).
   - Visual reference: `.superpowers/brainstorm/*/content/menubar-design-v2.html`.
3. `macos/QuotaBar/build.sh`: `swiftc` → `QuotaBar.app` (LSUIElement, no Dock icon). Built only
   when the user says so.

## Left to the builder
Exact layout spacing and colours (follow macOS defaults); how Bun's path is located
(`/opt/homebrew/bin/bun` or `~/.bun/bin/bun`).
