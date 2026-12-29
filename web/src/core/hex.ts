import { schnorr } from "@noble/curves/secp256k1.js";
import { sha256 } from "@noble/hashes/sha2.js";

const HEX_RE = /^[0-9a-fA-F]*$/;

export function bytesToHex(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i++) out += bytes[i].toString(16).padStart(2, "0");
  return out;
}

export function hexToBytes(hex: string): Uint8Array | null {
  if (hex.length % 2 !== 0 || !HEX_RE.test(hex)) return null;
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export function hexToBytesStrict(hex: string): Uint8Array {
  const bytes = hexToBytes(hex);
  if (!bytes) throw new Error("invalid hex");
  return bytes;
}

export function randomBytes(length: number): Uint8Array {
  const bytes = new Uint8Array(length);
  globalThis.crypto.getRandomValues(bytes);
  return bytes;
}

export function randomIntInclusive(min: number, max: number): number {
  const span = max - min + 1;
  if (span <= 0) throw new Error("invalid random range");
  const limit = Math.floor(0x100000000 / span) * span;
  const buf = new Uint32Array(1);
  for (;;) {
    globalThis.crypto.getRandomValues(buf);
    if (buf[0] < limit) return min + (buf[0] % span);
  }
}

export function randomUUID(): string {
  const b = randomBytes(16);
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = bytesToHex(b);
  return h.slice(0, 8) + "-" + h.slice(8, 12) + "-" + h.slice(12, 16) + "-" + h.slice(16, 20) + "-" + h.slice(20, 32);
}

export function randomOpId(): string {
  return bytesToHex(randomBytes(16));
}

const encoder = new TextEncoder();
const decoder = new TextDecoder();

export function utf8Encode(value: string): Uint8Array {
  return encoder.encode(value);
}

export function utf8Decode(bytes: Uint8Array): string {
  return decoder.decode(bytes);
}

export function sha256Bytes(bytes: Uint8Array): Uint8Array {
  return sha256(bytes);
}

export function sha256Hex(bytes: Uint8Array): string {
  return bytesToHex(sha256(bytes));
}

export function sha256Utf8(value: string): string {
  return sha256Hex(utf8Encode(value));
}

/** UTF-8 byte-wise unsigned comparison (matching the spec's total order tiebreaks). */
export function compareUtf8(a: string, b: string): number {
  if (a === b) return 0;
  const ab = encoder.encode(a);
  const bb = encoder.encode(b);
  const n = Math.min(ab.length, bb.length);
  for (let i = 0; i < n; i++) {
    if (ab[i] !== bb[i]) return ab[i] < bb[i] ? -1 : 1;
  }
  return ab.length < bb.length ? -1 : 1;
}

export function isHex(value: string, length?: number): boolean {
  if (length !== undefined && value.length !== length) return false;
  return HEX_RE.test(value);
}

export function isValidPrivateKey(priv: Uint8Array): boolean {
  if (priv.length !== 32) return false;
  let d = 0n;
  for (const byte of priv) d = (d << 8n) | BigInt(byte);
  const n = 0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141n;
  if (d <= 0n || d >= n) return false;
  try {
    schnorr.getPublicKey(priv);
    return true;
  } catch {
    return false;
  }
}

export function publicKeyXOnly(priv: Uint8Array): Uint8Array {
  return schnorr.getPublicKey(priv);
}
