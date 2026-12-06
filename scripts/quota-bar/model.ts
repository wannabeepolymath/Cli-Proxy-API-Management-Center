/**
 * Pure mapping from the panel's per-provider quota states to the JSON the
 * macOS menu bar app (macos/QuotaBar) decodes. No network, no globals.
 *
 * Mirrors what each provider's *QuotaBody.tsx renders, flattened into
 * windows (bars) and facts (label/value rows).
 */

import { QUOTA_TAB_ORDER } from '@/features/quota/constants';
import { maskAccountName, maskEmailsInText } from '@/features/quota/emailMask';
import type { QuotaFileEntry } from '@/features/quota/logic';
import { codexCreditOverageKey } from '@/features/quota/providers/codex/creditOverage';
import type { QuotaProviderType } from '@/features/quota/providers/types';
import { buildProviderSummaries } from '@/features/quota/summary';
import { googleAccountsUrl } from '@/services/api/antigravityValidation';
import type {
  AntigravityQuotaState,
  ClaudeQuotaState,
  CodexQuotaState,
  CopilotQuotaState,
  DevinQuotaState,
  KimiQuotaState,
  MetaQuotaState,
  PluginQuotaState,
  XaiQuotaState,
} from '@/types';

export interface BarWindow {
  label: string;
  leftPercent: number | null;
  resetLabel: string | null;
}
export interface BarFact {
  label: string;
  value: string;
}
export interface BarClaudeGrant {
  id: string;
  label: string;
  endsAt: string | null;
  usable: boolean;
  left: number;
  total: number;
}
export interface BarAccount {
  name: string;
  displayName: string;
  status: 'success' | 'error';
  error: string | null;
  /** Upstream HTTP status of a failed load (429 = rate limited). */
  errorStatus: number | null;
  plan: string | null;
  primaryLeft: number | null;
  windows: BarWindow[];
  facts: BarFact[];
  claudeReset: { remaining: number | null; grants: BarClaudeGrant[] } | null;
  codexResetsAvailable: number | null;
  codexOverage: boolean;
  verificationUrl: string | null;
}
export interface BarProvider {
  type: QuotaProviderType;
  label: string;
  total: { leftSum: number; of: number; loaded: number; count: number } | null;
  accounts: BarAccount[];
}
export interface BarItem {
  type: QuotaProviderType;
  /** % left per loaded account, in list order; the menu bar flips through them. */
  leftPercents: number[];
}
export interface BarSnapshot {
  ok: true;
  fetchedAt: number;
  /** Menu bar items: provider logo + each account's % left (see barItems). */
  bar: BarItem[];
  providers: BarProvider[];
}
export interface BarError {
  ok: false;
  kind: 'unreachable' | 'unauthorized' | 'failed';
  message: string;
}

export type Translate = (key: string, params?: Record<string, unknown>) => string;
const identity: Translate = (key) => key;

const PROVIDER_LABELS: Record<QuotaProviderType, string> = {
  claude: 'Claude',
  codex: 'Codex',
  antigravity: 'Antigravity',
  xai: 'xAI',
  kimi: 'Kimi',
  devin: 'Devin',
  meta: 'Meta',
  copilot: 'Copilot',
  plugin: 'Plugins',
};
const clamp = (n: number) => Math.max(0, Math.min(100, n));
const leftFromUsed = (used: number | null | undefined) =>
  typeof used === 'number' && Number.isFinite(used) ? clamp(100 - clamp(used)) : null;
const round = (n: number | null) => (n === null ? null : Math.round(n));

const MONTHS = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
const pad2 = (n: number) => String(n).padStart(2, '0');

/** `DEC03, 18:29` in local time. */
export const formatWhen = (value: number | string | null | undefined): string | null => {
  if (value === null || value === undefined || value === '') return null;
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return null;
  const time = `${pad2(date.getHours())}:${pad2(date.getMinutes())}`;
  return `${MONTHS[date.getMonth()]}${pad2(date.getDate())}, ${time}`;
};
const money = (value: number | null | undefined, currency = 'USD', divisor = 1) => {
  if (typeof value !== 'number') return '--';
  try {
    return new Intl.NumberFormat('en-US', { style: 'currency', currency }).format(value / divisor);
  } catch {
    return `${(value / divisor).toFixed(2)} ${currency}`;
  }
};

type Mapped = Pick<BarAccount, 'plan' | 'windows' | 'facts'> & Partial<BarAccount>;

