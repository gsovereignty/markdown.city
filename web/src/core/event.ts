import { schnorr } from "@noble/curves/secp256k1.js";
import { escapeJsonString, jsonTags } from "./json";
import { bytesToHex, hexToBytes, isValidPrivateKey, sha256Utf8, utf8Encode } from "./hex";
import type { NostrEvent } from "./types";

export const ZERO_AUX = new Uint8Array(32);

export function canonicalEventSerialization(event: Pick<NostrEvent, "pubkey" | "created_at" | "kind" | "tags" | "content">): string {
  return "[0," + escapeJsonString(event.pubkey) + "," + event.created_at + "," + event.kind + "," + jsonTags(event.tags) + "," + escapeJsonString(event.content) + "]";
}

export function computeEventId(event: Pick<NostrEvent, "pubkey" | "created_at" | "kind" | "tags" | "content">): string {
  return sha256Utf8(canonicalEventSerialization(event));
}

export function signEvent(event: Omit<NostrEvent, "id" | "sig">, priv: Uint8Array, pubkeyHex?: string): NostrEvent {
  if (!isValidPrivateKey(priv)) throw new Error("invalid private key");
  const pubkey = pubkeyHex ?? bytesToHex(schnorr.getPublicKey(priv));
  const unsigned = { ...event, pubkey };
  const id = computeEventId(unsigned);
  const idBytes = hexToBytes(id)!;
  const sigBytes = schnorr.sign(idBytes, priv, ZERO_AUX);
  return { ...unsigned, id, sig: bytesToHex(sigBytes) };
}

export function signedEventJSON(event: NostrEvent): string {
  let out = '{"kind":' + event.kind + ',"pubkey":' + escapeJsonString(event.pubkey) + ',"created_at":' + event.created_at + ',"tags":' + jsonTags(event.tags) + ',"content":' + escapeJsonString(event.content);
  if (event.id !== undefined) out += ',"id":' + escapeJsonString(event.id);
  if (event.sig !== undefined) out += ',"sig":' + escapeJsonString(event.sig);
  out += "}";
  return out;
}

export function verifyEvent(event: NostrEvent): boolean {
  if (!event.id || !event.sig) return false;
  const sigBytes = hexToBytes(event.sig);
  const pubBytes = hexToBytes(event.pubkey);
  const idBytes = hexToBytes(event.id);
  if (!sigBytes || sigBytes.length !== 64) return false;
  if (!pubBytes || pubBytes.length !== 32) return false;
  if (!idBytes || idBytes.length !== 32) return false;
  if (computeEventId(event) !== event.id) return false;
  try {
    return schnorr.verify(sigBytes, idBytes, pubBytes);
  } catch {
    return false;
  }
}

export function parseNostrEvent(input: string | unknown): NostrEvent | null {
  let obj: unknown = input;
  if (typeof input === "string") {
    try {
      obj = JSON.parse(input);
    } catch {
      return null;
    }
  }
  if (!obj || typeof obj !== "object" || Array.isArray(obj)) return null;
  const d = obj as Record<string, unknown>;
  if (typeof d.kind !== "number" || !Number.isSafeInteger(d.kind)) return null;
  if (typeof d.pubkey !== "string") return null;
  if (typeof d.created_at !== "number" || !Number.isSafeInteger(d.created_at)) return null;
  if (typeof d.content !== "string") return null;
  if (!Array.isArray(d.tags)) return null;
  const tags: string[][] = [];
  for (const row of d.tags) {
    if (!Array.isArray(row)) return null;
    const out: string[] = [];
    for (const item of row) {
      if (typeof item !== "string") return null;
      out.push(item);
    }
    tags.push(out);
  }
  const event: NostrEvent = {
    kind: d.kind,
    pubkey: d.pubkey,
    created_at: d.created_at,
    tags,
    content: d.content,
  };
  if (typeof d.id === "string") event.id = d.id;
  if (typeof d.sig === "string") event.sig = d.sig;
  return event;
}

export function eventIdForTest(event: Pick<NostrEvent, "pubkey" | "created_at" | "kind" | "tags" | "content">): string {
  return computeEventId(event);
}

export function signBytesForTest(messageHex: string, privHex: string, auxHex: string): string {
  const msg = hexToBytes(messageHex);
  const priv = hexToBytes(privHex);
  const aux = hexToBytes(auxHex);
  if (!msg || !priv || !aux) throw new Error("invalid test hex");
  return bytesToHex(schnorr.sign(msg, priv, aux));
}

export function utf8Hex(value: string): string {
  return bytesToHex(utf8Encode(value));
}
