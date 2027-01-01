import { parseNostrEvent, verifyEvent } from "../event";
import { RelayClient, type RelayTransport } from "../sync/relayClient";
import type { NostrEvent } from "../types";

// NIP-89 handler discovery for unknown naddr documents. Untrusted metadata is bounded and only
// HTTPS web handler templates are offered as external links (never executed or framed).

export const NIP89_RECOMMENDATION_KIND = 31989;
export const NIP89_HANDLER_KIND = 31990;
export const MAX_NIP89_HANDLERS = 5;
const MAX_NIP89_CANDIDATES = 25;
export const MAX_HANDLER_TEMPLATE_BYTES = 2048;

export interface Nip89Handler {
  eventId: string;
  pubkey: string;
  name: string;
  about: string;
  template: string;
  url: string;
  recommended: boolean;
}

function isAllowedHttpsUrl(raw: string): boolean {
  if (typeof raw !== "string") return false;
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > MAX_HANDLER_TEMPLATE_BYTES || /\s/.test(trimmed)) return false;
  let url: URL;
  try {
    url = new URL(trimmed);
  } catch {
    return false;
  }
  if (url.username || url.password) return false;
  if (url.protocol.toLowerCase() !== "https:") return false;
  const host = url.hostname.toLowerCase();
  if (!host || host === "localhost" || host.endsWith(".local") || host.endsWith(".onion") || host.endsWith(".i2p")) return false;
  if (host.includes(":")) return false;
  if (host.startsWith("127.") || host.startsWith("10.") || host.startsWith("192.168.") || host.startsWith("169.254.")) return false;
  return true;
}

/** Validates a NIP-89 web handler URL template containing the <bech32> placeholder. */
export function isValidHandlerTemplate(raw: string): boolean {
  if (typeof raw !== "string") return false;
  const trimmed = raw.trim();
  if (!trimmed.includes("<bech32>")) return false;
  if (!isAllowedHttpsUrl(trimmed.replace(/<bech32>/g, "naddr1test"))) return false;
  return true;
}

export function buildHandlerURL(template: string, bech32: string): string | null {
  if (!isValidHandlerTemplate(template)) return null;
  const substituted = template.trim().replace(/<bech32>/g, encodeURIComponent(bech32));
  if (!isAllowedHttpsUrl(substituted)) return null;
  try {
    return new URL(substituted).toString();
  } catch {
    return null;
  }
}

function sanitizeText(raw: unknown, max: number): string {
  if (typeof raw !== "string") return "";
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
  return out.trim();
}

interface HandlerInfo {
  event: NostrEvent;
  name: string;
  about: string;
  template: string;
}

function parseHandlerInfo(event: NostrEvent): HandlerInfo | null {
  if (event.kind !== NIP89_HANDLER_KIND || !event.id || !verifyEvent(event)) return null;
  let meta: unknown;
  try {
    meta = JSON.parse(event.content);
  } catch {
    return null;
  }
  if (!meta || typeof meta !== "object" || Array.isArray(meta)) return null;
  const record = meta as Record<string, unknown>;
  const rawWeb = record.web;
  const template = typeof rawWeb === "string" ? rawWeb.trim() : Array.isArray(rawWeb) && typeof rawWeb[0] === "string" ? rawWeb[0].trim() : "";
  if (!template || template.length > MAX_HANDLER_TEMPLATE_BYTES || !isValidHandlerTemplate(template)) return null;
  const name = sanitizeText(record.display_name ?? record.name ?? "", 80);
  const about = sanitizeText(record.about ?? "", 200);
  return { event, name, about, template };
}

function handlerCoordinate(event: NostrEvent): string | null {
  const d = event.tags.find((tag) => tag.length >= 2 && tag[0] === "d")?.[1];
  if (!d) return null;
  return NIP89_HANDLER_KIND + ":" + event.pubkey + ":" + d;
}

export interface FetchNip89Options {
  transport?: RelayTransport;
  targetKind?: number;
}