const mapClaude = (s: ClaudeQuotaState, t: Translate): Mapped => {
  const facts: BarFact[] = [];
  const extra = s.extraUsage;
  if (extra?.isEnabled) {
    facts.push({
      label: 'Extra usage',
      value: `${money(extra.usedCredits, extra.currency ?? 'USD', 100)} of ${money(extra.monthlyLimit, extra.currency ?? 'USD', 100)}`,
    });
  }
  return {
    plan: s.planType ? t(`claude_quota.${s.planType}`) : null,
    windows: (s.windows ?? []).map((w) => ({
      label: w.label,
      leftPercent: leftFromUsed(w.usedPercent),
      resetLabel: formatWhen(w.resetAtMs) ?? (w.resetLabel || null),
    })),
    facts,
  };
};

const mapCodex = (s: CodexQuotaState, t: Translate): Mapped => {
  const facts: BarFact[] = [];
  if (s.creditsUnlimited) facts.push({ label: 'Credits', value: 'Unlimited' });
  else if (s.creditBalance) facts.push({ label: 'Credits', value: s.creditBalance });
  const until = formatWhen(s.subscriptionActiveUntil);
  if (until) facts.push({ label: 'Subscription active until', value: until });
  return {
    plan: s.planType ? t(`codex_quota.plan_${s.planType}`) : null,
    windows: (s.windows ?? []).map((w) => ({
      label: w.label,
      leftPercent: leftFromUsed(w.usedPercent),
      resetLabel: formatWhen(w.resetAtMs) ?? (w.resetLabel || null),
    })),
    facts,
    codexResetsAvailable: s.rateLimitResetCreditsAvailableCount ?? 0,
  };
};

const mapGroups = (s: AntigravityQuotaState): Mapped => ({
  plan: s.subscription?.tierName ?? s.subscription?.plan ?? null,
  windows: (s.groups ?? []).flatMap((g) =>
    g.buckets.map((b) => ({
      label: g.buckets.length > 1 ? `${g.label} · ${b.label}` : g.label,
      leftPercent: clamp(b.remainingFraction * 100),
      resetLabel: formatWhen(b.resetAtMs ?? b.resetTime),
    }))
  ),
  facts: [],
  verificationUrl: googleAccountsUrl(s.validation?.url) ?? null,
});

const mapPlugin = (s: PluginQuotaState): Mapped => ({
  ...mapGroups(s),
  facts: (s.summary ?? []).map((m) => ({
    label: m.label,
    value:
      m.format === 'currency'
        ? money(m.value, m.currency ?? 'USD')
        : `${m.value}${m.unit ? ` ${m.unit}` : ''}`,
  })),
});

const mapXai = (s: XaiQuotaState): Mapped => {
  const b = s.billing;
  if (!b) return { plan: null, windows: [], facts: [] };
  const facts: BarFact[] = [];
  if (typeof b.prepaidBalanceCents === 'number')
    facts.push({ label: 'Prepaid balance', value: money(b.prepaidBalanceCents, 'USD', 100) });
  if (b.onDemandCapCents !== null)
    facts.push({
      label: 'Pay as you go',
      value: `${money(b.onDemandUsedCents, 'USD', 100)} of ${money(b.onDemandCapCents, 'USD', 100)}`,
    });
  return {
    plan: b.planLabel ?? null,
    windows: [
      {
        label: b.periodType === 'monthly' ? 'Monthly credits' : 'Weekly limit',
        leftPercent: leftFromUsed(b.usedPercent ?? b.usagePercent),
        resetLabel: formatWhen(b.resetAtMs ?? b.periodEnd),
      },
    ],
    facts,
  };
};

const mapKimi = (s: KimiQuotaState, t: Translate): Mapped => ({
  plan: s.planName ?? null,
  windows: (s.rows ?? []).map((r) => ({
    label: r.label ?? (r.labelKey ? t(r.labelKey, r.labelParams) : r.id),
    leftPercent: r.limit > 0 ? clamp(((r.limit - r.used) / r.limit) * 100) : null,
    resetLabel: r.resetHint || formatWhen(r.resetAtMs),
  })),
  facts: [],
});

const mapDevin = (s: DevinQuotaState): Mapped => {
  const end = formatWhen(s.planEndMs);
  return {
    plan: s.plan ?? null,
    windows: (s.windows ?? []).map((w) => ({
      label: w.label ?? (w.id === 'daily' ? 'Daily' : 'Weekly'),
      leftPercent: w.remainingPercent === null ? null : clamp(w.remainingPercent),
      resetLabel: formatWhen(w.resetAtMs),
    })),
    facts: end ? [{ label: 'Plan ends', value: end }] : [],
  };
};

