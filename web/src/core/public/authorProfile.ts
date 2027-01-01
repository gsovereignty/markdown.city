import { parseNostrEvent, verifyEvent } from "../event";
import { hexToBytes } from "../hex";
import { npubEncode } from "../identity";
import { RelayClient, type RelayTransport } from "../sync/relayClient";
import type { NostrEvent } from "../types";

// Optional reader author display names (kind 0 + NIP-05). Untrusted metadata is bounded and
// always shown alongside the npub. Public reader only; never creates an identity or fetches
// unless the reader opted into public document loading.

export const KIND0_KIND = 0;
const MAX_KIND0_CONTENT_BYTES = 16 * 1024;
const MAX_NIP05_RESPONSE_BYTES = 64 * 1024;
const MAX_DISPLAY_NAME = 80;
const MAX_NIP05_LENGTH = 253;
const HEX64 = /^[0-9a-f]{64}$/;

export interface AuthorKind0 {
  displayName: string | null;
  name: string | null;
  nip05: string | null;
}

export interface AuthorProfile {
  pubkeyHex: string;
  npub: string;
  displayName: string | null;
  nip05: string | null;
  nip05Verified: boolean;
  metadataUntrusted: boolean;
}

function sanitizeText(raw: unknown, max: number): string | null {
  if (typeof raw !== "string") return null;
  let out = "";
  for (const ch of raw) {
    const code = ch.codePointAt(0)!;
    if (code === 0x7f || code <= 0x1f) {
      if (code === 0x20 || code === 0x09 || code === 0x0a || code === 0x0d) out += " ";
      continue;
    }
    out += ch;
    if (out.length >= max) break;
  }
  const trimmed = out.trim();
  return trimmed ? trimmed : null;
}

export function isPublicClearnetHostname(host: string): boolean {
  const h = host.toLowerCase();
  if (!h || h.length > 253 || h.includes(":") || h.includes("/")) return false;
  if (h === "localhost" || h.endsWith(".local") || h.endsWith(".localhost") || h.endsWith(".onion") || h.endsWith(".i2p")) return false;
  if (h === "0.0.0.0" || h.startsWith("127.") || h.startsWith("10.") || h.startsWith("192.168.") || h.startsWith("169.254.")) return false;
  if (h.startsWith("172.")) {
    const parts = h.split(".");
    if (parts.length === 4) {
      const second = Number(parts[1]);
      if (Number.isInteger(second) && second >= 16 && second <= 31) return false;
    }
  }
  return /^[a-z0-9.-]+$/.test(h) && h.includes(".") && !h.startsWith(".") && !h.endsWith(".") && !h.includes("..");
}

export function parseKind0Metadata(content: string): AuthorKind0 | null {
  if (typeof content !== "string" || content.length > MAX_KIND0_CONTENT_BYTES) return null;
  let parsed: unknown;
  try {
    parsed = JSON.parse(content);
  } catch {
    return null;
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return null;
  const record = parsed as Record<string, unknown>;
  const displayName = sanitizeText(record.display_name, MAX_DISPLAY_NAME) ?? sanitizeText(record.name, MAX_DISPLAY_NAME);
  const name = sanitizeText(record.name, MAX_DISPLAY_NAME);
  const rawNip05 = sanitizeText(record.nip05, MAX_NIP05_LENGTH);
  const nip05 = rawNip05 && isValidNip05Identifier(rawNip05) ? rawNip05 : null;
  if (!displayName && !name && !nip05) return null;
  return { displayName, name, nip05 };
}

export function isValidNip05Identifier(raw: string): boolean {
  if (typeof raw !== "string") return false;
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > MAX_NIP05_LENGTH) return false;
  const at = trimmed.indexOf("@");
  if (at <= 0 || at !== trimmed.lastIndexOf("@")) return false;
  const local = trimmed.slice(0, at);
  const domain = trimmed.slice(at + 1).toLowerCase();
  if (!/^[a-z0-9._-]{1,64}$/i.test(local)) return false;
  if (!isPublicClearnetHostname(domain)) return false;
  const labels = domain.split(".");
  if (labels.some((label) => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))) return false;
  return true;
}

function nip05Url(identifier: string): URL | null {
  const at = identifier.indexOf("@");
  if (at <= 0) return null;
  const local = identifier.slice(0, at);
  const domain = identifier.slice(at + 1).toLowerCase();
  if (!isValidNip05Identifier(identifier)) return null;
  const scheme = "https:";
  try {
    return new URL(scheme + "//" + domain + "/.well-known/nostr.json?name=" + encodeURIComponent(local));
  } catch {
    return null;
  }
}

