import { signedEventJSON } from "../event";
import { utf8Encode } from "../hex";
import type { NostrEvent } from "../types";

// NIP-23 long-form document parsing, bounds, and selection (docs/PUBLIC_DOCUMENTS_SPEC.md).
// Public document events are untrusted input: callers verify the signature first, then parse.

export const NIP23_KIND = 30023;
export const MAX_CONTENT_BYTES = 48 * 1024;
export const MAX_EVENT_JSON_BYTES = 120000;
export const MAX_TITLE_BYTES = 256;
export const MAX_SUMMARY_BYTES = 300;
export const MAX_TAG_COUNT = 10;
export const MAX_TAG_BYTES = 48;
export const MAX_D_BYTES = 128;
export const MAX_IMAGE_BYTES = 2048;
export const MAX_TOTAL_TAGS = 100;

export const SLUG_PATTERN = /^[a-z0-9][a-z0-9-]{0,63}$/;
export const LANGUAGE_NAMESPACE = "ISO-639-1";
const HEX64 = /^[0-9a-f]{64}$/;

// ISO 639-1 two-letter language codes accepted for NIP-32 self-labels in the ISO-639-1 namespace.
export const ISO_639_1_CODES: ReadonlySet<string> = new Set(
  (
    "aa ab ae af ak am an ar as av ay az ba be bg bh bi bm bn bo br bs ca ce ch co cr cs cu cv cy da de dv dz ee el en eo es et eu fa ff fi fj fo fr fy ga gd gl gn gu gv ha he hi ho hr ht hu hy hz ia id ie ig ii ik io is it iu ja jv ka kg ki kj kk kl km kn ko kr ks ku kv kw ky la lb lg li ln lo lt lu lv mg mh mi mk ml mn mr ms mt my na nb nd ne ng nl nn no nr nv ny oc oj om or os pa pi pl ps pt qu rm rn ro ru rw sa sc sd se sg si sk sl sm sn so sq sr ss st su sv sw ta te tg th ti tk tl tn to tr ts tt tw ty ug uk ur uz ve vi vo wa wo xh yi yo za zh zu"
  ).split(" "),
);

export function isIso6391Language(value: string): boolean {
  return /^[a-z]{2}$/.test(value) && ISO_639_1_CODES.has(value);
}

export interface PublicDocument {
  eventId: string;
  authorHex: string;
  d: string;
  title: string;
  summary: string;
  body: string;
  tags: string[];
  image: string | null;
  language: string | null;
  publishedAt: number | null;
  createdAt: number;
  eventJson: string;
}

export function isValidSlug(value: string): boolean {
  return SLUG_PATTERN.test(value);
}

function utf8Length(value: string): number {
  return utf8Encode(value).length;
}