/** Queries NIP-89 handler recommendations and info from the reader's relay set. */
export async function fetchNip89Handlers(
  relays: readonly string[],
  naddr: string,
  options: FetchNip89Options = {},
): Promise<Nip89Handler[]> {
  if (relays.length === 0) return [];
  const targetKind = options.targetKind ?? 30023;
  const transport = options.transport ?? new RelayClient({ connectMs: 6000, ackMs: 6000, fetchMs: 8000 });
  const recFilter = JSON.stringify({ kinds: [NIP89_RECOMMENDATION_KIND], "#d": [String(targetKind)], limit: 10 });
  const infoFilter = JSON.stringify({ kinds: [NIP89_HANDLER_KIND], "#k": [String(targetKind)], limit: 20 });
  const responses = await Promise.allSettled(
    relays.flatMap((relay) => [
      transport.fetch(recFilter, relay).catch(() => [] as string[]),
      transport.fetch(infoFilter, relay).catch(() => [] as string[]),
    ]),
  );
  const recommendations = new Map<string, number>();
  const handlersByCoord = new Map<string, { event: NostrEvent; info: HandlerInfo }>();
  const handlersById = new Map<string, { event: NostrEvent; info: HandlerInfo }>();
  for (const response of responses) {
    if (response.status !== "fulfilled") continue;
    for (const text of response.value) {
      const event = parseNostrEvent(text);
      if (!event || !event.id || !verifyEvent(event)) continue;
      if (event.kind === NIP89_RECOMMENDATION_KIND) {
        if (!event.tags.some((tag) => tag.length >= 2 && tag[0] === "d" && tag[1] === String(targetKind))) continue;
        for (const tag of event.tags) {
          if (tag.length < 2 || tag[0] !== "a") continue;
          const parts = tag[1].split(":");
          if (parts.length < 3 || parts[0] !== String(NIP89_HANDLER_KIND)) continue;
          const coord = tag[1];
          if (!recommendations.has(coord)) recommendations.set(coord, event.created_at);
        }
        continue;
      }
      if (event.kind === NIP89_HANDLER_KIND) {
        const hasKind = event.tags.some((tag) => tag.length >= 2 && tag[0] === "k" && tag[1] === String(targetKind));
        if (!hasKind) continue;
        const info = parseHandlerInfo(event);
        if (!info) continue;
        const coord = handlerCoordinate(event);
        if (coord && !handlersByCoord.has(coord)) handlersByCoord.set(coord, { event, info });
        if (!handlersById.has(event.id)) handlersById.set(event.id, { event, info });
      }
    }
  }
  const ordered: Array<{ event: NostrEvent; info: HandlerInfo; recommended: boolean }> = [];
  const used = new Set<string>();
  for (const coord of recommendations.keys()) {
    const entry = handlersByCoord.get(coord);
    if (!entry) continue;
    const id = entry.event.id ?? "";
    if (used.has(id)) continue;
    used.add(id);
    ordered.push({ ...entry, recommended: true });
    if (ordered.length >= MAX_NIP89_CANDIDATES) break;
  }
  if (ordered.length < MAX_NIP89_CANDIDATES) {
    for (const entry of handlersById.values()) {
      const id = entry.event.id ?? "";
      if (used.has(id)) continue;
      used.add(id);
      ordered.push({ ...entry, recommended: false });
      if (ordered.length >= MAX_NIP89_CANDIDATES) break;
    }
  }
  const out: Nip89Handler[] = [];
  const seenUrls = new Set<string>();
  for (const entry of ordered) {
    if (out.length >= MAX_NIP89_HANDLERS) break;
    const url = buildHandlerURL(entry.info.template, naddr);
    if (!url || seenUrls.has(url)) continue;
    seenUrls.add(url);
    let fallbackName = "Nostr app";
    try {
      fallbackName = new URL(entry.info.template.replace(/<bech32>/g, "naddr1test")).host || fallbackName;
    } catch {
      fallbackName = "Nostr app";
    }
    const name = entry.info.name || fallbackName;
    out.push({
      eventId: entry.event.id ?? "",
      pubkey: entry.event.pubkey,
      name,
      about: entry.info.about,
      template: entry.info.template,
      url,
      recommended: entry.recommended,
    });
  }
  return out;
}
