import { nip19 } from "nostr-tools";
import { parseNostrEvent, signEvent, signedEventJSON, verifyEvent } from "../event";
import { utf8Encode } from "../hex";
import { identityPublicKeyHex } from "../identity";
import { normalizePublicRelayURL } from "./fetchDocument";
import { RelayClient, type RelayTransport } from "../sync/relayClient";
import type { Note, NostrEvent } from "../types";
import { encodeNaddr } from "./nip19";
import {
  MAX_CONTENT_BYTES,
  MAX_EVENT_JSON_BYTES,
  MAX_IMAGE_BYTES,
  MAX_SUMMARY_BYTES,
  MAX_TAG_BYTES,
  MAX_TAG_COUNT,
  MAX_TITLE_BYTES,
  MAX_TOTAL_TAGS,
  NIP23_KIND,
  LANGUAGE_NAMESPACE,
  isIso6391Language,
  isValidSlug,
} from "./nip23";
import {
  extractImageReferences,
  isAllowedBlossomMediaURL,
  mirrorBlobToServer,
  normalizeBlossomServerList,
  type BlossomImageReference,
  type BlossomUrlOptions,
} from "./blossom";

// App-identity NIP-23 publishing (docs/PUBLIC_DOCUMENTS_SPEC.md §7). Public documents are signed
// with the identity key of the Markdown City app that authored the note. No separate publisher key.

export const PUBLIC_CLIENT_TAG = "markdown-city";
export const MAX_RELAY_HINTS = 4;
export const MAX_REFERENCE_TAGS = 32;

export type PublicPublishFailureCode =
  | "invalid-note"
  | "content-too-large"
  | "event-too-large"
  | "no-relays"
  | "lookup-failed"
  | "publish-failed";

export interface PublicRelayOutcome {
  relay: string;
  ok: boolean;
  error: string | null;
}

export interface PublicMediaOutcome {
  server: string;
  sha256: string;
  ok: boolean;
  error: string | null;
  url: string | null;
}

export interface PublicPublishSuccess {
  ok: true;
  unchanged: boolean;
  eventId: string;
  d: string;
  createdAt: number;
  publishedAt: number;
  naddr: string;
  relayHints: string[];
  relays: PublicRelayOutcome[];
  media: PublicMediaOutcome[];
  eventJson: string;
}

export interface PublicPublishFailure {
  ok: false;
  code: PublicPublishFailureCode;
  message: string;
  relays: PublicRelayOutcome[];
}

export type PublicPublishResult = PublicPublishSuccess | PublicPublishFailure;

export class PublicPublishError extends Error {
  readonly code: PublicPublishFailureCode;

  constructor(code: PublicPublishFailureCode, message: string) {
    super(message);
    this.name = "PublicPublishError";
    this.code = code;
  }
}

export interface PublicPublishMetadataInput {
  summary?: string;
  image?: string;
  language?: string;
}

export interface PublicPublishMetadata {
  summary: string;
  image: string;
  language: string;
}

export interface PublicPublishState {
  eventId: string;
  d: string;
  createdAt: number;
  publishedAt: number;
  naddr: string;
  relayHints: string[];
  relays: PublicRelayOutcome[];
  media: PublicMediaOutcome[];
  eventJson: string;
  title: string;
  body: string;
  tags: string[];
  metadata: PublicPublishMetadata;
  publishedLocallyAt: number;
}

export interface UploadedImage {
  url: string;
  sha256: string;
  size: number;
  type: string;
  uploaded: number;
  server: string;
}

export type PublicPublishProgress =
  | { phase: "lookup"; status: "done"; relayCount: number; found: boolean }
  | { phase: "relay"; status: "start" | "ok" | "error"; relay: string; error: string | null }
  | { phase: "media"; status: "start" | "ok" | "error"; server: string; sha256: string; url: string | null; error: string | null };

export type PublicPublishProgressHandler = (event: PublicPublishProgress) => void;

function emitProgress(handler: PublicPublishProgressHandler | undefined, event: PublicPublishProgress): void {
  if (!handler) return;
  try {
    handler(event);
  } catch {
    /* progress listeners must never break publishing */
  }
}

export interface PublicDocumentBuildOptions {
  createdAt: number;
  publishedAt: number;
  metadata?: PublicPublishMetadataInput;
  allowLoopback?: boolean;
}

