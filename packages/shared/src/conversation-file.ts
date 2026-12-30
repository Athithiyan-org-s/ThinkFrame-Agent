// Format v1 is shared with the mobile clients. Callers validate schema and ownership after decryption.
const encoder = new TextEncoder();
const header = encoder.encode('ThinkFrame private conversation v1\n');
const maxSize = 4 * 1024 * 1024;

async function derive(secret: string, salt: Uint8Array<ArrayBuffer>) {
  const raw = encoder.encode(secret);
  try {
    const material = await crypto.subtle.importKey(
      'raw',
      raw,
      'PBKDF2',
      false,
      ['deriveKey'],
    );
    return await crypto.subtle.deriveKey(
      { name: 'PBKDF2', salt, iterations: 600000, hash: 'SHA-256' },
      material,
      { name: 'AES-GCM', length: 256 },
      false,
      ['encrypt', 'decrypt'],
    );
  } finally {
    raw.fill(0);
  }
}

export async function sealConversation(data: object, secret: string) {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const key = await derive(secret, salt);
  const bytes = encoder.encode(JSON.stringify(data));
  try {
    const ciphertext = await crypto.subtle.encrypt(
      { name: 'AES-GCM', iv, additionalData: header },
      key,
      bytes,
    );
    const result = new Blob([header, salt, iv, ciphertext], {
      type: 'application/octet-stream',
    });
    if (result.size > maxSize) throw Error();
    return result;
  } finally {
    bytes.fill(0);
  }
}

export async function openConversation(file: Blob, secret: string): Promise<unknown> {
  if (file.size > maxSize || file.size <= header.length + 44) throw Error();
  const bytes = new Uint8Array(await file.arrayBuffer());
  if (!header.every((b, i) => b === bytes[i])) throw Error();
  const offset = header.length;
  const key = await derive(secret, bytes.slice(offset, offset + 16));
  const clear = await crypto.subtle.decrypt(
    {
      name: 'AES-GCM',
      iv: bytes.slice(offset + 16, offset + 28),
      additionalData: header,
    },
    key,
    bytes.slice(offset + 28),
  );
  try {
    return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(clear));
  } finally {
    new Uint8Array(clear).fill(0);
  }
}

