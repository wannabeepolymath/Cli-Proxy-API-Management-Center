/**
 * Headless runtime for the panel's quota modules: a `window` event target
 * (the API client dispatches version/unauthorized events on it), an
 * English-only i18next `t`, and the API client pointed at the proxy.
 *
 * Import this module first: its top-level stub must exist before any panel
 * module that touches `window` runs.
 */

import i18next from 'i18next';
import en from '@/i18n/locales/en.json';

const globals = globalThis as { window?: unknown; localStorage?: unknown };
globals.window ??= new EventTarget();
// The auth store persists on a 401 logout; keep that in throwaway memory.
const memory = new Map<string, string>();
globals.localStorage ??= {
  getItem: (key: string) => memory.get(key) ?? null,
  setItem: (key: string, value: string) => void memory.set(key, String(value)),
  removeItem: (key: string) => void memory.delete(key),
  clear: () => memory.clear(),
};

export const DEFAULT_BASE_URL = 'http://localhost:8317';

export function readEnv(env: Record<string, string | undefined> = process.env) {
  return {
    baseUrl: env.CPA_BASE_URL || DEFAULT_BASE_URL,
    managementKey: env.CPA_MANAGEMENT_KEY ?? '',
  };
}

export function createTranslator() {
  const i18n = i18next.createInstance();
  void i18n.init({
    lng: 'en',
    resources: { en: { translation: en } },
    interpolation: { escapeValue: false },
    initAsync: false,
  });
  return i18n.t.bind(i18n);
}
