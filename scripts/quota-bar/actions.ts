/**
 * Per-account actions for the menu bar app, mirroring the panel's QuotaCard
 * buttons. Every safety rule stays in the panel's own modules; this file only
 * parses arguments and shapes results.
 *
 * Session memory the panel keeps in a tab (Claude's ambiguous claim, Codex's
 * unconfirmed overage write) is held by the Swift app and passed back in as
 * `--request-id` / enforced before calling here.
 */

import type { TFunction } from 'i18next';
import { maskAccountName, maskEmailsInText } from '@/features/quota/emailMask';
import type { QuotaFileEntry } from '@/features/quota/logic';
import {
  createResetGrantOperations,
  resetGrantFailureMessageKey,
  ResetGrantPreflightError,
} from '@/features/quota/providers/claude/resetGrantOperations';
import { generateResetGrantRequestId } from '@/features/quota/providers/claude/resetGrantRequestId';
import {
  describeCodexCreditOverageError,
  type CodexCreditOverageOutcome,
} from '@/features/quota/providers/codex/creditOverage';
import { AnthropicResetGrantUnknownOutcome } from '@/services/api/claudeResetGrants';
import type { AuthFileItem } from '@/types';
import { normalizeAuthIndex } from '@/utils/authIndex';
import type { BarAccount, BarError } from './model';

type ResetOpsDeps = NonNullable<Parameters<typeof createResetGrantOperations>[0]>;

export interface ActionDeps {
  t: TFunction;
  findEntry: (name: string) => Promise<QuotaFileEntry | null>;
  loadAccount: (entry: QuotaFileEntry, t: TFunction) => Promise<BarAccount>;
  resetCodex: (entry: QuotaFileEntry, t: TFunction) => Promise<BarAccount>;
  applyOverage: (file: AuthFileItem, value: boolean) => Promise<CodexCreditOverageOutcome>;
  claudeGrants: (entry: QuotaFileEntry) => Promise<BarAccount['claudeReset']>;
  claude: Pick<ResetOpsDeps, 'readStatus' | 'readOrganization' | 'claim' | 'resetCooldown'>;
}

const fail = (message: string): BarError => ({
  ok: false,
  kind: 'failed',
  message: maskEmailsInText(message),
});

const flag = (argv: string[], name: string): string | undefined => {
  const index = argv.indexOf(`--${name}`);
  return index >= 0 ? argv[index + 1] : undefined;
};

async function claudeReset(
  entry: QuotaFileEntry,
  grantId: string,
  passedRequestId: string | undefined,
  deps: ActionDeps
) {
  const authIndex = normalizeAuthIndex(entry.file.auth_index ?? entry.file.authIndex);
  if (!authIndex) return fail('This credential has no auth index');
  let requestId = passedRequestId;
  // One process, one connection: the journal starts empty, so a retry is a fresh
  // preflight that reuses the original request ID (idempotent upstream).
  const operations = createResetGrantOperations({
    revision: () => 0,
    now: () => Date.now(),
    requestId: () => (requestId ??= generateResetGrantRequestId()),
    ...deps.claude,
  });
  try {
    const { code } = await operations.run(entry.file.name, authIndex, grantId);
    // The reset was spent; only clearing the proxy's cooldown failed (same wording as the panel).
    const message =
      code === 'cooldown_clear_failed'
        ? deps.t('auth_files.cooldown_reset_failed', {
            name: maskAccountName(entry.file.name),
            message: deps.t('common.unknown_error'),
          })
        : deps.t(`claude_reset.${code}`);
    return { ok: true, result: code, requestId, message };
  } catch (err: unknown) {
    if (err instanceof AnthropicResetGrantUnknownOutcome) {
      return { ok: true, result: 'unknown', requestId, message: deps.t('claude_reset.unknown') };
    }
    if (err instanceof ResetGrantPreflightError) {
      return {
        ok: true,
        result: 'blocked',
        requestId,
        message: deps.t(resetGrantFailureMessageKey(err), { code: err.reason }),
      };
    }
    throw err;
  }
}

async function codexOverage(entry: QuotaFileEntry, raw: string | undefined, deps: ActionDeps) {
  if (raw !== 'true' && raw !== 'false') return fail('--value must be true or false');
  const outcome = await deps.applyOverage(entry.file, raw === 'true');
  // A fresh process has no earlier write to pin against, so an ambiguous write
  // (may have reached ChatGPT) arrives as failed/unconfirmed. The app pins it.
  if (outcome.kind === 'failed' && outcome.error.code === 'unconfirmed') {
    return {
      ok: true,
      outcome: 'unconfirmed',
      message: describeCodexCreditOverageError(deps.t, outcome.error),
    };
  }
  if (outcome.kind === 'failed') {
    return {
      ok: true,
      outcome: 'failed',
      message: describeCodexCreditOverageError(deps.t, outcome.error),
    };
  }
  return { ok: true, outcome: outcome.kind, value: 'value' in outcome ? outcome.value : undefined };
}

export async function runAction(argv: string[], deps: ActionDeps): Promise<unknown> {
  const [command] = argv;
  const name = flag(argv, 'name');
  if (!name) return fail('--name is required');
  const entry = await deps.findEntry(name);
  if (!entry) return fail(`No credential named ${name}`);

  switch (command) {
    case 'refresh':
      return { ok: true, account: await deps.loadAccount(entry, deps.t) };
    case 'claude-grants':
      if (entry.type !== 'claude') return fail('Not a Claude credential');
      return { ok: true, claudeReset: await deps.claudeGrants(entry) };
    case 'codex-reset':
      if (entry.type !== 'codex') return fail('Not a Codex credential');
      return { ok: true, account: await deps.resetCodex(entry, deps.t) };
    case 'codex-overage':
      if (entry.type !== 'codex') return fail('Not a Codex credential');
      return codexOverage(entry, flag(argv, 'value'), deps);
    case 'claude-reset': {
      if (entry.type !== 'claude') return fail('Not a Claude credential');
      const grantId = flag(argv, 'grant');
      if (!grantId) return fail('--grant is required');
      return claudeReset(entry, grantId, flag(argv, 'request-id'), deps);
    }
    default:
      return fail(`Unknown command: ${command ?? ''}`);
  }
}