function utf8Length(value: string): number {
  return utf8Encode(value).length;
}

function stripControls(value: string): string {
  // Whitespace control characters become a single space so words stay separated; any other
  // control character is dropped (the reader rejects all controls in title and t tags).
  let out = "";
  let pendingSpace = false;
  for (const ch of value) {
    const code = ch.codePointAt(0)!;
    if (code === 0x20 || code === 0x09 || code === 0x0a || code === 0x0b || code === 0x0c || code === 0x0d) {
      if (out.length > 0) pendingSpace = true;
      continue;
    }
    if (code === 0x7f || code <= 0x1f) continue;
    if (pendingSpace) {
      out += " ";
      pendingSpace = false;
    }
    out += ch;
  }
  return out;
}

function clampUtf8(value: string, maxBytes: number): string {
  let out = "";
  let used = 0;
  for (const ch of value) {
    const size = utf8Length(ch);
    if (used + size > maxBytes) break;
    out += ch;
    used += size;
  }
  return out;
}

/** Sanitizes a note title for the NIP-23 title tag: no control characters, ≤ 256 UTF-8 bytes. */
export function sanitizePublicTitle(raw: string): string {
  return clampUtf8(stripControls(raw).trim(), MAX_TITLE_BYTES).trim();
}

/** Sanitizes note tags for NIP-23 t tags: trimmed, no controls, 1–48 bytes, deduped, max 10. */
export function sanitizePublicTags(tags: readonly string[]): string[] {
  const out: string[] = [];
  for (const raw of tags) {
    if (typeof raw !== "string") continue;
    const cleaned = clampUtf8(stripControls(raw).trim(), MAX_TAG_BYTES).trim();
    if (cleaned.length === 0) continue;
    if (out.includes(cleaned)) continue;
    out.push(cleaned);
    if (out.length >= MAX_TAG_COUNT) break;
  }
  return out;
}

/** Sanitizes the optional NIP-23 summary tag: no controls, trimmed, ≤ 300 UTF-8 bytes. */
export function sanitizePublicSummary(raw: string): string {
  if (typeof raw !== "string") return "";
  return clampUtf8(stripControls(raw).trim(), MAX_SUMMARY_BYTES).trim();
}

/** Validates and normalizes optional publish metadata (summary, cover image URL, language). */
export function normalizePublishMetadata(raw?: PublicPublishMetadataInput, options: BlossomUrlOptions = {}): PublicPublishMetadata {
  if (!raw) return { summary: "", image: "", language: "" };
  if (typeof raw !== "object" || Array.isArray(raw)) {
    throw new PublicPublishError("invalid-note", "Publish metadata is invalid.");
  }
  const summary = typeof raw.summary === "string" ? sanitizePublicSummary(raw.summary) : "";
  let image = "";
  if (typeof raw.image === "string" && raw.image.trim()) {
    const trimmed = raw.image.trim();
    if (utf8Length(trimmed) > MAX_IMAGE_BYTES || !isAllowedBlossomMediaURL(trimmed, options)) {
      throw new PublicPublishError("invalid-note", "Cover image must be a secure HTTPS image address.");
    }
    image = trimmed;
  }
  let language = "";
  if (typeof raw.language === "string" && raw.language.trim()) {
    const trimmed = raw.language.trim().toLowerCase();
    if (!isIso6391Language(trimmed)) {
      throw new PublicPublishError("invalid-note", "Language must be a lowercase two-letter ISO 639-1 code.");
    }
    language = trimmed;
  }
  return { summary, image, language };
}

function readTag(event: NostrEvent, name: string): string | null {
  for (const tag of event.tags) {
    if (!Array.isArray(tag) || tag[0] !== name) continue;
    return typeof tag[1] === "string" ? tag[1] : null;
  }
  return null;
}

function readLanguage(event: NostrEvent): string | null {
  let hasNamespace = false;
  let language: string | null = null;
  for (const tag of event.tags) {
    if (!Array.isArray(tag)) continue;
    if (tag[0] === "L" && tag[1] === LANGUAGE_NAMESPACE) hasNamespace = true;
    if (tag[0] === "l" && tag.length >= 3 && tag[2] === LANGUAGE_NAMESPACE && typeof tag[1] === "string" && isIso6391Language(tag[1])) {
      if (language === null) language = tag[1];
    }
  }
  return hasNamespace ? language : null;
}

