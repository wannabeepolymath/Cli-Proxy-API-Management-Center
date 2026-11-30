import { describe, expect, test } from 'bun:test';
import { maskEmailsInText } from '@/features/quota/emailMask';
import type { QuotaFileEntry } from '@/features/quota/logic';
import type { AuthFileItem } from '@/types';
import { barItems, buildSnapshot, toAccount, type BarSnapshot } from '../scripts/quota-bar/model';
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
    expect(account.displayName).toBe(maskEmailsInText(name));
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
    expect(snapshot.bar).toEqual([{ type: 'codex', leftPercent: 28 }]);
  });

  test('barItems', () => {
    const provider = (type: 'claude' | 'codex', leftSum: number, count: number) => ({
      type,
      label: type,
      total: { leftSum, of: count * 100, loaded: count, count },
      soonestReset: null,
      accounts: [],
    });
    const snapshot: BarSnapshot = {
      ok: true,
      fetchedAt: 0,
      bar: [],
      providers: [provider('claude', 163, 2), provider('codex', 192, 3)],
    };
    expect(barItems(snapshot)).toEqual([
      { type: 'claude', leftPercent: 82 },
      { type: 'codex', leftPercent: 64 },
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
});
