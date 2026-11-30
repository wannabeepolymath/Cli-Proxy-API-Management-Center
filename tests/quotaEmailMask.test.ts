import { describe, expect, test } from 'bun:test';
import { maskAccountName, maskEmailsInText } from '@/features/quota/emailMask';

describe('maskAccountName', () => {
  test('shows only the masked email of a credential filename', () => {
    expect(maskAccountName('claude-alexander@proud.gg.json')).toBe('al...der@proud.gg');
    expect(maskAccountName('claude-1a2b3c4d-jordan.smith@gmail.com.json')).toBe(
      'jo...ith@gmail.com'
    );
  });

  test('drops the id prefix and the plan suffix', () => {
    expect(maskAccountName('codex-0f9e8d7c-someone.long@example.sh-promax.json')).toBe(
      'so...ong@example.sh'
    );
    expect(
      maskAccountName('codex-abcdef01-int-someone@corp.com-self-serve-business-prolite.json')
    ).toBe('in...one@corp.com');
  });

  test('short local parts keep only their first character', () => {
    expect(maskAccountName('claude-theo@1somewhere.dev.json')).toBe('t...@1somewhere.dev');
    expect(maskAccountName('user@example.com')).toBe('u...@example.com');
  });

  test('names without an email fall back to text masking', () => {
    expect(maskAccountName('vertex-service-account.json')).toBe('vertex-service-account.json');
    expect(maskAccountName('devin.json · person@corp.io')).toBe('devin.json · p...@corp.io');
  });
});

describe('maskEmailsInText', () => {
  test('masks every email inside free text and leaves the rest', () => {
    expect(maskEmailsInText('Reset failed for claude-alexander@proud.gg.json: 429')).toBe(
      'Reset failed for claude-al...der@proud.gg.json: 429'
    );
    expect(maskEmailsInText('no email here')).toBe('no email here');
    expect(maskEmailsInText('')).toBe('');
  });
});
