const B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

export function bytesToBase64(bytes: Uint8Array): string {
  let out = "";
  let i = 0;
  while (i < bytes.length) {
    const b0 = bytes[i++];
    const has1 = i < bytes.length;
    const b1 = has1 ? bytes[i++] : 0;
    const has2 = i < bytes.length;
    const b2 = has2 ? bytes[i++] : 0;
    out += B64[b0 >> 2];
    out += B64[((b0 & 3) << 4) | (b1 >> 4)];
    out += has1 ? B64[((b1 & 15) << 2) | (b2 >> 6)] : "=";
    out += has2 ? B64[b2 & 63] : "=";
  }
  return out;
}

export function base64ToBytes(value: string): Uint8Array | null {
  const s = value.trim();
  if (s.length % 4 !== 0) return null;
  const out: number[] = [];
  for (let i = 0; i < s.length; i += 4) {
    const c0 = B64.indexOf(s[i]);
    const c1 = B64.indexOf(s[i + 1]);
    const c2 = s[i + 2] === "=" ? -2 : B64.indexOf(s[i + 2]);
    const c3 = s[i + 3] === "=" ? -2 : B64.indexOf(s[i + 3]);
    if (c0 < 0 || c1 < 0 || c2 === -1 || c3 === -1) return null;
    if (c2 === -2 && c3 !== -2) return null;
    if (i + 4 < s.length && (c2 === -2 || c3 === -2)) return null;
    out.push((c0 << 2) | (c1 >> 4));
    if (c2 !== -2) out.push(((c1 & 15) << 4) | (c2 >> 2));
    if (c3 !== -2) out.push(((c2 & 3) << 6) | c3);
  }
  return new Uint8Array(out);
}

export const PBKDF2_DEFAULT_ITERATIONS = 600000;

export async function deriveAesKey(passphrase: string, salt: Uint8Array, iterations: number): Promise<CryptoKey> {
  const baseKey = await crypto.subtle.importKey("raw", new TextEncoder().encode(passphrase), "PBKDF2", false, ["deriveKey"]);
  return crypto.subtle.deriveKey(
    { name: "PBKDF2", salt: salt as unknown as BufferSource, iterations, hash: "SHA-256" },
    baseKey,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"],
  );
}

export async function aesGcmEncrypt(key: CryptoKey, nonce: Uint8Array, plaintext: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
  const cipher = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv: nonce as unknown as BufferSource, additionalData: aad as unknown as BufferSource },
    key,
    plaintext as unknown as BufferSource,
  );
  return new Uint8Array(cipher);
}

export async function aesGcmDecrypt(key: CryptoKey, nonce: Uint8Array, ciphertext: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
  const plain = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: nonce as unknown as BufferSource, additionalData: aad as unknown as BufferSource },
    key,
    ciphertext as unknown as BufferSource,
  );
  return new Uint8Array(plain);
}
