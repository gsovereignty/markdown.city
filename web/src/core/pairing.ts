import { hexToBytes, publicKeyXOnly, bytesToHex, isValidPrivateKey } from "./hex";
import { bech32DecodeKey, newIdentity, nsecEncode, parseIdentityKey } from "./identity";
import { normalizeRelayURL, parseEntrySpec } from "./relay";
import type { RelayEntry } from "./types";

export const MAX_RELAYS_IN_QR = 10;

export interface PairingPayload {
  nsec: string;
  privKey: Uint8Array;
  relays: RelayEntry[];
}

export function looksLikePairingPayload(raw: string): boolean {
  const lower = raw.trim().toLowerCase();
  return lower.startsWith("markdowncity:") || lower.startsWith("nostr:") || lower.includes("nsec=");
}

function isUnreserved(b: number): boolean {
  return (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b === 45 || b === 46 || b === 95 || b === 126;
}

function percentEncode(s: string): string {
  let out = "";
  const bytes = new TextEncoder().encode(s);
  for (const b of bytes) {
    if (isUnreserved(b)) out += String.fromCharCode(b);
    else out += "%" + b.toString(16).toUpperCase().padStart(2, "0");
  }
  return out;
}

function hexValue(code: number): number | null {
  if (code >= 48 && code <= 57) return code - 48;
  if (code >= 65 && code <= 70) return code - 55;
  if (code >= 97 && code <= 102) return code - 87;
  return null;
}

function percentDecode(s: string): string {
  const bytes = new TextEncoder().encode(s);
  const out: number[] = [];
  let i = 0;
  while (i < bytes.length) {
    const b = bytes[i];
    if (b === 37 && i + 2 < bytes.length) {
      const hi = hexValue(bytes[i + 1]);
      const lo = hexValue(bytes[i + 2]);
      if (hi !== null && lo !== null) {
        out.push((hi << 4) | lo);
        i += 3;
        continue;
      }
    }
    if (b === 43) {
      out.push(32);
    } else {
      out.push(b);
    }
    i += 1;
  }
  return new TextDecoder().decode(new Uint8Array(out));
}

export function encodePairingPayload(entries: RelayEntry[], nsec: string): string {
  const parts = ["nsec=" + percentEncode(nsec)];
  for (const entry of entries.slice(0, MAX_RELAYS_IN_QR)) {
    const spec = entry.read && entry.write ? entry.url : entry.read ? entry.url + " read" : entry.url + " write";
    parts.push("relay=" + percentEncode(spec));
  }
  return "markdowncity://pair/v1?" + parts.join("&");
}

export function parsePairingPayload(raw: string): PairingPayload {
  const trimmed = raw.trim();
  let candidate: string | null = null;
  const relaySpecs: string[] = [];
  const lower = trimmed.toLowerCase();
  let query: string | null = null;
  if (lower.startsWith("markdowncity:") || lower.startsWith("nostr:")) {
    const qIndex = trimmed.indexOf("?");
    if (qIndex >= 0) {
      query = trimmed.slice(qIndex + 1);
    } else if (lower.startsWith("nostr:")) {
      candidate = trimmed.slice("nostr:".length);
    }
  } else if (lower.includes("nsec=")) {
    query = trimmed;
  }
  if (query !== null) {
    for (const part of query.split("&")) {
      if (!part) continue;
      const eq = part.indexOf("=");
      if (eq < 0) continue;
      const key = part.slice(0, eq).toLowerCase();
      const value = percentDecode(part.slice(eq + 1));
      if (key === "nsec") candidate = value;
      else if (key === "relay") relaySpecs.push(value);
    }
  }

  let key: Uint8Array | null = null;
  if (candidate !== null) {
    try {
      key = parseIdentityKey(candidate);
    } catch {
      key = null;
    }
  } else {
    try {
      key = parseIdentityKey(trimmed);
    } catch {
      key = null;
    }
  }
  if (!key) {
    const match = trimmed.match(/nsec1[02-9ac-hj-np-z]+/i);
    if (match) {
      key = bech32DecodeKey(match[0].toLowerCase(), "nsec");
    }
  }
  if (!key || !isValidPrivateKey(key)) {
    throw new Error("QR code does not contain a valid nsec identity key");
  }
  const nsec = nsecEncode(key);
  let entries: RelayEntry[] = [];
  const index = new Map<string, number>();
  for (const spec of relaySpecs) {
    let entry: RelayEntry;
    try {
      entry = parseEntrySpec(spec);
    } catch {
      continue;
    }
    const k = normalizeRelayURL(entry.url);
    const existing = index.get(k);
    if (existing !== undefined) {
      entries[existing] = { ...entries[existing], read: entries[existing].read || entry.read, write: entries[existing].write || entry.write };
    } else {
      index.set(k, entries.length);
      entries.push(entry);
    }
  }
  if (entries.length > 0 && !entries.some((e) => e.write)) {
    entries = [];
  }
  return { nsec, privKey: key, relays: entries };
}

export interface IdentityImportInput {
  privKey: Uint8Array;
  nsec: string;
  relays?: RelayEntry[];
  fromPairing: boolean;
}

/**
 * Parses everything the import/paste field accepts: raw nsec/hex, nostr:nsec..., pairing URIs,
 * bare nsec=...&relay=... queries and embedded nsec tokens.
 */
export function parseIdentityInput(raw: string): IdentityImportInput {
  const trimmed = raw.trim();
  if (!trimmed) throw new Error("expected a 64-char hex secret key or an nsec1... bech32 key");
  if (looksLikePairingPayload(trimmed)) {
    const parsed = parsePairingPayload(trimmed);
    return { privKey: parsed.privKey, nsec: parsed.nsec, relays: parsed.relays, fromPairing: true };
  }
  try {
    const priv = parseIdentityKey(trimmed);
    return { privKey: priv, nsec: nsecEncode(priv), fromPairing: false };
  } catch {
    // fall through to embedded token / pairing parse
  }
  try {
    const parsed = parsePairingPayload(trimmed);
    return { privKey: parsed.privKey, nsec: parsed.nsec, relays: parsed.relays, fromPairing: true };
  } catch {
    throw new Error("expected a 64-char hex secret key, an nsec1... bech32 key, or a pairing payload");
  }
}

export function generatePairingPayloadForPriv(priv: Uint8Array, entries: RelayEntry[]): string {
  return encodePairingPayload(entries, nsecEncode(priv));
}

export function dummyKeyFromHex(hex: string): Uint8Array | null {
  return hexToBytes(hex);
}

export function newIdentityForPairing(): { priv: Uint8Array; pubHex: string } {
  const priv = newIdentity();
  return { priv, pubHex: bytesToHex(publicKeyXOnly(priv)) };
}
