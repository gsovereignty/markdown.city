import { compareUtf8, sha256Utf8, utf8Encode } from "./hex";
import { escapeJsonString, jsonStringArray } from "./json";
import { isValidNoteId, isValidOpId } from "./op";
import type { Sidecar } from "./types";

export const SIDECAR_FIELDS = ["v", "op", "id", "content_hash", "summary", "keywords", "model", "generated_at", "device", "op_id"] as const;

export function contentHash(title: string, body: string, tags: string[]): string {
  return sha256Utf8("[" + escapeJsonString(title) + "," + escapeJsonString(body) + "," + jsonStringArray(tags) + "]");
}

export function compareSidecars(a: Sidecar, b: Sidecar): number {
  if (a.generated_at !== b.generated_at) return a.generated_at < b.generated_at ? -1 : 1;
  const d = compareUtf8(a.device, b.device);
  if (d !== 0) return d;
  return compareUtf8(a.op_id, b.op_id);
}

export function sidecarToJSON(s: Sidecar): string {
  return (
    '{"v":' + s.v +
    ',"op":"meta"' +
    ',"id":' + escapeJsonString(s.id) +
    ',"content_hash":' + escapeJsonString(s.content_hash) +
    ',"summary":' + escapeJsonString(s.summary) +
    ',"keywords":' + jsonStringArray(s.keywords) +
    ',"model":' + escapeJsonString(s.model) +
    ',"generated_at":' + s.generated_at +
    ',"device":' + escapeJsonString(s.device) +
    ',"op_id":' + escapeJsonString(s.op_id) +
    "}"
  );
}

function asSafeInt(value: unknown): number | null {
  if (typeof value !== "number" || !Number.isSafeInteger(value)) return null;
  return value;
}

function charLength(value: string): number {
  return Array.from(value).length;
}

function hasControl(value: string, allowNewlineTab: boolean): boolean {
  for (const ch of value) {
    const v = ch.codePointAt(0)!;
    if (v === 0x7f) return true;
    if (v <= 0x1f) {
      if (allowNewlineTab && (v === 0x0a || v === 0x09)) continue;
      return true;
    }
  }
  return false;
}

export function isValidContentHash(value: string): boolean {
  return /^[0-9a-f]{64}$/.test(value);
}

export function isValidSummary(value: string): boolean {
  const bytes = utf8Encode(value).length;
  return bytes >= 1 && bytes <= 1024 && !hasControl(value, true);
}

export function isValidKeyword(value: string): boolean {
  const bytes = utf8Encode(value).length;
  if (bytes < 1 || bytes > 48) return false;
  if (value !== value.trim()) return false;
  return !hasControl(value, false);
}

export function isValidModel(value: string): boolean {
  const bytes = utf8Encode(value).length;
  return bytes >= 1 && bytes <= 128 && !hasControl(value, false);
}

export function parseSidecar(json: string): Sidecar {
  let obj: unknown;
  try {
    obj = JSON.parse(json);
  } catch {
    throw new Error("invalid sidecar: not a JSON object");
  }
  if (!obj || typeof obj !== "object" || Array.isArray(obj)) throw new Error("invalid sidecar: not a JSON object");
  const dict = obj as Record<string, unknown>;
  const keys = Object.keys(dict);
  if (keys.length !== SIDECAR_FIELDS.length || !SIDECAR_FIELDS.every((k) => keys.includes(k))) {
    throw new Error("invalid sidecar: fields");
  }
  const str = (key: string): string => {
    const value = dict[key];
    if (typeof value !== "string") throw new Error("invalid sidecar: bad " + key);
    return value;
  };
  const v = asSafeInt(dict.v);
  if (v !== 2) throw new Error("invalid sidecar: bad v");
  if (str("op") !== "meta") throw new Error("invalid sidecar: bad op");
  const id = str("id");
  if (!isValidNoteId(id)) throw new Error("invalid sidecar: bad id");
  const hash = str("content_hash");
  if (!isValidContentHash(hash)) throw new Error("invalid sidecar: bad content_hash");
  const summary = str("summary");
  if (!isValidSummary(summary)) throw new Error("invalid sidecar: bad summary");
  const rawKeywords = dict.keywords;
  if (!Array.isArray(rawKeywords)) throw new Error("invalid sidecar: bad keywords");
  const keywords: string[] = [];
  for (const item of rawKeywords) {
    if (typeof item !== "string" || !isValidKeyword(item)) throw new Error("invalid sidecar: bad keyword");
    keywords.push(item);
  }
  if (keywords.length > 12) throw new Error("invalid sidecar: too many keywords");
  if (new Set(keywords).size !== keywords.length) throw new Error("invalid sidecar: duplicate keywords");
  const model = str("model");
  if (!isValidModel(model)) throw new Error("invalid sidecar: bad model");
  const generatedAt = asSafeInt(dict.generated_at);
  if (generatedAt === null || generatedAt <= 0) throw new Error("invalid sidecar: bad generated_at");
  const device = str("device");
  if (charLength(device) < 1 || charLength(device) > 64) throw new Error("invalid sidecar: bad device");
  const opId = str("op_id");
  if (!isValidOpId(opId)) throw new Error("invalid sidecar: bad op_id");
  return { v: 2, op: "meta", id, content_hash: hash, summary, keywords, model, generated_at: generatedAt, device, op_id: opId };
}

function truncateUtf8(value: string, maxBytes: number): string {
  let out = "";
  let count = 0;
  for (const ch of value) {
    const n = utf8Encode(ch).length;
    if (count + n > maxBytes) break;
    out += ch;
    count += n;
  }
  return out;
}

function stripControls(value: string, keepNewlineTab: boolean): string {
  let out = "";
  for (const ch of value) {
    const code = ch.codePointAt(0)!;
    if (code === 0x7f) continue;
    if (code <= 0x1f) {
      if (keepNewlineTab && (code === 0x0a || code === 0x09)) {
        out += ch;
      } else if (code === 0x0d) {
        if (keepNewlineTab) out += "\n";
      }
      continue;
    }
    out += ch;
  }
  return out;
}

export function normalizeSummary(raw: string): string {
  const cleaned = stripControls(raw, true).trim();
  const truncated = truncateUtf8(cleaned, 1024);
  if (!isValidSummary(truncated)) throw new Error("invalid sidecar: summary is empty");
  return truncated;
}

export function normalizeKeywords(raw: string[]): string[] {
  const out: string[] = [];
  const seen = new Set<string>();
  for (const item of raw) {
    let key = stripControls(item, false).trim();
    if (isEmptyString(key)) continue;
    key = truncateUtf8(key, 48).trim();
    if (isEmptyString(key)) continue;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(key);
    if (out.length === 12) break;
  }
  return out;
}

function isEmptyString(value: string): boolean {
  return value.length === 0;
}

export function normalizeModel(raw: string): string {
  const cleaned = stripControls(raw, false).trim();
  const model = truncateUtf8(cleaned, 128);
  if (!isValidModel(model)) throw new Error("invalid sidecar: model is empty");
  return model;
}
