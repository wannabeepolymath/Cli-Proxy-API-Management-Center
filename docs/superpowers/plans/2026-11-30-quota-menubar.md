# Quota Menu Bar App Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A native macOS menu bar app that shows every credential's quota on click and offers the panel's per-account actions.

**Architecture:** A SwiftUI `MenuBarExtra` (window style) spawns a one-shot Bun CLI (`scripts/quota-bar/cli.ts`) on demand. The CLI reuses the panel's provider `data.ts` modules, prints one JSON object to stdout and exits. Session-only safety state (Claude pending claim, Codex unconfirmed overage) lives in the Swift process's memory and is passed back to the CLI as arguments.

**Tech Stack:** Bun 1.3+ (TS, tsconfig `@/` alias), Swift 6 toolchain in Swift 5 language mode / SwiftUI / Security.framework, `swiftc` (no Xcode project).

**Spec:** `docs/superpowers/specs/2026-11-30-quota-menubar-design.md`. Visual reference: `.superpowers/brainstorm/35866-1796033289/content/menubar-design-v4.html`.

## Global Constraints

- Nothing runs in the background. Quotas load only when the icon is clicked or Refresh is pressed.
- Never re-implement provider fetching/parsing in Swift. All provider logic comes from `src/features/quota/providers/*/data.ts` and the existing service modules.
- Do not modify upstream-owned files under `src/`. New code lives in `scripts/quota-bar/`, `macos/QuotaBar/` and `tests/`.
- The CLI must import provider `data.ts` modules directly, never `providers/index.ts`, because that imports TSX/SCSS.
- The management key reaches the CLI only via the env var `CPA_MANAGEMENT_KEY`, never argv. The base URL comes from `CPA_BASE_URL`, default `http://localhost:8317`.
- Emails are always masked with `maskEmailsInText` in CLI output.
- English copy only (the app is private). No new i18n keys.
- Never push. Commit after each task.

## Review Focus

1. Proxy not running or wrong key: one error state in the dropdown ("Can't reach proxy" / "Key rejected — re-enter"), with no crash and no stale data presented as fresh. → Task 1 test `cli exits 0 with error envelope`.
2. One credential fails while others succeed: the failure is shown on its row, and totals count only the loaded ones ("2 of 3 loaded"). → Task 1 test `snapshot keeps failed account with error`.
3. Claude unknown claim outcome: the same request ID is reused on retry, and any other claim on that account is blocked until the app restarts. → Task 2 test `claude-reset unknown outcome returns requestId`, plus Task 3 manual check.
4. Codex overage write unconfirmed: only the same value can be retried in this app session. → Task 2 test `overage unconfirmed reported`.
5. Bun missing or not found: the dropdown says where it looked. → Task 3 manual check.

---

### Task 1: Snapshot CLI (`snapshot` command)

**Files:**
- Create: `scripts/quota-bar/env.ts`: installs `globalThis.window = new EventTarget()` when absent, builds an en-only i18next `t` from `src/i18n/locales/en.json`, and calls `apiClient.setConfig({ apiBase, managementKey })` from env.
- Create: `scripts/quota-bar/model.ts`: pure mapping. Has no network access and no `env.ts` import.
- Create: `scripts/quota-bar/cli.ts`: argv dispatch and JSON stdout.
- Test: `tests/quotaBarModel.test.ts`