function relayHint(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const normalized = normalizePublicRelayURL(value);
  return normalized;
}

function referenceTagsFromBody(body: string, maxRefs: number): string[][] {
  if (!body || maxRefs <= 0) return [];
  const out: string[][] = [];
  const seen = new Set<string>();
  const pattern = /nostr:([a-z0-9]{10,2000})/gi;
  let match: RegExpExecArray | null;
  while ((match = pattern.exec(body)) !== null) {
    if (out.length >= maxRefs) break;
    const code = match[1].toLowerCase();
    if (!code.startsWith("npub1") && !code.startsWith("nprofile1") && !code.startsWith("note1") && !code.startsWith("nevent1") && !code.startsWith("naddr1")) {
      continue;
    }
    let decoded: { type: string; data: unknown };
    try {
      decoded = nip19.decode(code) as unknown as { type: string; data: unknown };
    } catch {
      continue;
    }
    const data = decoded.data;
    if (decoded.type === "npub" && typeof data === "string" && /^[0-9a-f]{64}$/.test(data)) {
      const key = "p:" + data;
      if (seen.has(key)) continue;
      seen.add(key);
      out.push(["p", data]);
    } else if (decoded.type === "nprofile" && data && typeof data === "object") {
      const p = data as { pubkey?: unknown; relays?: unknown };
      if (typeof p.pubkey !== "string" || !/^[0-9a-f]{64}$/.test(p.pubkey)) continue;
      const key = "p:" + p.pubkey;
      const hint = Array.isArray(p.relays) ? p.relays.map(relayHint).find((r): r is string => r !== null) : undefined;
      if (seen.has(key)) {
        const existing = out.find((tag) => tag[0] === "p" && tag[1] === p.pubkey);
        if (existing && hint && existing.length === 2) existing.push(hint);
        continue;
      }
      seen.add(key);
      out.push(hint ? ["p", p.pubkey, hint] : ["p", p.pubkey]);
    } else if (decoded.type === "note" && typeof data === "string" && /^[0-9a-f]{64}$/.test(data)) {
      const key = "e:" + data;
      if (seen.has(key)) continue;
      seen.add(key);
      out.push(["e", data]);
    } else if (decoded.type === "nevent" && data && typeof data === "object") {
      const e = data as { id?: unknown; relays?: unknown };
      if (typeof e.id !== "string" || !/^[0-9a-f]{64}$/.test(e.id)) continue;
      const key = "e:" + e.id;
      const hint = Array.isArray(e.relays) ? e.relays.map(relayHint).find((r): r is string => r !== null) : undefined;
      if (seen.has(key)) {
        const existing = out.find((tag) => tag[0] === "e" && tag[1] === e.id);
        if (existing && hint && existing.length === 2) existing.push(hint);
        continue;
      }
      seen.add(key);
      out.push(hint ? ["e", e.id, hint] : ["e", e.id]);
    } else if (decoded.type === "naddr" && data && typeof data === "object") {
      const a = data as { identifier?: unknown; pubkey?: unknown; kind?: unknown; relays?: unknown };
      if (typeof a.identifier !== "string" || typeof a.pubkey !== "string" || typeof a.kind !== "number") continue;
      if (!/^[0-9a-f]{64}$/.test(a.pubkey)) continue;
      if (!Number.isSafeInteger(a.kind) || a.kind < 0 || a.kind > 0xffffffff) continue;
      if (utf8Length(a.identifier) > 256 || /[\u0000-\u001f\u007f]/.test(a.identifier)) continue;
      const coord = a.kind + ":" + a.pubkey + ":" + a.identifier;
      const key = "a:" + coord;
      const hint = Array.isArray(a.relays) ? a.relays.map(relayHint).find((r): r is string => r !== null) : undefined;
      if (seen.has(key)) {
        const existing = out.find((tag) => tag[0] === "a" && tag[1] === coord);
        if (existing && hint && existing.length === 2) existing.push(hint);
        continue;
      }
      seen.add(key);
      out.push(hint ? ["a", coord, hint] : ["a", coord]);
    }
  }
  return out;
}

/**
 * Builds and signs the NIP-23 kind-30023 event for a saved note with the app identity key.
 * The document address (d) is the note id, so edits keep the same address and share link.
 */
