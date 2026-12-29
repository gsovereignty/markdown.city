import { bech32 } from "@scure/base";
import { bytesToHex, hexToBytes, isValidPrivateKey, publicKeyXOnly, randomBytes } from "./hex";

export function nsecEncode(priv: Uint8Array): string {
  return bech32.encode("nsec", bech32.toWords(priv));
}

export function npubEncode(pub: Uint8Array): string {
  return bech32.encode("npub", bech32.toWords(pub));
}

export function bech32DecodeKey(value: string, hrp: string): Uint8Array | null {
  try {
    const decoded = bech32.decode(value.trim());
    if (decoded.prefix !== hrp) return null;
    const bytes = bech32.fromWords(decoded.words);
    return bytes.length === 32 ? bytes : null;
  } catch {
    return null;
  }
}

export function newIdentity(): Uint8Array {
  for (;;) {
    const priv = randomBytes(32);
    if (isValidPrivateKey(priv)) return priv;
  }
}

export function identityPublicKeyHex(priv: Uint8Array): string {
  return bytesToHex(publicKeyXOnly(priv));
}

/** Validates and parses a raw identity key (hex or bech32 nsec). */
export function parseIdentityKey(source: string): Uint8Array {
  const trimmed = source.trim();
  let priv: Uint8Array | null = null;
  if (trimmed.length === 64) {
    const decoded = hexToBytes(trimmed);
    if (decoded && decoded.length === 32) priv = decoded;
  }
  if (!priv) {
    const decoded = bech32DecodeKey(trimmed, "nsec");
    if (decoded) priv = decoded;
  }
  if (!priv || !isValidPrivateKey(priv)) {
    throw new Error("expected a 64-char hex secret key or an nsec1... bech32 key");
  }
  return priv;
}

export function identityFromPrivHex(privHex: string): { priv: Uint8Array; pubHex: string; npub: string; nsec: string } {
  const priv = parseIdentityKey(privHex);
  const pub = publicKeyXOnly(priv);
  return { priv, pubHex: bytesToHex(pub), npub: npubEncode(pub), nsec: nsecEncode(priv) };
}
