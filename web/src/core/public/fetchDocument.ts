import { parseNostrEvent, verifyEvent } from "../event";
import { hexToBytes, utf8Encode } from "../hex";
import { npubEncode } from "../identity";
import { isPublicClearnetRelayURL } from "../model/nip66";
import { isLoopbackRelayURL } from "../relay";
import { RelayClient, type RelayTimeouts, type RelayTransport } from "../sync/relayClient";
import { DEFAULT_RELAYS, type NostrEvent } from "../types";
import type { NaddrPointer, NeventPointer } from "./nip19";
import { MAX_D_BYTES, NIP23_KIND, parseNip23, selectNewest, type PublicDocument } from "./nip23";

// Read-only public document fetching over NIP-01 relays (docs/PUBLIC_DOCUMENTS_SPEC.md).
// Pure core: no signing, no encryption, no IndexedDB, no private store access.

export const MAX_OVERRIDE_RELAYS = 2;
export const MAX_HINT_RELAYS = 4;
export const MAX_PUBLISHER_RELAY_LIST = 10;
const RELAY_LIST_KIND = 10002;
const HEX64 = /^[0-9a-f]{64}$/;

export type PublicDocumentTarget =
  | { kind: "naddr"; pointer: NaddrPointer }
  | { kind: "nevent"; pointer: NeventPointer };

export type DocumentFailureCode = "invalid-target" | "not-found" | "all-relays-failed";

export interface DocumentProvenance {
  eventId: string;
  authorHex: string;
  authorNpub: string;
  createdAt: number;
  publishedAt: number | null;
  relaysWithDoc: string[];
  relaysTried: string[];
}

export interface PublicDocumentSuccess {
  ok: true;
  doc: PublicDocument;
  eventJson: string;
  provenance: DocumentProvenance;
}

export interface PublicDocumentFailure {
  ok: false;
  code: DocumentFailureCode;
  message: string;
  relaysTried?: string[];
}

export type PublicDocumentResult = PublicDocumentSuccess | PublicDocumentFailure;

export interface FetchDocumentOptions {
  transport?: RelayTransport;
  timeouts?: Partial<RelayTimeouts>;
  baseRelays?: readonly string[];
  relayOverride?: readonly string[];
  fetchAuthorRelays?: boolean;
}

function errorMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/**
 * Validates a relay URL received from untrusted input (NIP-19 hints, kind-10002 lists, route
 * overrides): public clearnet wss relays only, plus loopback ws relays for local testing.
 */
export function normalizePublicRelayURL(raw: string): string | null {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  let url: URL;
  try {
    url = new URL(trimmed);
  } catch {
    return null;
  }
  if (url.username || url.password) return null;
  const scheme = url.protocol.toLowerCase();
  if (scheme === "wss:") return isPublicClearnetRelayURL(trimmed) ? trimmed : null;
  if (scheme === "ws:") return isLoopbackRelayURL(trimmed) ? trimmed : null;
  return null;
}

function dedupe(values: string[]): string[] {
  const out: string[] = [];
  for (const value of values) {
    if (!out.includes(value)) out.push(value);
  }
  return out;
}

function failure(code: DocumentFailureCode, message: string, extra: Partial<PublicDocumentFailure> = {}): PublicDocumentFailure {
  return { ok: false, code, message, ...extra };
}

function npubForHex(hex: string): string {
  const bytes = hexToBytes(hex);
  return bytes ? npubEncode(bytes) : "";
}

function isNewerEvent(candidate: NostrEvent, current: NostrEvent): boolean {
  if (candidate.created_at !== current.created_at) return candidate.created_at > current.created_at;
  return (candidate.id ?? "") < (current.id ?? "");
}

interface DocFetchOutcome {
  url: string;
  ok: boolean;
  error?: string;
  events: PublicDocument[];
}

