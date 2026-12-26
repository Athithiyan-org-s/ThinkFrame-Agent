import { describe, expect, it } from 'vitest';
import { configuredSameOrigin } from './request-origin';

describe('configured browser origin', () => {
  const origin = 'http://127.0.0.1:3000';

  function request(value?: string) {
    return new Request('http://localhost:3000/api/ai/models/preferences', {
      method: 'POST',
      headers: value ? { origin: value } : {},
    });
  }

  it('uses the public origin despite internal normalization', () => {
    expect(configuredSameOrigin(request(origin), origin)).toBe(true);
  });

  it('rejects missing, null, foreign and lookalike origins', () => {
    for (const value of [
      undefined,
      'null',
      'http://localhost:3000',
      'https://127.0.0.1:3000',
      'http://127.0.0.1:3001',
      'https://127.0.0.1.example.test',
    ]) {
      expect(configuredSameOrigin(request(value), origin)).toBe(false);
    }
  });

  it('fails closed without valid public configuration', () => {
    for (const appUrl of [
      undefined,
      'not a URL',
      'file:///tmp',
      'https://example.test/path',
      'https://user@example.test',
    ]) {
      expect(
        configuredSameOrigin(request('https://example.test'), appUrl),
      ).toBe(false);
    }
  });
});
