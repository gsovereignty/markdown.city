import { bech32 } from "@scure/base";
import { bytesToHex, hexToBytes, utf8Decode, utf8Encode } from "../hex";

// NIP-19 entity encoding/decoding for public document addresses (naddr, nevent). Pure TypeScript:
// no DOM, no verification side effects. Signatures are checked by the caller.

export const MAX_NIP19_LENGTH = 5000;

export interface NaddrPointer {
  type: "naddr";
  identifier: string;
  pubkey: string;
  kind: number;
  relays: string[];
}

export interface NeventPointer {
  type: "nevent";
  id: string;
  author?: string;
  kind?: number;
  relays: string[];
}

export type Nip19Pointer = NaddrPointer | NeventPointer;

export interface NaddrInput {
  identifier: string;
  pubkey: string;
  kind: number;
  relays?: readonly string[];
}

interface TlvRecord {
  type: number;
  value: Uint8Array;
}

function parseTlv(bytes: Uint8Array): TlvRecord[] | null {
  const records: TlvRecord[] = [];
  let offset = 0;
  while (offset < bytes.length) {
    if (offset + 2 > bytes.length) return null;
    const type = bytes[offset];
    const length = bytes[offset + 1];
    offset += 2;
    if (offset + length > bytes.length) return null;
    records.push({ type, value: bytes.subarray(offset, offset + length) });
    offset += length;
  }
  return records;
}

function appendTlv(out: number[], type: number, value: Uint8Array): boolean {
  if (value.length > 255) return false;
  out.push(type & 0xff, value.length);
  for (let i = 0; i < value.length; i++) out.push(value[i]);
  return true;
}

function printableAscii(bytes: Uint8Array): string | null {
  for (let i = 0; i < bytes.length; i++) {
    if (bytes[i] < 0x21 || bytes[i] > 0x7e) return null;
  }
  return utf8Decode(bytes);
}

function uint32(bytes: Uint8Array): number {
  return ((bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]) >>> 0;
}

/** Decodes a NIP-19 `naddr` or `nevent` code. Returns null for anything else or malformed input. */
export function decodeNip19Pointer(code: string): Nip19Pointer | null {
  const trimmed = typeof code === "string" ? code.trim() : "";
  if (!trimmed || trimmed.length > MAX_NIP19_LENGTH) return null;
  let prefix: string;
  let words: number[];
  try {
    const decoded = bech32.decode(trimmed, MAX_NIP19_LENGTH);
    prefix = decoded.prefix;
    words = decoded.words;
  } catch {
    return null;
  }
  if (prefix !== "naddr" && prefix !== "nevent") return null;
  let payload: Uint8Array;
  try {
    payload = Uint8Array.from(bech32.fromWords(words));
  } catch {
    return null;
  }
  const records = parseTlv(payload);
  if (!records) return null;

  let special: Uint8Array | null = null;
  let author: Uint8Array | null = null;
  let kind: number | null = null;
  const relays: string[] = [];
  let badAuthor = false;
  let badKind = false;
  for (const record of records) {
    if (record.type === 0) {
      if (special === null) special = record.value;
    } else if (record.type === 1) {
      const relay = record.value.length > 0 && record.value.length <= 512 ? printableAscii(record.value) : null;
      if (relay) relays.push(relay);
    } else if (record.type === 2) {
      if (record.value.length !== 32) badAuthor = true;
      else if (author === null) author = record.value;
    } else if (record.type === 3) {
      if (record.value.length !== 4) badKind = true;
      else if (kind === null) kind = uint32(record.value);
    }
    // Unknown TLV types are ignored, per NIP-19.
  }
  if (badAuthor || badKind) return null;

  if (prefix === "naddr") {
    if (special === null || author === null || kind === null) return null;
    const identifier = utf8Decode(special);
    return { type: "naddr", identifier, pubkey: bytesToHex(author), kind, relays };
  }

  if (special === null || special.length !== 32) return null;
  const nevent: NeventPointer = { type: "nevent", id: bytesToHex(special), relays };
  if (author !== null) nevent.author = bytesToHex(author);
  if (kind !== null) nevent.kind = kind;
  return nevent;
}

/**
 * Encodes a NIP-19 `naddr` address using TLV records in the standard order (identifier,
 * relays, author, kind). Returns null when the input cannot be encoded.
 */
export function encodeNaddr(input: NaddrInput): string | null {
  const pubBytes = hexToBytes(input.pubkey);
  if (!pubBytes || pubBytes.length !== 32) return null;
  if (!Number.isSafeInteger(input.kind) || input.kind < 0 || input.kind > 0xffffffff) return null;
  const payload: number[] = [];
  if (!appendTlv(payload, 0, utf8Encode(input.identifier))) return null;
  for (const relay of input.relays ?? []) {
    const bytes = utf8Encode(relay);
    if (printableAscii(bytes) === null) return null;
    if (!appendTlv(payload, 1, bytes)) return null;
  }
  if (!appendTlv(payload, 2, pubBytes)) return null;
  const kindBytes = new Uint8Array(4);
  kindBytes[0] = (input.kind >>> 24) & 0xff;
  kindBytes[1] = (input.kind >>> 16) & 0xff;
  kindBytes[2] = (input.kind >>> 8) & 0xff;
  kindBytes[3] = input.kind & 0xff;
  if (!appendTlv(payload, 3, kindBytes)) return null;
  try {
    return bech32.encode("naddr", bech32.toWords(Uint8Array.from(payload)), MAX_NIP19_LENGTH);
  } catch {
    return null;
  }
}