**Interfaces (Produces, the JSON contract that Swift decodes in Task 3):**
```ts
export interface BarWindow { label: string; leftPercent: number | null; resetLabel: string | null }
export interface BarFact { label: string; value: string }
export interface BarAccount {
  name: string;            // auth file name (action key)
  displayName: string;     // masked
  status: 'success' | 'error';
  error: string | null;
  plan: string | null;
  primaryLeft: number | null;      // list-row bar
  windows: BarWindow[];
  facts: BarFact[];                // extra usage, credits, subscription end, pay-as-you-go…
  claudeReset: { remaining: number | null; grants: { id: string; label: string; endsAt: string | null; usable: boolean }[] } | null;
  codexResetsAvailable: number | null; // non-null only for codex
  codexOverage: boolean;               // true when the account supports the setting (codexCreditOverageKey != null)
  verificationUrl: string | null;      // googleAccountsUrl(...) for antigravity validation
}
export interface BarProvider { type: QuotaProviderType; label: string; total: { leftSum: number; of: number; loaded: number; count: number } | null; soonestReset: string | null; accounts: BarAccount[] }
export interface BarSnapshot { ok: true; fetchedAt: number; providers: BarProvider[] }
export interface BarError { ok: false; kind: 'unreachable' | 'unauthorized' | 'failed'; message: string }
export function buildSnapshot(entries: QuotaFileEntry[], states: Map<string, unknown>, now: number): BarSnapshot;
export function toAccount(entry: QuotaFileEntry, state: unknown): BarAccount;
export function barTitle(snapshot: BarSnapshot): string; // e.g. "C 82% · X 64%"
```
- `total` comes from `buildProviderSummaries(entries, e => states.get(e.file.name))` (primary window). Providers with no summary get `total: null`.
- `barTitle`: for each provider with a total and `loaded > 0`, the provider label's first letter (Codex → `X`, to match the mockup) plus `round(leftSum / (loaded × 100) × 100)%`, joined with ` · `. Empty string means icon only.
- `toAccount` uses one small mapper per provider type. Each mirrors what that provider's `*QuotaBody.tsx` renders: Claude/Codex/xAI/Kimi `windows`, Antigravity groups, Devin/Meta/Copilot/plugin fields, and any facts.
- Provider order follows `QUOTA_TAB_ORDER`. Providers with zero entries are omitted.

**Steps:**
- [ ] Write the tests in `tests/quotaBarModel.test.ts`:
  - `toAccount maps claude windows`: a success state with windows `[{label:'5-hour session', usedPercent:42, resetLabel:'17:40'}]` gives `windows[0].leftPercent === 58` and a masked `displayName` (`claude-t•••@p•••.gg.json` from `claude-test@proud.gg.json`).
  - `snapshot keeps failed account with error`: one codex error state (`error:'401 token expired'`) and one success at 72% used give a provider with `accounts.length === 2`, `total.loaded === 1` and `total.count === 2`.
  - `barTitle`: claude 163/200 and codex 192/300 give `'C 82% · X 64%'`.
  - `toAccount antigravity validation url`: a validation url `https://accounts.google.com/x` gives `verificationUrl` with that URL, and a non-Google url gives `null`.
- [ ] Run `bun test tests/quotaBarModel.test.ts`. Expected: FAIL (module missing).
- [ ] Implement `model.ts`.
- [ ] Implement `env.ts` and `cli.ts snapshot`: list auth files with `authFilesApi.list()`, then `classifyQuotaFiles`, then for each entry the provider CONFIG's `fetchQuota(file, t)` → `buildSuccessState`. On failure, use `buildErrorState(message, getStatusFromError(err))`. Run all entries in parallel. For Claude successes, also call `readClaudeResetGrants(authIndex)` and treat a failure as `claudeReset: null`. Print `BarSnapshot` or `BarError`. Exit code is always 0 because the envelope carries status. A 401 from the management API maps to `unauthorized`, and ECONNREFUSED maps to `unreachable`.
- [ ] Add the test `cli exits 0 with error envelope`: spawn `bun scripts/quota-bar/cli.ts snapshot` with `CPA_BASE_URL=http://127.0.0.1:9` and assert stdout parses to `{ok:false, kind:'unreachable'}`.
- [ ] Run `bun test tests/quotaBarModel.test.ts`. Expected: PASS. Then run `bun run type-check` and `bun run lint`. Expected: no new errors.
- [ ] Commit: `feat(quota-bar): one-shot snapshot CLI for the menu bar app`.

### Task 2: Action commands

**Files:** Modify `scripts/quota-bar/cli.ts`. Test: extend `tests/quotaBarModel.test.ts`, and inject deps through the exported `runAction(argv, deps)`.

**Interfaces:** Every command prints `{ ok: true, account: BarAccount, ...extra }` or a `BarError`.
- `refresh --name <file>` re-fetches one account.
- `codex-reset --name <file>` calls `CODEX_CONFIG.resetQuota(file, t)` and returns the fresh account.
- `codex-overage --name <file> --value true|false` calls `applyCodexCreditOverage(file, value)`. It returns `{ outcome: 'applied'|'unconfirmed'|'failed'|'busy'|'stale', value?: boolean, message?: string }`. For `failed`, `message` comes from `describeCodexCreditOverageError` in English.
- `claude-reset --name <file> --grant <id> [--request-id <id>]` uses `createResetGrantOperations({...defaults, requestId: () => passedId ?? generateResetGrantRequestId()})` and `.run(name, authIndex, grantId)`. It returns `{ result: code, requestId }`. When the claim throws `AnthropicResetGrantUnknownOutcome`, it returns `{ result: 'unknown', requestId }`. A `ResetGrantPreflightError` gives `{ result: 'blocked', message }`.

