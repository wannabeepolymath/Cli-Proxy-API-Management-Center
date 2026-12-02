import { describe, expect, test } from 'bun:test';
import { maskAccountName } from '@/features/quota/emailMask';
import type { QuotaFileEntry } from '@/features/quota/logic';
import type { AuthFileItem } from '@/types';
import {
  barItems,
  buildSnapshot,
  formatWhen,
  toAccount,
  type BarAccount,
  type BarSnapshot,
} from '../scripts/quota-bar/model';
import { skipEntries } from '../scripts/quota-bar/cli';

const entry = (type: QuotaFileEntry['type'], name: string): QuotaFileEntry => ({
  type,
  file: { name, type } as AuthFileItem,
});

const claudeOk = (usedPercent: number) => ({
  status: 'success',
  windows: [
    { id: 'five-hour', label: '5-hour session', usedPercent, resetLabel: '17:40' },
  ],
});

describe('quota bar model', () => {
  test('toAccount maps claude windows', () => {
    const name = 'claude-test@proud.gg.json';
    const account = toAccount(entry('claude', name), claudeOk(42));
    expect(account.status).toBe('success');
    expect(account.windows[0]).toEqual({
      label: '5-hour session',
      leftPercent: 58,
      resetLabel: '17:40',
    });
    expect(account.displayName).toBe(maskAccountName(name));
    expect(account.displayName).not.toContain('claude-test@proud');
  });

  test('snapshot keeps failed account with error', () => {
    const bad = entry('codex', 'codex-a@b.com.json');
    const good = entry('codex', 'codex-c@d.com.json');
    const states = new Map<string, unknown>([
      [bad.file.name, { status: 'error', windows: [], error: '401 token expired' }],
      [
        good.file.name,
        {
          status: 'success',
          windows: [
            { id: 'weekly', label: 'Weekly', usedPercent: 72, resetLabel: 'Thu', resetAtMs: 1 },
          ],
        },
      ],
    ]);
    const snapshot = buildSnapshot([bad, good], states, 0);
    const codex = snapshot.providers.find((p) => p.type === 'codex');
    expect(codex?.accounts).toHaveLength(2);
    expect(codex?.accounts[0].error).toBe('401 token expired');
    expect(codex?.total?.loaded).toBe(1);
    expect(codex?.total?.count).toBe(2);
    // 72% used → 28% left, from the one loaded credential.
    // Only the loaded account is in the bar (the failed one has no number to show).
    expect(snapshot.bar).toEqual([{ type: 'codex', leftPercents: [28] }]);
  });

  test('claude uses the weekly limit, not the Fable one', () => {
    const a = entry('claude', 'claude-a@b.com.json');
    const claude = (fableUsed: number, weeklyUsed: number) => ({
      status: 'success',
      windows: [
        { id: 'seven-day-fable', label: 'Fable', usedPercent: fableUsed, resetLabel: '' },
        { id: 'seven-day', label: '7-day', usedPercent: weeklyUsed, resetLabel: '' },
      ],
    });
    const snapshot = buildSnapshot([a], new Map([[a.file.name, claude(5, 40)]]), 0);
    const p = snapshot.providers[0];
    expect(p.total?.leftSum).toBe(60);
    expect(p.accounts[0].primaryLeft).toBe(60);
    expect(snapshot.bar).toEqual([{ type: 'claude', leftPercents: [60] }]);
  });

  test('one refreshed codex account shows the weekly window, like the snapshot', () => {
    const a = entry('codex', 'codex-a@b.com.json');
    const state = {
      status: 'success',
      windows: [
        { id: 'five-hour', label: '5-hour', usedPercent: 13, resetLabel: '' },
        { id: 'weekly', label: 'Weekly', usedPercent: 8, resetLabel: '' },
      ],
    };
    expect(toAccount(a, state).primaryLeft).toBe(92);
    const total = buildSnapshot([a], new Map([[a.file.name, state]]), 0).providers[0].total;
    expect(total).toMatchObject({ leftSum: 92, loaded: 1 });
  });

  test('barItems lists each loaded account, in order, per provider with a total', () => {
    const acct = (primaryLeft: number | null) =>
      ({ status: primaryLeft === null ? 'error' : 'success', primaryLeft }) as BarAccount;
    const provider = (type: 'claude' | 'codex' | 'devin', lefts: (number | null)[], total = true) => ({
      type,
      label: type,
      total: total ? { leftSum: 0, of: lefts.length * 100, loaded: 1, count: lefts.length } : null,
      accounts: lefts.map(acct),
    });
    const snapshot: BarSnapshot = {
      ok: true,
      fetchedAt: 0,
      bar: [],
      providers: [
        provider('claude', [82, 81]),
        provider('codex', [94, null, 26]),
        provider('devin', [50], false), // no weekly total: not in the bar
      ],
    };
    expect(barItems(snapshot)).toEqual([
      { type: 'claude', leftPercents: [82, 81] },
      { type: 'codex', leftPercents: [94, 26] },
    ]);
  });

  test('toAccount keeps the upstream error status (429 drives the app back-off)', () => {
    const account = toAccount(entry('claude', 'claude-x@y.com.json'), {
      status: 'error',
      windows: [],
      error: 'Rate limited',
      errorStatus: 429,
    });
    expect(account.errorStatus).toBe(429);
    expect(toAccount(entry('claude', 'c.json'), claudeOk(10)).errorStatus).toBeNull();
  });

  test('skipEntries drops skipped providers before anything is fetched', () => {
    const entries = [entry('claude', 'a.json'), entry('codex', 'b.json'), entry('claude', 'c.json')];
    expect(skipEntries(entries, ['--skip', 'claude']).map((e) => e.file.name)).toEqual(['b.json']);
    expect(skipEntries(entries, [])).toHaveLength(3);
  });

  test('cli exits 0 with error envelope', async () => {
    const proc = Bun.spawn(['bun', 'scripts/quota-bar/cli.ts', 'snapshot'], {
      env: { ...process.env, CPA_BASE_URL: 'http://127.0.0.1:9', CPA_MANAGEMENT_KEY: 'x' },
      stdout: 'pipe',
    });
    const out = await new Response(proc.stdout).text();
    expect(await proc.exited).toBe(0);
    expect(JSON.parse(out)).toMatchObject({ ok: false, kind: 'unreachable' });
  });

  test('toAccount antigravity validation url', () => {
    const state = (url: string) => ({
      status: 'error',
      groups: [],
      error: 'verify',
      validation: { url },
    });
    const e = entry('antigravity', 'antigravity-x@y.com.json');
    expect(toAccount(e, state('https://accounts.google.com/x')).verificationUrl).toBe(
      'https://accounts.google.com/x'
    );
    expect(toAccount(e, state('https://evil.example/x')).verificationUrl).toBeNull();
  });

  test('reset dates read as month then day, e.g. DEC03, 18:29', () => {
    expect(formatWhen(new Date(2026, 11, 3, 18, 29).getTime())).toBe('DEC03, 18:29');
    expect(formatWhen(new Date(2027, 0, 1, 7, 5).getTime())).toBe('JAN01, 07:05');
    expect(formatWhen(null)).toBeNull();
    expect(formatWhen('not a date')).toBeNull();
  });
});