export function buildPublicDocumentEvent(
  note: Pick<Note, "id" | "title" | "body" | "tags">,
  identityPriv: Uint8Array,
  options: PublicDocumentBuildOptions,
): NostrEvent {
  if (!isValidSlug(note.id)) {
    throw new PublicPublishError("invalid-note", "This note can't be published.");
  }
  const createdAt = Math.trunc(options.createdAt);
  const publishedAt = Math.trunc(options.publishedAt);
  if (!Number.isSafeInteger(createdAt) || createdAt < 0 || !Number.isSafeInteger(publishedAt) || publishedAt < 0) {
    throw new PublicPublishError("invalid-note", "This note can't be published.");
  }
  if (utf8Length(note.body) > MAX_CONTENT_BYTES) {
    throw new PublicPublishError("content-too-large", "This note is too large to publish publicly (limit 48 KiB).");
  }
  const metadata = normalizePublishMetadata(options.metadata, { allowLoopback: options.allowLoopback === true });
  const tags: string[][] = [[ "d", note.id ]];
  const title = sanitizePublicTitle(note.title);
  if (title.length > 0) tags.push(["title", title]);
  if (metadata.summary.length > 0) tags.push(["summary", metadata.summary]);
  if (metadata.image.length > 0) tags.push(["image", metadata.image]);
  tags.push(["published_at", String(publishedAt)]);
  if (metadata.language.length > 0) {
    tags.push(["L", LANGUAGE_NAMESPACE]);
    tags.push(["l", metadata.language, LANGUAGE_NAMESPACE]);
  }
  for (const tag of sanitizePublicTags(note.tags)) tags.push(["t", tag]);
  const availableRefSlots = Math.max(0, MAX_TOTAL_TAGS - tags.length - 1);
  for (const ref of referenceTagsFromBody(note.body, Math.min(MAX_REFERENCE_TAGS, availableRefSlots))) {
    tags.push(ref);
  }
  tags.push(["client", PUBLIC_CLIENT_TAG]);
  if (tags.length > MAX_TOTAL_TAGS) {
    throw new PublicPublishError("event-too-large", "The public event has too many tags.");
  }
  const signed = signEvent(
    {
      kind: NIP23_KIND,
      pubkey: "",
      created_at: createdAt,
      tags,
      content: note.body,
    },
    identityPriv,
  );
  if (utf8Length(signedEventJSON(signed)) > MAX_EVENT_JSON_BYTES) {
    throw new PublicPublishError("event-too-large", "The public event is too large (limit 120,000 bytes).");
  }
  return signed;
}

function matchesAddress(event: NostrEvent, pubkeyHex: string, slug: string): boolean {
  if (event.kind !== NIP23_KIND || event.pubkey !== pubkeyHex) return false;
  return event.tags.some((tag) => Array.isArray(tag) && tag[0] === "d" && tag[1] === slug);
}

function newestEvent(events: NostrEvent[]): NostrEvent | null {
  let best: NostrEvent | null = null;
  for (const event of events) {
    if (!best) {
      best = event;
      continue;
    }
    if (event.created_at > best.created_at) best = event;
    else if (event.created_at === best.created_at && (event.id ?? "") < (best.id ?? "")) best = event;
  }
  return best;
}

function readPublishedAt(event: NostrEvent): number | null {
  const value = readTag(event, "published_at");
  if (value === null || !/^\d{1,12}$/.test(value)) return null;
  const parsed = Number(value);
  return Number.isSafeInteger(parsed) && parsed >= 0 ? parsed : null;
}

