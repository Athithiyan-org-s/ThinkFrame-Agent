import { expect, it } from 'vitest';
import { hasNoAsciiControls } from './text-controls';

it('rejects C0 and DEL at any position and preserves Unicode', () => {
  for (let code = 0; code < 128; code++) {
    expect(hasNoAsciiControls('a' + String.fromCharCode(code) + 'b')).toBe(code >= 32 && code < 127);
  }
  expect(hasNoAsciiControls('தமிழ் · 🪷')).toBe(true);
});