function hasForbiddenControl(value: string): boolean {
  for (const ch of value) {
    const code = ch.codePointAt(0)!;
    if (code === 0x7f) return true;
    if (code <= 0x1f) return true;
  }
  return false;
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

function firstHeading(body: string): string | null {
  for (const line of body.split(/\r?\n/)) {
    const match = /^#\s+(.+?)\s*$/.exec(line);
    if (!match) continue;
    const text = match[1].replace(/\s+#+\s*$/, "").trim();
    if (text) return text;
  }
  return null;
}

function firstTagValue(tags: string[][], name: string): string | null {
  for (const tag of tags) {
    if (tag[0] === name) return tag.length >= 2 ? tag[1] : "";
  }
  return null;
}

/**
 * Parses and bounds-checks a kind-30023 event. Returns null when the event is not a valid public
 * document according to the spec bounds. Signature verification is the caller's responsibility.
 */
export function parseNip23(event: NostrEvent): PublicDocument | null {
  if (!event || event.kind !== NIP23_KIND) return null;
  if (typeof event.pubkey !== "string" || !HEX64.test(event.pubkey)) return null;
  if (typeof event.id !== "string" || !HEX64.test(event.id)) return null;
  if (!Number.isSafeInteger(event.created_at) || event.created_at < 0) return null;
  if (typeof event.content !== "string") return null;
  if (utf8Length(event.content) > MAX_CONTENT_BYTES) return null;
  if (!Array.isArray(event.tags) || event.tags.length > MAX_TOTAL_TAGS) return null;

  const tags: string[][] = [];
  for (const tag of event.tags) {
    if (!Array.isArray(tag) || tag.length === 0 || tag.length > 8) return null;
    for (const part of tag) {
      if (typeof part !== "string") return null;
    }
    tags.push(tag);
  }

  if (utf8Length(signedEventJSON(event)) > MAX_EVENT_JSON_BYTES) return null;

  const dTag = tags.find((tag) => tag[0] === "d");
  if (!dTag) return null;
  const d = dTag.length >= 2 ? dTag[1] : "";
  if (utf8Length(d) > MAX_D_BYTES || hasForbiddenControl(d)) return null;

  let titleTag: string | null = null;
  let summaryTag: string | null = null;
  let imageTag: string | null = null;
  let hasLanguageNamespace = false;
  let languageTag: string | null = null;
  const topicTags: string[] = [];
  for (const tag of tags) {
    const name = tag[0];
    const value = tag.length >= 2 ? tag[1] : "";
    if (name === "title") {
      if (titleTag === null) {
        if (utf8Length(value) > MAX_TITLE_BYTES || hasForbiddenControl(value)) return null;
        titleTag = value.trim();
      }
    } else if (name === "summary") {
      if (summaryTag === null) {
        if (utf8Length(value) > MAX_SUMMARY_BYTES || hasForbiddenControl(value)) return null;
        summaryTag = value.trim();
      }
    } else if (name === "image") {
      if (imageTag === null) {
        if (utf8Length(value) > MAX_IMAGE_BYTES || hasForbiddenControl(value)) return null;
        imageTag = value.trim();
      }
    } else if (name === "L") {
      if (value === LANGUAGE_NAMESPACE) hasLanguageNamespace = true;
    } else if (name === "l") {
      if (languageTag === null && tag.length >= 3 && tag[2] === LANGUAGE_NAMESPACE && isIso6391Language(value)) {
        languageTag = value;
      }
    } else if (name === "t") {
      if (utf8Length(value) < 1 || utf8Length(value) > MAX_TAG_BYTES) return null;
      if (value !== value.trim() || hasForbiddenControl(value)) return null;
      topicTags.push(value);
      if (topicTags.length > MAX_TAG_COUNT) return null;
    }
  }

  let publishedAt: number | null = null;
  const publishedRaw = firstTagValue(tags, "published_at");
  if (publishedRaw !== null && /^\d{1,12}$/.test(publishedRaw)) {
    const parsed = Number(publishedRaw);
    if (Number.isSafeInteger(parsed) && parsed >= 0) publishedAt = parsed;
  }

  const fallbackTitle = firstHeading(event.content) ?? d ?? "";
  const rawTitle = titleTag && titleTag.length > 0 ? titleTag : fallbackTitle;
  const title = clampUtf8(rawTitle.length > 0 ? rawTitle : "Untitled", MAX_TITLE_BYTES);

  return {
    eventId: event.id,
    authorHex: event.pubkey,
    d,
    title,
    summary: summaryTag ?? "",
    body: event.content,
    tags: topicTags,
    image: imageTag && imageTag.length > 0 ? imageTag : null,
    language: hasLanguageNamespace ? languageTag : null,
    publishedAt,
    createdAt: event.created_at,
    eventJson: signedEventJSON(event),
  };
}

/** Sorts newest `created_at` first; equal timestamps break ties on the lexicographically lowest id. */
export function compareDocuments(a: PublicDocument, b: PublicDocument): number {
  if (a.createdAt !== b.createdAt) return b.createdAt - a.createdAt;
  if (a.eventId < b.eventId) return -1;
  if (a.eventId > b.eventId) return 1;
  return 0;
}

export function selectNewest(docs: PublicDocument[]): PublicDocument | null {
  let best: PublicDocument | null = null;
  for (const doc of docs) {
    if (!best || compareDocuments(doc, best) < 0) best = doc;
  }
  return best;
}
