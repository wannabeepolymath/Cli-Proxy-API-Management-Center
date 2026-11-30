/**
 * Mask email addresses for display: `alexander@proud.gg` → `al...der@proud.gg`.
 * The local part keeps its first two and last three characters (only the first
 * when it is too short for that to hide anything); the domain stays readable.
 * Pure and React-free for direct bun:test consumption.
 */

const MASK = '...';

/* Inside free text the local part excludes `-`: credential filenames are
 * `<provider>-<email>.json`, so a hyphen-greedy match would swallow the
 * provider prefix. */
const EMAIL_RE = /([A-Za-z0-9._%+]+)@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*)/g;

/* Credential filenames: `<provider>-[<8-hex id>-]<email>[-<plan>].json`. The TLD
 * is letters only and never `json`, which cuts off the plan and file suffixes.
 * ponytail: a bare hyphenated email (`first-last@x.com`) loses `first-` as if it
 * were a provider prefix — fine for a display mask. */
const FILE_EMAIL_RE =
  /^(?:[a-z]+-(?:[0-9a-f]{8}-)?)?([A-Za-z0-9._%+-]+)@((?:[A-Za-z0-9-]+\.)+(?!json\b)[A-Za-z]{2,})/;

export const maskLocalPart = (local: string): string =>
  local.length >= 8 ? `${local.slice(0, 2)}${MASK}${local.slice(-3)}` : `${local.slice(0, 1)}${MASK}`;

/** Masks every email inside free text (error messages), leaving the rest as is. */
export function maskEmailsInText(text: string): string {
  return text.replace(
    EMAIL_RE,
    (_match, local: string, domain: string) => `${maskLocalPart(local)}@${domain}`
  );
}

/** An account's display name: just its masked email, or the text-masked name without one. */
export function maskAccountName(name: string): string {
  const match = FILE_EMAIL_RE.exec(name);
  return match ? `${maskLocalPart(match[1])}@${match[2]}` : maskEmailsInText(name);
}