**Steps:**
- [ ] Write the tests with fake deps:
  - `claude-reset unknown outcome returns requestId`: a claim that throws `AnthropicResetGrantUnknownOutcome` gives `result:'unknown'` and the generated id.
  - `claude-reset retry reuses passed request id`: with `--request-id abc_1`, the claim receives `'abc_1'`.
  - `overage unconfirmed reported`: the apply result `{kind:'unconfirmed'}` gives `outcome:'unconfirmed'`.
- [ ] Run them. Expected: FAIL.
- [ ] Implement the commands.
- [ ] Run the tests, `bun run type-check` and `bun run lint`. Expected: PASS.
- [ ] Commit: `feat(quota-bar): account action commands`.

### Task 3: SwiftUI menu bar app

**Files:**
- Create `macos/QuotaBar/QuotaBarApp.swift`: `@main` App with a `MenuBarExtra` (`.window` style) whose label is the icon plus `barTitle`.
- Create `macos/QuotaBar/Views.swift`: list view, account view, Claude reset sheet, Codex reset confirm, overage sheet, and key prompt. These match mockup v4.
- Create `macos/QuotaBar/Bridge.swift`: finds bun at `~/.bun/bin/bun`, `/opt/homebrew/bin/bun` or `/usr/local/bin/bun`. Runs `cli.ts` with the env key via `Process`, then decodes the `Codable` mirrors of the Task 1/2 types. Repo path is baked in at build time.
- Create `macos/QuotaBar/Keychain.swift`: generic password, service `QuotaBar`, account `management-key`.
- Create `macos/QuotaBar/build.sh`: `swiftc -O -parse-as-library *.swift -o QuotaBar.app/Contents/MacOS/QuotaBar`, an `Info.plist` with `LSUIElement=true`, and the repo path from `git rev-parse --show-toplevel` written into a generated `Config.swift`.
- Add `macos/QuotaBar/QuotaBar.app/` and `Config.swift` to `.gitignore`.

**Behavior that must hold:**
- Opening the dropdown (`.onAppear` of the content) triggers `snapshot`. While loading, the last data stays visible with a spinner, and Refresh is disabled.
- Bar colours: green ≥30%, orange <30%, red <10%.
- Claude pending claims are kept in a `[accountName: (grantId, requestId, createdAt)]` dictionary in memory:
  - When a claim's outcome is `unknown`, the account page shows "Retry the same claim" for 10 minutes. The retry passes `--request-id`.
  - After the 10 minutes, Reset limits stays disabled until the app quits.
  - While a claim is pending, any other claim on that account is disabled.
- Codex unconfirmed overage writes are kept in a `[accountName: Bool]` dictionary. While one is set, only the same value can be chosen.
- Errors: `unauthorized` reopens the key prompt, and `unreachable` shows "Can't reach proxy at <url>".
- "Open panel" opens `<base>/management.html` in the default browser. There is no Quit button; ⌘Q works while the dropdown is focused.

**Steps:**
- [ ] Write the files.
- [ ] Run `swiftc -typecheck -parse-as-library macos/QuotaBar/*.swift`. Expected: no errors. (The user approved one compile.)
- [ ] Run `bash macos/QuotaBar/build.sh`, then `open macos/QuotaBar/QuotaBar.app`. Manual check against the proxy: the icon appears, the dropdown loads real data, an account page opens and Back returns, and Refresh works. Do **not** press the Reset or overage buttons on real accounts.
- [ ] Commit: `feat(quota-bar): native SwiftUI menu bar app`.

### Task 4: Final verification

- [ ] Run `bun run test`. The known pre-existing failure `claudeResetGrants.test.ts` ("Object not disposable", Bun 1.3.1 vs the pinned version) is allowed.
- [ ] Run `bun run lint` and `bun run type-check`.
- [ ] Review the whole branch diff with a fresh reviewer.