const mapMeta = (s: MetaQuotaState): Mapped => ({
  plan: s.data?.planName ?? null,
  windows: (s.data?.windows ?? []).map((w) => ({
    label: w.id === 'weekly' ? 'Weekly' : 'Window',
    leftPercent: leftFromUsed(w.usedPercent),
    resetLabel: w.resetAt === undefined ? null : formatWhen(w.resetAt * 1000),
  })),
  facts: [],
});

const mapCopilot = (s: CopilotQuotaState): Mapped => {
  const d = s.data;
  if (!d) return { plan: null, windows: [], facts: [] };
  return {
    plan: null,
    windows: [{ label: 'Premium requests', leftPercent: clamp(d.percentRemaining), resetLabel: null }],
    facts:
      d.remaining !== null && d.entitlement !== null
        ? [{ label: 'Remaining', value: `${d.remaining} of ${d.entitlement}` }]
        : [],
  };
};

const MAPPERS: Record<QuotaProviderType, (state: never, t: Translate) => Mapped> = {
  claude: mapClaude,
  codex: mapCodex,
  antigravity: mapGroups,
  plugin: mapPlugin,
  xai: mapXai,
  kimi: mapKimi,
  devin: mapDevin,
  meta: mapMeta,
  copilot: mapCopilot,
};

interface StateLike {
  status?: string;
  error?: string;
  errorStatus?: number;
  validation?: { url?: string };
}

export function toAccount(
  entry: QuotaFileEntry,
  state: unknown,
  t: Translate = identity
): BarAccount {
  const s = (state ?? {}) as StateLike;
  const ok = s.status === 'success';
  const mapped: Mapped = ok
    ? MAPPERS[entry.type](state as never, t)
    : { plan: null, windows: [], facts: [] };
  // Providers with a weekly total show that window on every row, so a single-account
  // refresh matches the snapshot and the header; the rest show their first window.
  const weekly = buildProviderSummaries([entry], () => state)[0]?.primary;
  const left = weekly
    ? (weekly.segments[0] ?? null)
    : (mapped.windows.find((w) => w.leftPercent !== null)?.leftPercent ?? null);
  return {
    name: entry.file.name,
    displayName: maskAccountName(entry.file.name),
    status: ok ? 'success' : 'error',
    error: ok ? null : maskEmailsInText(s.error || 'Quota not loaded'),
    errorStatus: !ok && typeof s.errorStatus === 'number' ? s.errorStatus : null,
    primaryLeft: round(left),
    claudeReset: null,
    codexResetsAvailable: null,
    codexOverage: entry.type === 'codex' && codexCreditOverageKey(entry.file) !== null,
    // Antigravity verification is reported on the error state too.
    verificationUrl: googleAccountsUrl(s.validation?.url) ?? null,
    ...mapped,
  };
}

export function buildSnapshot(
  entries: QuotaFileEntry[],
  states: Map<string, unknown>,
  now: number,
  t: Translate = identity
): BarSnapshot {
  const summaries = buildProviderSummaries(entries, (e) => states.get(e.file.name));
  const providers: BarProvider[] = [];
  for (const type of QUOTA_TAB_ORDER) {
    const group = entries.filter((e) => e.type === type);
    if (group.length === 0) continue;
    const summary = summaries.find((s) => s.type === type);
    const weekly = summary?.primary;
    const accounts = group.map((e) => toAccount(e, states.get(e.file.name), t));
    providers.push({
      type,
      label: PROVIDER_LABELS[type],
      total:
        summary && weekly
          ? {
              // Sum of the rows as shown, so the app can redo it after one account refreshes.
              ...sumRows(accounts),
              of: weekly.totalPercent,
              count: summary.credentialCount,
            }
          : null,
      accounts,
    });
  }
  const snapshot: BarSnapshot = { ok: true, fetchedAt: now, bar: [], providers };
  snapshot.bar = barItems(snapshot);
  return snapshot;
}

function sumRows(accounts: BarAccount[]) {
  const lefts = accounts.flatMap((a) => (a.primaryLeft === null ? [] : [a.primaryLeft]));
  return { leftSum: lefts.reduce((sum, n) => sum + n, 0), loaded: lefts.length };
}

/** Each loaded account's % left, per provider that has a weekly total (the app draws its logo). */
export function barItems(snapshot: BarSnapshot): BarItem[] {
  return snapshot.providers.flatMap((p) => {
    if (!p.total) return [];
    const leftPercents = p.accounts.flatMap((a) =>
      a.status === 'success' && a.primaryLeft !== null ? [a.primaryLeft] : []
    );
    return leftPercents.length > 0 ? [{ type: p.type, leftPercents }] : [];
  });
}
