/**
 * One-shot CLI behind the macOS menu bar app. Runs one command, prints one
 * JSON object to stdout, exits. Nothing stays running.
 *
 *   CPA_MANAGEMENT_KEY=… bun scripts/quota-bar/cli.ts snapshot
 *
 * The key comes only from the environment so it never shows up in `ps`.
 */

import { createTranslator, readEnv } from './env';
import type { TFunction } from 'i18next';
import { maskEmailsInText } from '@/features/quota/emailMask';
import { classifyQuotaFiles, type QuotaFileEntry } from '@/features/quota/logic';
import { ANTIGRAVITY_CONFIG } from '@/features/quota/providers/antigravity/data';
import { CLAUDE_CONFIG } from '@/features/quota/providers/claude/data';
import { canChooseResetGrant } from '@/features/quota/providers/claude/resetGrantChoice';
import { CODEX_CONFIG } from '@/features/quota/providers/codex/data';
import { COPILOT_CONFIG } from '@/features/quota/providers/copilot/data';
import { DEVIN_CONFIG } from '@/features/quota/providers/devin/data';
import { KIMI_CONFIG } from '@/features/quota/providers/kimi/data';
import { META_CONFIG } from '@/features/quota/providers/meta/data';
import { PLUGIN_CONFIG } from '@/features/quota/providers/plugin/data';
import type { QuotaProviderData, QuotaProviderType } from '@/features/quota/providers/types';
import { XAI_CONFIG } from '@/features/quota/providers/xai/data';
import { authFilesApi } from '@/services/api/authFiles';
import { applyCodexCreditOverage } from '@/features/quota/providers/codex/creditOverage';
import {
  claimClaudeResetGrant,
  readClaudeOrganization,
  readClaudeResetGrants,
} from '@/services/api/claudeResetGrants';
import { runAction, type ActionDeps } from './actions';
import { apiClient } from '@/services/api/client';
import type { AuthFileItem } from '@/types';
import { normalizeAuthIndex } from '@/utils/authIndex';
import { getStatusFromError } from '@/utils/quota';
import {
  buildSnapshot,
  toAccount,
  type BarAccount,
  type BarError,
  type BarSnapshot,
  type Translate,
} from './model';

type AnyConfig = QuotaProviderData<unknown, unknown>;
export const CONFIGS = {
  antigravity: ANTIGRAVITY_CONFIG,
  claude: CLAUDE_CONFIG,
  codex: CODEX_CONFIG,
  copilot: COPILOT_CONFIG,
  devin: DEVIN_CONFIG,
  kimi: KIMI_CONFIG,
  meta: META_CONFIG,
  plugin: PLUGIN_CONFIG,
  xai: XAI_CONFIG,
} as unknown as Record<QuotaProviderType, AnyConfig>;

export const errorMessage = (err: unknown) => (err instanceof Error ? err.message : String(err));

export function toBarError(err: unknown, baseUrl: string): BarError {
  const status = getStatusFromError(err);
  const message = errorMessage(err);
  if (status === 401) return { ok: false, kind: 'unauthorized', message: 'Management key rejected' };
  if (status === undefined && /network|ECONNREFUSED|connect|fetch failed|timeout/i.test(message)) {
    return { ok: false, kind: 'unreachable', message: `Can't reach proxy at ${baseUrl}` };
  }
  return { ok: false, kind: 'failed', message: maskEmailsInText(message) };
}

export async function loadState(entry: QuotaFileEntry, t: TFunction): Promise<unknown> {
  const config = CONFIGS[entry.type];
  try {
    return config.buildSuccessState(await config.fetchQuota(entry.file, t));
  } catch (err: unknown) {
    return config.buildErrorState(errorMessage(err), getStatusFromError(err), err);
  }
}

export const authIndexOf = (file: AuthFileItem) =>
  normalizeAuthIndex(file.auth_index ?? file.authIndex);

/** Banked Claude resets; a failed read just hides the reset controls. */
export async function claudeResetFor(
  file: AuthFileItem,
  now: number
): Promise<BarAccount['claudeReset']> {
  const authIndex = authIndexOf(file);
  if (!authIndex) return null;
  try {
    const status = await readClaudeResetGrants(authIndex);
    return {
      remaining: status.grants.reduce((sum, grant) => sum + grant.resetsLeft, 0),
      grants: status.grants.map((grant) => ({
        id: grant.id,
        label: grant.label,
        endsAt: grant.endsAt,
        usable: canChooseResetGrant(status, undefined, grant.id, now),
        left: grant.resetsLeft,
        total: grant.resetsTotal,
      })),
    };
  } catch {
    return null;
  }
}

/** Full account view for one entry: quota plus provider extras. */
export async function loadAccount(entry: QuotaFileEntry, t: TFunction): Promise<BarAccount> {
  const state = await loadState(entry, t);
  const account = toAccount(entry, state, t as unknown as Translate);
  if (entry.type === 'claude' && account.status === 'success') {
    account.claudeReset = await claudeResetFor(entry.file, Date.now());
  }
  return account;
}

export async function listEntries(): Promise<QuotaFileEntry[]> {
  const { files } = await authFilesApi.list();
  return classifyQuotaFiles(files ?? []);
}

/** `--skip claude,xai` leaves providers out entirely (the app backs off after a 429). */
export function skipEntries(entries: QuotaFileEntry[], argv: string[]): QuotaFileEntry[] {
  const index = argv.indexOf('--skip');
  const skip = new Set(index >= 0 ? (argv[index + 1] ?? '').split(',') : []);
  return entries.filter((e) => !skip.has(e.type));
}

/**
 * Quota for every credential. Banked Claude resets are NOT read here: they hit
 * Anthropic's rate-limited usage endpoint again, so the app asks for them only
 * when a Claude account page opens (`claude-grants`).
 */
export async function snapshot(t: TFunction, argv: string[] = []): Promise<BarSnapshot> {
  const entries = skipEntries(await listEntries(), argv);
  const states = new Map(
    await Promise.all(entries.map(async (e) => [e.file.name, await loadState(e, t)] as const))
  );
  return buildSnapshot(entries, states, Date.now(), t as unknown as Translate);
}

export const defaultActionDeps = (t: TFunction): ActionDeps => ({
  t,
  findEntry: async (name) => (await listEntries()).find((e) => e.file.name === name) ?? null,
  loadAccount,
  resetCodex: async (entry, tr) => {
    const data = await CODEX_CONFIG.resetQuota!(entry.file, tr);
    return toAccount(entry, CODEX_CONFIG.buildSuccessState(data), tr as unknown as Translate);
  },
  applyOverage: applyCodexCreditOverage,
  claudeGrants: (entry) => claudeResetFor(entry.file, Date.now()),
  claude: {
    readStatus: readClaudeResetGrants,
    readOrganization: readClaudeOrganization,
    claim: claimClaudeResetGrant,
    resetCooldown: authFilesApi.resetCooldown,
  },
});

export async function main(argv: string[]): Promise<unknown> {
  const { baseUrl, managementKey } = readEnv();
  apiClient.setConfig({ apiBase: baseUrl, managementKey });
  const t = createTranslator();
  try {
    switch (argv[0]) {
      case 'snapshot':
        return await snapshot(t, argv);
      default:
        return await runAction(argv, defaultActionDeps(t));
    }
  } catch (err: unknown) {
    return toBarError(err, baseUrl);
  }
}

if (import.meta.main) {
  const result = await main(process.argv.slice(2));
  process.stdout.write(`${JSON.stringify(result)}\n`);
  process.exit(0);
}
