/**
 * A schema or JSON.parse alone only sees the last value for a repeated key.
 * Check both commands and receipts before the proxy can discard conflicting fields.
 * The caller's parser still validates the JSON grammar and command schema.
 */
export function checkJsonFields(raw: string) {
  const scopes: Array<Set<string> | null> = [];
  const invalid = () => new Error('Invalid JSON fields');
  for (let i = 0; i < raw.length; i++) {
    const char = raw[i];
    if (char === '{' || char === '[') {
      if (scopes.length >= 128) throw invalid();
      scopes.push(char === '{' ? new Set() : null);
    } else if (char === '}' || char === ']') {
      scopes.pop();
    } else if (char === '"') {
      const start = i;
      while (++i < raw.length && raw[i] !== '"') {
        if (raw[i] === '\\') i++;
      }
      if (i >= raw.length) throw invalid();
      let next = i + 1;
      while (next < raw.length && /\s/.test(raw[next])) next++;
      const token = raw.slice(start, i + 1);
      const isKey = raw[next] === ':';
      if (isKey || token.includes('\\u')) {
        const decoded: string = JSON.parse(token);
        if (/[\uD800-\uDFFF]/u.test(decoded)) throw invalid();
        if (isKey) {
          const keys = scopes[scopes.length - 1];
          if (!keys || keys.has(decoded)) throw invalid();
          keys.add(decoded);
        }
      }
    } else if (char === '-' || (char >= '0' && char <= '9')) {
      const start = i;
      while (i + 1 < raw.length && /[0-9eE.+-]/.test(raw[i + 1])) i++;
      if (!Number.isFinite(Number(raw.slice(start, i + 1)))) throw invalid();
    }
  }
}
