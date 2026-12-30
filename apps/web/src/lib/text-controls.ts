/** Reject ASCII C0 controls and DEL without restricting non-ASCII text. */
export function hasNoAsciiControls(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i);
    if (code < 32 || code === 127) return false;
  }
  return true;
}
