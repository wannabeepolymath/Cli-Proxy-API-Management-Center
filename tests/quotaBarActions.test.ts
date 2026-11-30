import { describe, expect, test } from 'bun:test';
import '../scripts/quota-bar/env';
import type { QuotaFileEntry } from '@/features/quota/logic';
import {
  AnthropicResetGrantUnknownOutcome,
  type AnthropicResetGrantStatus,
} from '@/services/api/claudeResetGrants';
import type { AuthFileItem } from '@/types';
import { runAction, type ActionDeps } from '../scripts/quota-bar/actions';

const ORG = '11111111-2222-3333-4444-555555555555';
const claudeEntry: QuotaFileEntry = {
  type: 'claude',
  file: { name: 'claude-a@b.com.json', type: 'claude', auth_index: '7' } as AuthFileItem,
};
const status: AnthropicResetGrantStatus = {
  eligible: true,
  ineligibleReason: null,
  atLimit: true,
  nextGrantId: 'g1',
  weeklyResetsAt: null,
  cooldownUntil: null,
  grants: [
    {
      id: 'g1',
      label: 'Weekly',
      resetsTotal: 3,
      resetsLeft: 2,
      startsAt: null,
      endsAt: null,
      clears: [],
      paused: false,
      usableNow: true,
      useRequiresLimit: false,
      percentUsed: {},
    },
  ],
};

const deps = (overrides: Partial<ActionDeps> = {}): ActionDeps => ({
  t: ((key: string) => key) as unknown as ActionDeps['t'],
  findEntry: async () => claudeEntry,
  loadAccount: async () => {
    throw new Error('not used');
  },
  resetCodex: async () => {
    throw new Error('not used');
  },
  applyOverage: async () => ({ kind: 'busy' }),
  claude: {
    readStatus: async () => status,
    readOrganization: async () => ORG,
    claim: async () => 'reset',
    resetCooldown: async () => ({ status: 'ok', auth_index: '7' }),
  },
  ...overrides,
});

describe('quota bar actions', () => {
  test('claude-reset unknown outcome returns requestId', async () => {
    const result = await runAction(
      ['claude-reset', '--name', claudeEntry.file.name, '--grant', 'g1'],
      deps({
        claude: {
          ...deps().claude,
          claim: async () => {
            throw new AnthropicResetGrantUnknownOutcome();
          },
        },
      })
    );
    expect(result).toMatchObject({ ok: true, result: 'unknown' });
    expect(typeof (result as { requestId: string }).requestId).toBe('string');
    expect((result as { requestId: string }).requestId.length).toBeGreaterThan(0);
  });

  test('claude-reset retry reuses passed request id', async () => {
    const seen: string[] = [];
    const result = await runAction(
      ['claude-reset', '--name', claudeEntry.file.name, '--grant', 'g1', '--request-id', 'abc_1'],
      deps({
        claude: {
          ...deps().claude,
          claim: async (_authIndex, _org, _grant, requestId) => {
            seen.push(requestId);
            return 'already_used';
          },
        },
      })
    );
    expect(seen).toEqual(['abc_1']);
    expect(result).toMatchObject({ ok: true, result: 'already_used', requestId: 'abc_1' });
  });

  test('claude-reset preflight block is reported, nothing claimed', async () => {
    let claimed = false;
    const result = await runAction(
      ['claude-reset', '--name', claudeEntry.file.name, '--grant', 'missing'],
      deps({
        claude: {
          ...deps().claude,
          claim: async () => {
            claimed = true;
            return 'reset';
          },
        },
      })
    );
    expect(claimed).toBe(false);
    expect(result).toMatchObject({ ok: true, result: 'blocked' });
  });

  test('overage unconfirmed reported', async () => {
    const codexEntry: QuotaFileEntry = {
      type: 'codex',
      file: { name: 'codex-a@b.com.json', type: 'codex' } as AuthFileItem,
    };
    const result = await runAction(
      ['codex-overage', '--name', codexEntry.file.name, '--value', 'true'],
      deps({ findEntry: async () => codexEntry, applyOverage: async () => ({ kind: 'unconfirmed' }) })
    );
    expect(result).toMatchObject({ ok: true, outcome: 'unconfirmed' });
  });

  test('unknown account name fails cleanly', async () => {
    const result = await runAction(
      ['refresh', '--name', 'nope.json'],
      deps({ findEntry: async () => null })
    );
    expect(result).toMatchObject({ ok: false, kind: 'failed' });
  });
});