async function fetchDocsFromRelay(
  transport: RelayTransport,
  relayUrl: string,
  filter: Record<string, unknown>,
  accept: (event: NostrEvent) => boolean,
): Promise<DocFetchOutcome> {
  let raw: string[];
  try {
    raw = await transport.fetch(JSON.stringify(filter), relayUrl);
  } catch (err) {
    return { url: relayUrl, ok: false, error: errorMessage(err), events: [] };
  }
  const events: PublicDocument[] = [];
  for (const text of raw) {
    const event = parseNostrEvent(text);
    if (!event) continue;
    if (!verifyEvent(event)) continue;
    if (!accept(event)) continue;
    const doc = parseNip23(event);
    if (doc) events.push(doc);
  }
  return { url: relayUrl, ok: true, events };
}

async function fetchAuthorRelayList(
  transport: RelayTransport,
  discoveryRelays: readonly string[],
  authors: readonly string[],
): Promise<string[]> {
  if (authors.length === 0 || discoveryRelays.length === 0) return [];
  const authorSet = new Set(authors);
  const filter = JSON.stringify({ kinds: [RELAY_LIST_KIND], authors: [...authors] });
  const settled = await Promise.allSettled(
    discoveryRelays.map(async (relayUrl) => {
      const raw = await transport.fetch(filter, relayUrl);
      const events: NostrEvent[] = [];
      for (const text of raw) {
        const event = parseNostrEvent(text);
        if (!event) continue;
        if (event.kind !== RELAY_LIST_KIND) continue;
        if (!authorSet.has(event.pubkey)) continue;
        if (!verifyEvent(event)) continue;
        events.push(event);
      }
      return events;
    }),
  );
  const newestByAuthor = new Map<string, NostrEvent>();
  for (const result of settled) {
    if (result.status !== "fulfilled") continue;
    for (const event of result.value) {
      const current = newestByAuthor.get(event.pubkey);
      if (!current || isNewerEvent(event, current)) newestByAuthor.set(event.pubkey, event);
    }
  }
  const relays: string[] = [];
  for (const event of newestByAuthor.values()) {
    if (!Array.isArray(event.tags)) continue;
    for (const tag of event.tags) {
      if (!Array.isArray(tag) || tag[0] !== "r" || typeof tag[1] !== "string") continue;
      // NIP-65 roles: read from unmarked or read relays; never read from write-only relays.
      const marker = tag.length >= 3 && typeof tag[2] === "string" ? tag[2].trim().toLowerCase() : "";
      if (marker !== "" && marker !== "read") continue;
      const normalized = normalizePublicRelayURL(tag[1]);
      if (!normalized || relays.includes(normalized)) continue;
      relays.push(normalized);
      if (relays.length >= MAX_PUBLISHER_RELAY_LIST) break;
    }
    if (relays.length >= MAX_PUBLISHER_RELAY_LIST) break;
  }
  return relays;
}