function sameStringList(a: readonly string[], b: readonly string[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

/** Compares only normalized document content: title, raw body, t tags, and optional metadata. */
export function isUnchangedPublicDocument(
  note: Pick<Note, "title" | "body" | "tags">,
  existing: NostrEvent,
  metadataInput?: PublicPublishMetadataInput,
  options: BlossomUrlOptions = {},
): boolean {
  if (existing.content !== note.body) return false;
  const existingTitle = sanitizePublicTitle(readTag(existing, "title") ?? "");
  if (sanitizePublicTitle(note.title) !== existingTitle) return false;
  const existingTags = sanitizePublicTags(
    existing.tags
      .filter((tag): tag is string[] => Array.isArray(tag) && tag[0] === "t" && typeof tag[1] === "string")
      .map((tag) => tag[1]),
  );
  if (!sameStringList(sanitizePublicTags(note.tags), existingTags)) return false;
  const metadata = normalizePublishMetadata(metadataInput, options);
  const existingSummary = sanitizePublicSummary(readTag(existing, "summary") ?? "");
  if (metadata.summary !== existingSummary) return false;
  const existingImage = (readTag(existing, "image") ?? "").trim();
  if (metadata.image !== existingImage) return false;
  const existingLanguage = readLanguage(existing) ?? "";
  if (metadata.language !== existingLanguage) return false;
  return true;
}

interface LookupOutcome {
  status: "found" | "none" | "failed";
  event: NostrEvent | null;
  foundRelays: string[];
  relays: PublicRelayOutcome[];
}

async function fetchExistingDocument(
  transport: RelayTransport,
  relays: readonly string[],
  pubkeyHex: string,
  slug: string,
): Promise<LookupOutcome> {
  const filter = JSON.stringify({ kinds: [NIP23_KIND], authors: [pubkeyHex], "#d": [slug] });
  const settled = await Promise.all(
    relays.map(async (relayUrl) => {
      try {
        const raw = await transport.fetch(filter, relayUrl);
        const events: NostrEvent[] = [];
        for (const text of raw) {
          const event = parseNostrEvent(text);
          if (!event) continue;
          if (!matchesAddress(event, pubkeyHex, slug)) continue;
          if (!verifyEvent(event)) continue;
          events.push(event);
        }
        return { relay: relayUrl, ok: true, error: null as string | null, events };
      } catch (err) {
        return { relay: relayUrl, ok: false, error: err instanceof Error ? err.message : String(err), events: [] as NostrEvent[] };
      }
    }),
  );
  const relayOutcomes = settled.map(({ relay, ok, error }) => ({ relay, ok, error }));
  const answered = settled.filter((outcome) => outcome.ok);
  if (answered.length === 0) {
    return { status: "failed", event: null, foundRelays: [], relays: relayOutcomes };
  }
  const all: NostrEvent[] = [];
  for (const outcome of answered) all.push(...outcome.events);
  const winner = newestEvent(all);
  if (!winner) {
    return { status: "none", event: null, foundRelays: [], relays: relayOutcomes };
  }
  const winnerId = winner.id ?? "";
  const foundRelays: string[] = [];
  for (const outcome of settled) {
    if (!outcome.ok) continue;
    if (!outcome.events.some((event) => (event.id ?? "") === winnerId)) continue;
    if (!foundRelays.includes(outcome.relay)) foundRelays.push(outcome.relay);
  }
  return { status: "found", event: winner, foundRelays, relays: relayOutcomes };
}

function failure(code: PublicPublishFailureCode, message: string, outcomes: PublicRelayOutcome[] = []): PublicPublishFailure {
  return { ok: false, code, message, relays: outcomes };
}

function mediaRefsForNote(body: string, image: string): { blossom: BlossomImageReference[]; nonBlossom: string[] } {
  return extractImageReferences(body, image ? [image] : []);
}

interface MirrorOptions {
  fetchFn?: typeof fetch;
  nowSec?: number;
  allowLoopback?: boolean;
  onProgress?: PublicPublishProgressHandler;
}

async function mirrorOne(
  server: string,
  ref: BlossomImageReference,
  identityPriv: Uint8Array,
  options: MirrorOptions,
): Promise<PublicMediaOutcome> {
  emitProgress(options.onProgress, { phase: "media", status: "start", server, sha256: ref.hash, url: null, error: null });
  const present = ref.sources.find((source) => {
    if (!source.startsWith(server + "/")) return false;
    return true;
  });
  if (present) {
    emitProgress(options.onProgress, { phase: "media", status: "ok", server, sha256: ref.hash, url: present, error: null });
    return { server, sha256: ref.hash, ok: true, error: null, url: present };
  }
  try {
    const descriptor = await mirrorBlobToServer(server, ref.hash, ref.sources, identityPriv, {
      fetchFn: options.fetchFn,
      nowSec: options.nowSec,
      allowLoopback: options.allowLoopback,
    });
    emitProgress(options.onProgress, { phase: "media", status: "ok", server, sha256: ref.hash, url: descriptor.url, error: null });
    return { server, sha256: ref.hash, ok: true, error: null, url: descriptor.url };
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    emitProgress(options.onProgress, { phase: "media", status: "error", server, sha256: ref.hash, url: null, error: message });
    return { server, sha256: ref.hash, ok: false, error: message, url: null };
  }
}

async function mirrorAll(
  refs: readonly BlossomImageReference[],
  servers: readonly string[],
  identityPriv: Uint8Array,
  options: MirrorOptions,
): Promise<PublicMediaOutcome[]> {
  if (refs.length === 0 || servers.length === 0) return [];
  const tasks: Array<Promise<PublicMediaOutcome>> = [];
  for (const server of servers) {
    for (const ref of refs) {
      tasks.push(mirrorOne(server, ref, identityPriv, options));
    }
  }
  return Promise.all(tasks);
}

export interface PublishPublicDocumentOptions {
  transport?: RelayTransport;
  nowMs?: number;
  metadata?: PublicPublishMetadataInput;
  mediaServers?: readonly string[];
  fetchFn?: typeof fetch;
  allowLoopback?: boolean;
  onProgress?: PublicPublishProgressHandler;
}

/**
 * Publishes a saved note as a NIP-23 public document signed by the app identity key.
 * Publish targets are the app's configured write relays; the newest existing event for the
 * same address is fetched first so created_at strictly increases and published_at is kept.
 * Identical content returns unchanged: true without signing or broadcasting a duplicate.
 * Referenced hash-addressed images are mirrored to the configured Blossom servers and
 * reported as per-destination media outcomes.
 */
export async function publishPublicDocument(
  note: Note,
  identityPriv: Uint8Array,
  writeRelays: readonly string[],
  options: PublishPublicDocumentOptions = {},
): Promise<PublicPublishResult> {
  const nowMs = options.nowMs ?? Date.now();
  const relays: string[] = [];
  for (const raw of writeRelays) {
    const trimmed = raw.trim();
    if (!trimmed || relays.includes(trimmed)) continue;
    relays.push(trimmed);
  }
  if (note.deleted || !isValidSlug(note.id)) return failure("invalid-note", "This note can't be published.");
  if (utf8Length(note.body) > MAX_CONTENT_BYTES) {
    return failure("content-too-large", "This note is too large to publish publicly (limit 48 KiB).");
  }
  if (relays.length === 0) return failure("no-relays", "No write relays are configured.");
  let metadata: PublicPublishMetadata;
  try {
    metadata = normalizePublishMetadata(options.metadata, { allowLoopback: options.allowLoopback === true });
  } catch (err) {
    if (err instanceof PublicPublishError) return failure(err.code, err.message);
    throw err;
  }

  const pubkeyHex = identityPublicKeyHex(identityPriv);
  const transport = options.transport ?? new RelayClient();
  const lookup = await fetchExistingDocument(transport, relays, pubkeyHex, note.id);
  emitProgress(options.onProgress, {
    phase: "lookup",
    status: "done",
    relayCount: lookup.relays.length,
    found: lookup.status === "found",
  });
  if (lookup.status === "failed") {
    return failure(
      "lookup-failed",
      "Couldn't check whether this note was already published. Try again.",
      lookup.relays,
    );
  }
  const existing = lookup.event;
  if (existing && isUnchangedPublicDocument(note, existing, metadata, { allowLoopback: options.allowLoopback === true })) {
    const createdAt = existing.created_at;
    const publishedAt = readPublishedAt(existing) ?? Math.max(1, existing.created_at);
    const relayHints = lookup.foundRelays.slice(0, MAX_RELAY_HINTS);
    const naddr = encodeNaddr({ identifier: note.id, pubkey: pubkeyHex, kind: NIP23_KIND, relays: relayHints });
    if (!naddr || !existing.id) return failure("invalid-note", "This note can't be published.");
    return {
      ok: true,
      unchanged: true,
      eventId: existing.id,
      d: note.id,
      createdAt,
      publishedAt,
      naddr,
      relayHints,
      relays: relayHints.map((relay) => ({ relay, ok: true, error: null })),
      media: [],
      eventJson: signedEventJSON(existing),
    };
  }

  const nowSec = Math.max(1, Math.floor(nowMs / 1000));
  const updatedSec = Math.max(0, Math.floor((note.updated_at ?? 0) / 1000));
  const baseCreated = Math.max(nowSec, updatedSec);
  const createdAt = existing ? Math.max(baseCreated, existing.created_at + 1) : baseCreated;
  const publishedAt = existing ? (readPublishedAt(existing) ?? Math.max(1, existing.created_at)) : nowSec;

  let event: NostrEvent;
  try {
    event = buildPublicDocumentEvent(note, identityPriv, { createdAt, publishedAt, metadata, allowLoopback: options.allowLoopback === true });
  } catch (err) {
    if (err instanceof PublicPublishError) return failure(err.code, err.message);
    throw err;
  }

  const eventJson = signedEventJSON(event);
  const outcomes = await Promise.all(
    relays.map(async (relay): Promise<PublicRelayOutcome> => {
      emitProgress(options.onProgress, { phase: "relay", status: "start", relay, error: null });
      try {
        await transport.publish(eventJson, relay);
        emitProgress(options.onProgress, { phase: "relay", status: "ok", relay, error: null });
        return { relay, ok: true, error: null };
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        emitProgress(options.onProgress, { phase: "relay", status: "error", relay, error: message });
        return { relay, ok: false, error: message };
      }
    }),
  );
  const acked = outcomes.filter((outcome) => outcome.ok).map((outcome) => outcome.relay);
  if (acked.length === 0) return failure("publish-failed", "Couldn't publish to any relay.", outcomes);
  const relayHints = acked.slice(0, MAX_RELAY_HINTS);
  const naddr = encodeNaddr({ identifier: note.id, pubkey: pubkeyHex, kind: NIP23_KIND, relays: relayHints });
  if (!naddr || !event.id) return failure("invalid-note", "This note can't be published.", outcomes);

  const mediaServers = normalizeBlossomServerList(options.mediaServers ?? [], { allowLoopback: options.allowLoopback === true });
  const refs = mediaRefsForNote(note.body, metadata.image);
  const media = await mirrorAll(refs.blossom, mediaServers, identityPriv, {
    fetchFn: options.fetchFn,
    nowSec,
    allowLoopback: options.allowLoopback === true,
    onProgress: options.onProgress,
  });

  return {
    ok: true,
    unchanged: false,
    eventId: event.id,
    d: note.id,
    createdAt,
    publishedAt,
    naddr,
    relayHints,
    relays: outcomes,
    media,
    eventJson,
  };
}

export interface RetryPublicPublishOptions {
  transport?: RelayTransport;
  expectedPubkey?: string;
  expectedD?: string;
  previousMedia?: readonly PublicMediaOutcome[];
  identityPriv?: Uint8Array;
  fetchFn?: typeof fetch;
  allowLoopback?: boolean;
  onProgress?: PublicPublishProgressHandler;
}

function normalizeMediaOutcomes(raw: readonly PublicMediaOutcome[] | undefined, allowLoopback: boolean): PublicMediaOutcome[] {
  const merged: PublicMediaOutcome[] = [];
  const index = new Map<string, number>();
  for (const outcome of raw ?? []) {
    if (!outcome || typeof outcome !== "object") continue;
    if (typeof outcome.server !== "string" || typeof outcome.sha256 !== "string") continue;
    const server = normalizeBlossomServerList([outcome.server], { allowLoopback })[0];
    if (!server || !/^[0-9a-f]{64}$/.test(outcome.sha256)) continue;
    const key = server + "|" + outcome.sha256;
    if (index.has(key)) continue;
    index.set(key, merged.length);
    const ok = outcome.ok === true;
    merged.push({
      server,
      sha256: outcome.sha256,
      ok,
      error: ok ? null : typeof outcome.error === "string" ? outcome.error : "failed",
      url: typeof outcome.url === "string" && outcome.url ? outcome.url : null,
    });
  }
  return merged;
}

/**
 * Retries only the failed relay destinations and failed media destinations of a successful
 * publish, resending the exact signed event JSON. The event identity, timestamps, and document
 * coordinate stay unchanged; relay hints and naddr are recomputed from the merged acknowledged
 * relay set.
 */
export async function retryPublicDocumentPublish(
  eventJson: string,
  previousRelays: readonly PublicRelayOutcome[],
  options: RetryPublicPublishOptions = {},
): Promise<PublicPublishResult> {
  const event = parseNostrEvent(eventJson);
  if (!event || !event.id || !verifyEvent(event) || event.kind !== NIP23_KIND) {
    return failure("invalid-note", "This note can't be published.");
  }
  if (options.expectedPubkey && event.pubkey !== options.expectedPubkey) {
    return failure("invalid-note", "This note can't be published.");
  }
  const d = readTag(event, "d");
  if (!d || !isValidSlug(d) || (options.expectedD && d !== options.expectedD)) {
    return failure("invalid-note", "This note can't be published.");
  }
  const merged: PublicRelayOutcome[] = [];
  const index = new Map<string, number>();
  const originalAcked: string[] = [];
  for (const outcome of previousRelays) {
    if (!outcome || typeof outcome.relay !== "string" || outcome.relay.length === 0) continue;
    if (index.has(outcome.relay)) continue;
    index.set(outcome.relay, merged.length);
    const ok = outcome.ok === true;
    if (ok) originalAcked.push(outcome.relay);
    merged.push({
      relay: outcome.relay,
      ok,
      error: ok ? null : (typeof outcome.error === "string" ? outcome.error : null),
    });
  }
  if (originalAcked.length === 0) {
    return failure("publish-failed", "Couldn't retry this publish.", merged);
  }
  const transport = options.transport ?? new RelayClient();
  const failed = merged.filter((outcome) => !outcome.ok);
  const retryResults = await Promise.all(
    failed.map(async (outcome): Promise<PublicRelayOutcome> => {
      emitProgress(options.onProgress, { phase: "relay", status: "start", relay: outcome.relay, error: null });
      try {
        await transport.publish(eventJson, outcome.relay);
        emitProgress(options.onProgress, { phase: "relay", status: "ok", relay: outcome.relay, error: null });
        return { relay: outcome.relay, ok: true, error: null };
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        emitProgress(options.onProgress, { phase: "relay", status: "error", relay: outcome.relay, error: message });
        return { relay: outcome.relay, ok: false, error: message };
      }
    }),
  );
  for (const result of retryResults) {
    const at = index.get(result.relay);
    if (at !== undefined) merged[at] = result;
  }
  const newlyAcked = retryResults.filter((outcome) => outcome.ok).map((outcome) => outcome.relay);
  const hints: string[] = [];
  for (const relay of [...originalAcked, ...newlyAcked]) {
    if (hints.includes(relay)) continue;
    hints.push(relay);
    if (hints.length >= MAX_RELAY_HINTS) break;
  }
  const relayHints = hints;
  const naddr = encodeNaddr({ identifier: d, pubkey: event.pubkey, kind: NIP23_KIND, relays: relayHints });
  if (!naddr) return failure("invalid-note", "This note can't be published.", merged);
  const createdAt = Math.trunc(event.created_at);
  const publishedAt = readPublishedAt(event) ?? Math.max(1, createdAt);
  const media = normalizeMediaOutcomes(options.previousMedia, options.allowLoopback === true);
  const failedMedia = media.filter((outcome) => !outcome.ok);
  if (failedMedia.length > 0) {
    const image = readTag(event, "image") ?? "";
    const refs = mediaRefsForNote(event.content, image).blossom;
    const byHash = new Map(refs.map((ref) => [ref.hash, ref]));
    const updates = await Promise.all(
      failedMedia.map(async (outcome) => {
        const ref = byHash.get(outcome.sha256);
        const fail = (message: string) => {
          emitProgress(options.onProgress, {
            phase: "media",
            status: "error",
            server: outcome.server,
            sha256: outcome.sha256,
            url: null,
            error: message,
          });
          return { ...outcome, ok: false, error: message };
        };
        if (!ref) return fail("No image source is available to mirror.");
        if (!options.identityPriv) return fail("Signing key unavailable.");
        return mirrorOne(outcome.server, ref, options.identityPriv, {
          fetchFn: options.fetchFn,
          allowLoopback: options.allowLoopback === true,
          onProgress: options.onProgress,
        });
      }),
    );
    const mediaIndex = new Map(media.map((item, i) => [item.server + "|" + item.sha256, i]));
    for (const updated of updates) {
      const at = mediaIndex.get(updated.server + "|" + updated.sha256);
      if (at !== undefined) media[at] = updated;
    }
  }
  return {
    ok: true,
    unchanged: false,
    eventId: event.id,
    d,
    createdAt,
    publishedAt,
    naddr,
    relayHints,
    relays: merged,
    media,
    eventJson,
  };
}