async function readLimitedBytes(response: Response, maxBytes: number): Promise<Uint8Array | null> {
  const declared = response.headers.get("content-length");
  if (declared !== null) {
    const parsed = Number(declared);
    if (Number.isFinite(parsed) && parsed > maxBytes) return null;
  }
  const body = response.body;
  if (body && typeof body.getReader === "function") {
    const reader = body.getReader();
    const chunks: Uint8Array[] = [];
    let total = 0;
    for (;;) {
      const step = await reader.read();
      if (step.done) break;
      const chunk = step.value instanceof Uint8Array ? step.value : new Uint8Array(step.value);
      total += chunk.length;
      if (total > maxBytes) {
        try {
          await reader.cancel();
        } catch {
          /* ignore */
        }
        return null;
      }
      chunks.push(chunk);
    }
    const out = new Uint8Array(total);
    let offset = 0;
    for (const chunk of chunks) {
      out.set(chunk, offset);
      offset += chunk.length;
    }
    return out;
  }
  const buffer = new Uint8Array(await response.arrayBuffer());
  if (buffer.length > maxBytes) return null;
  return buffer;
}

/** Verifies a NIP-05 identifier resolves to the expected pubkey via /.well-known/nostr.json. */
export async function verifyNip05(
  identifier: string,
  pubkeyHex: string,
  options: { fetchFn?: typeof fetch; timeoutMs?: number } = {},
): Promise<boolean> {
  if (!isValidNip05Identifier(identifier) || !HEX64.test(pubkeyHex)) return false;
  const url = nip05Url(identifier.trim());
  if (!url) return false;
  const fetchFn = options.fetchFn ?? globalThis.fetch.bind(globalThis);
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), options.timeoutMs ?? 8000);
  try {
    const response = await fetchFn(url.toString(), {
      method: "GET",
      headers: { Accept: "application/json" },
      credentials: "omit",
      referrerPolicy: "no-referrer",
      cache: "no-store",
      signal: controller.signal,
    });
    if (!response.ok) return false;
    const bytes = await readLimitedBytes(response, MAX_NIP05_RESPONSE_BYTES);
    if (!bytes) return false;
    const text = new TextDecoder().decode(bytes);
    const parsed = JSON.parse(text) as { names?: Record<string, unknown> };
    if (!parsed || typeof parsed !== "object" || !parsed.names || typeof parsed.names !== "object") return false;
    const local = identifier.slice(0, identifier.indexOf("@"));
    const candidates = [parsed.names[local], parsed.names[local.toLowerCase()], parsed.names[local.toUpperCase()]];
    for (const candidate of candidates) {
      if (typeof candidate === "string" && candidate.toLowerCase() === pubkeyHex.toLowerCase()) return true;
    }
    return false;
  } catch {
    return false;
  } finally {
    clearTimeout(timer);
  }
}

export interface FetchAuthorProfileOptions {
  transport?: RelayTransport;
  fetchFn?: typeof fetch;
  verifyNip05?: boolean;
}

/** Looks up the author's newest kind-0 metadata and optionally verifies its NIP-05 claim. */
export async function fetchAuthorProfile(
  pubkeyHex: string,
  relays: readonly string[],
  options: FetchAuthorProfileOptions = {},
): Promise<AuthorProfile> {
  const bytes = hexToBytes(pubkeyHex);
  const npub = bytes ? npubEncode(bytes) : "";
  const base: AuthorProfile = {
    pubkeyHex,
    npub,
    displayName: null,
    nip05: null,
    nip05Verified: false,
    metadataUntrusted: true,
  };
  if (!HEX64.test(pubkeyHex) || relays.length === 0) return base;
  const transport = options.transport ?? new RelayClient({ connectMs: 6000, ackMs: 6000, fetchMs: 8000 });
  const filter = JSON.stringify({ kinds: [KIND0_KIND], authors: [pubkeyHex], limit: 10 });
  const responses = await Promise.allSettled(
    relays.map(async (relay) => {
      const raw = await transport.fetch(filter, relay);
      const events: NostrEvent[] = [];
      for (const text of raw) {
        const event = parseNostrEvent(text);
        if (!event || event.kind !== KIND0_KIND || event.pubkey !== pubkeyHex || !event.id || !verifyEvent(event)) continue;
        events.push(event);
      }
      return events;
    }),
  );
  let newest: NostrEvent | null = null;
  for (const response of responses) {
    if (response.status !== "fulfilled") continue;
    for (const event of response.value) {
      if (!newest || event.created_at > newest.created_at || (event.created_at === newest.created_at && event.id! < newest.id!)) {
        newest = event;
      }
    }
  }
  if (!newest) return base;
  const metadata = parseKind0Metadata(newest.content);
  if (!metadata) return base;
  const profile: AuthorProfile = {
    ...base,
    displayName: metadata.displayName,
    nip05: metadata.nip05,
  };
  if (metadata.nip05 && options.verifyNip05 !== false) {
    profile.nip05Verified = await verifyNip05(metadata.nip05, pubkeyHex, { fetchFn: options.fetchFn });
  }
  return profile;
}