export async function fetchPublicDocument(
  target: PublicDocumentTarget,
  options: FetchDocumentOptions = {},
): Promise<PublicDocumentResult> {
  const transport = options.transport ?? new RelayClient(options.timeouts ?? {});

  // Relay override (?relay=): replaces the default base set, capped at two validated relays.
  let baseRelays: string[];
  const overrideRaw = (options.relayOverride ?? []).map((value) => value.trim()).filter((value) => value.length > 0);
  if (overrideRaw.length > 0) {
    if (overrideRaw.length > MAX_OVERRIDE_RELAYS) {
      return failure("invalid-target", "Check that you copied the whole link, then try opening it again.");
    }
    const normalized: string[] = [];
    for (const raw of overrideRaw) {
      const url = normalizePublicRelayURL(raw);
      if (!url) {
        return failure("invalid-target", "Check that you copied the whole link, then try opening it again.");
      }
      if (!normalized.includes(url)) normalized.push(url);
    }
    baseRelays = normalized;
  } else {
    baseRelays = dedupe((options.baseRelays ?? DEFAULT_RELAYS).map((value) => value.trim()).filter((value) => value.length > 0));
  }
  if (baseRelays.length === 0) return failure("invalid-target", "This document can't be opened right now. Try again later.");

  let docFilter: Record<string, unknown>;
  let hintInput: readonly string[] = [];
  let expectedD: string | null = null;
  let wantedEventId: string | null = null;

  if (target.kind === "naddr") {
    const pointer = target.pointer;
    if (pointer.kind !== NIP23_KIND) {
      return failure("invalid-target", "This link points to a different kind of content, not a Markdown document.");
    }
    if (!HEX64.test(pointer.pubkey)) return failure("invalid-target", "Check that you copied the whole link, then try opening it again.");
    if (utf8Encode(pointer.identifier).length > MAX_D_BYTES) {
      return failure("invalid-target", "Check that you copied the whole link, then try opening it again.");
    }
    docFilter = { kinds: [NIP23_KIND], authors: [pointer.pubkey], "#d": [pointer.identifier] };
    hintInput = pointer.relays;
    expectedD = pointer.identifier;
  } else {
    const pointer = target.pointer;
    if (!HEX64.test(pointer.id)) return failure("invalid-target", "Check that you copied the whole link, then try opening it again.");
    if (pointer.kind !== undefined && pointer.kind !== NIP23_KIND) {
      return failure("invalid-target", "This link points to a different kind of content, not a Markdown document.");
    }
    docFilter = { ids: [pointer.id] };
    hintInput = pointer.relays;
    wantedEventId = pointer.id;
  }

  const hints: string[] = [];
  for (const raw of hintInput) {
    const normalized = normalizePublicRelayURL(raw);
    if (!normalized || hints.includes(normalized)) continue;
    hints.push(normalized);
    if (hints.length >= MAX_HINT_RELAYS) break;
  }
  const primaryRelays = dedupe([...baseRelays, ...hints]);

  const accept = (event: NostrEvent): boolean => {
    if (target.kind === "naddr") return event.pubkey === target.pointer.pubkey;
    if (event.id !== wantedEventId) return false;
    if (target.pointer.author !== undefined && event.pubkey !== target.pointer.author) return false;
    return true;
  };

  const outcomes: DocFetchOutcome[] = [];
  const attempted: string[] = [];
  const runRelay = async (url: string) => {
    attempted.push(url);
    outcomes.push(await fetchDocsFromRelay(transport, url, docFilter, accept));
  };

  const primaryTasks = primaryRelays.map((url) => runRelay(url));
  const authorKeys =
    target.kind === "naddr" ? [target.pointer.pubkey] : target.pointer.author ? [target.pointer.author] : [];
  const authorRelayTask = (async () => {
    if (options.fetchAuthorRelays === false || authorKeys.length === 0) return;
    const discoveryRelays = dedupe([...baseRelays, ...hints]);
    const discovered = await fetchAuthorRelayList(transport, discoveryRelays, authorKeys);
    const extras = discovered.filter((url) => !primaryRelays.includes(url));
    await Promise.all(extras.map((url) => runRelay(url)));
  })();

  await Promise.allSettled([...primaryTasks, authorRelayTask]);

  const relaysTried = dedupe(attempted);
  const anyRelayOk = outcomes.some((outcome) => outcome.ok);
  if (!anyRelayOk) {
    return failure("all-relays-failed", "The servers that hold this document didn't respond. Check your connection and try again.", { relaysTried });
  }

  const docs: PublicDocument[] = [];
  for (const outcome of outcomes) {
    for (const doc of outcome.events) docs.push(doc);
  }
  const winner = selectNewest(docs);
  if (winner) {
    const expectedMatch = expectedD === null || winner.d === expectedD;
    if (!expectedMatch) return failure("not-found", "This link may be incomplete, or the writer may have removed the document.", { relaysTried });
    const relaysWithDoc = dedupe(
      outcomes.filter((outcome) => outcome.events.some((doc) => doc.eventId === winner.eventId)).map((outcome) => outcome.url),
    );
    return {
      ok: true,
      doc: winner,
      eventJson: winner.eventJson,
      provenance: {
        eventId: winner.eventId,
        authorHex: winner.authorHex,
        authorNpub: npubForHex(winner.authorHex),
        createdAt: winner.createdAt,
        publishedAt: winner.publishedAt,
        relaysWithDoc,
        relaysTried,
      },
    };
  }

  return failure("not-found", "This link may be incomplete, or the writer may have removed the document.", { relaysTried });
}
