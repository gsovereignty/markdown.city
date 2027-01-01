import { parseNostrEvent, signEvent, signedEventJSON, verifyEvent } from "../event";
import { bytesToBase64 } from "../cryptoUtils";
import { bytesToHex, sha256Hex, utf8Encode } from "../hex";
import { RelayClient, type RelayTransport } from "../sync/relayClient";
import type { NostrEvent } from "../types";

// NIP-B7 / Blossom protocol helpers (docs/PUBLIC_DOCUMENTS_SPEC.md, BUD-01/02/03/11/13).
// Pure core: no UI imports, no IndexedDB, no identity storage. Signing uses the caller's key.

export const BLOSSOM_KIND_SERVER_LIST = 10063;
export const BLOSSOM_AUTH_KIND = 24242;
export const MAX_BLOB_BYTES = 20 * 1024 * 1024;
export const MAX_BLOSSOM_SERVERS = 16;
export const MAX_BLOSSOM_SOURCES = 8;
export const MAX_BLOSSOM_AUTH_SECONDS = 3600;
export const DEFAULT_BLOSSOM_AUTH_SECONDS = 300;
export const MAX_DESCRIPTOR_URL_BYTES = 2048;

export const ALLOWED_IMAGE_MIME_TYPES = [
  "image/png",
  "image/jpeg",
  "image/webp",
  "image/gif",
  "image/avif",
] as const;
export type AllowedImageMime = (typeof ALLOWED_IMAGE_MIME_TYPES)[number];

export const MIME_EXTENSION: Record<AllowedImageMime, string> = {
  "image/png": ".png",
  "image/jpeg": ".jpg",
  "image/webp": ".webp",
  "image/gif": ".gif",
  "image/avif": ".avif",
};

export type BlossomFailureCode =
  | "invalid-server"
  | "invalid-url"
  | "invalid-type"
  | "too-large"
  | "empty"
  | "unauthorized"
  | "payment-required"
  | "rate-limited"
  | "unsupported"
  | "hash-mismatch"
  | "network"
  | "http"
  | "invalid-response"
  | "not-configured";

export class BlossomError extends Error {
  readonly code: BlossomFailureCode;
  readonly status?: number;
  readonly reason?: string;

  constructor(code: BlossomFailureCode, message: string, options: { status?: number; reason?: string } = {}) {
    super(message);
    this.name = "BlossomError";
    this.code = code;
    this.status = options.status;
    this.reason = options.reason;
  }
}

export interface BlossomUrlOptions {
  /** Allows plaintext/loopback servers for local development and tests only. */
  allowLoopback?: boolean;
}

const HEX64 = /^[0-9a-f]{64}$/;
const HEX64_ANYWHERE = /[0-9a-fA-F]{64}/g;

function isLoopbackHost(host: string): boolean {
  const h = host.toLowerCase();
  return h === "localhost" || h === "127.0.0.1" || h === "[::1]" || h === "::1";
}

function isPublicClearnetHost(host: string): boolean {
  if (!host) return false;
  const h = host.toLowerCase();
  if (h.includes(":")) return false;
  if (h === "localhost" || h.endsWith(".local") || h.endsWith(".onion") || h.endsWith(".i2p") || h.endsWith(".localhost")) {
    return false;
  }
  if (h === "0.0.0.0" || h.startsWith("127.") || h.startsWith("10.") || h.startsWith("192.168.") || h.startsWith("169.254.")) {
    return false;
  }
  if (h.startsWith("172.")) {
    const parts = h.split(".");
    if (parts.length === 4) {
      const second = Number(parts[1]);
      if (Number.isInteger(second) && second >= 16 && second <= 31) return false;
    }
  }
  return true;
}

/** Validates and canonicalizes a Blossom server root URL (no path, query, fragment, or credentials). */
export function normalizeBlossomServerURL(raw: string, options: BlossomUrlOptions = {}): string | null {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed || /\s/.test(trimmed) || trimmed.length > 2048) return null;
  let url: URL;
  try {
    url = new URL(trimmed);
  } catch {
    return null;
  }
  if (url.username || url.password) return null;
  if (url.pathname !== "/" || url.search || url.hash) return null;
  const scheme = url.protocol.toLowerCase();
  const host = url.hostname.toLowerCase();
  if (!host) return null;
  if (scheme === "https:") {
    if (isPublicClearnetHost(host)) return url.origin.toLowerCase();
    if (options.allowLoopback && isLoopbackHost(host)) return url.origin.toLowerCase();
    return null;
  }
  if (scheme === "http:") {
    if (options.allowLoopback && isLoopbackHost(host)) return url.origin.toLowerCase();
    return null;
  }
  return null;
}

export function normalizeBlossomServerList(values: readonly string[], options: BlossomUrlOptions = {}): string[] {
  const out: string[] = [];
  for (const raw of values) {
    const normalized = normalizeBlossomServerURL(raw, options);
    if (!normalized || out.includes(normalized)) continue;
    out.push(normalized);
    if (out.length >= MAX_BLOSSOM_SERVERS) break;
  }
  return out;
}

export interface BlossomHashLocation {
  hash: string;
  ext: string;
}

/** BUD-03 hash discovery: the last 64-hex occurrence in the URL pathname. */
export function extractBlossomHash(raw: string): BlossomHashLocation | null {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  let url: URL;
  try {
    url = new URL(trimmed);
  } catch {
    return null;
  }
  const matches = [...url.pathname.matchAll(HEX64_ANYWHERE)];
  if (matches.length === 0) return null;
  const last = matches[matches.length - 1];
  const hash = last[0].toLowerCase();
  const end = (last.index ?? 0) + last[0].length;
  const remainder = url.pathname.slice(end);
  const ext = /^\.[a-z0-9]{1,8}$/i.test(remainder) ? remainder.toLowerCase() : "";
  return { hash, ext };
}

/** Validates an image URL received from untrusted document content for fetching/display. */
export function isAllowedBlossomMediaURL(raw: string, options: BlossomUrlOptions = {}): boolean {
  if (typeof raw !== "string") return false;
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > 4096) return false;
  let url: URL;
  try {
    url = new URL(trimmed);
  } catch {
    return false;
  }
  if (url.username || url.password) return false;
  const scheme = url.protocol.toLowerCase();
  const host = url.hostname.toLowerCase();
  if (scheme === "https:") {
    if (isPublicClearnetHost(host)) return true;
    return !!options.allowLoopback && isLoopbackHost(host);
  }
  if (scheme === "http:") return !!options.allowLoopback && isLoopbackHost(host);
  return false;
}

export function isAllowedImageMime(value: string): value is AllowedImageMime {
  return (ALLOWED_IMAGE_MIME_TYPES as readonly string[]).includes(value.toLowerCase());
}

export function normalizeImageMime(value: string | null | undefined): AllowedImageMime | null {
  if (!value) return null;
  const base = value.split(";")[0].trim().toLowerCase();
  return isAllowedImageMime(base) ? base : null;
}

/** Sniffs magic bytes for the allowlisted raster image types; SVG and other types return null. */
export function detectImageMime(bytes: Uint8Array): AllowedImageMime | null {
  if (!bytes || bytes.length < 4) return null;
  if (
    bytes.length >= 8 &&
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47 &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a
  ) {
    return "image/png";
  }
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "image/jpeg";
  if (bytes.length >= 6) {
    const head = String.fromCharCode(bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5]);
    if (head === "GIF87a" || head === "GIF89a") return "image/gif";
  }
  if (bytes.length >= 12) {
    const riff = String.fromCharCode(bytes[0], bytes[1], bytes[2], bytes[3]);
    const webp = String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]);
    if (riff === "RIFF" && webp === "WEBP") return "image/webp";
    const ftyp = String.fromCharCode(bytes[4], bytes[5], bytes[6], bytes[7]);
    if (ftyp === "ftyp") {
      const brand = String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]);
      if (brand === "avif" || brand === "avis") return "image/avif";
    }
  }
  return null;
}

export function validateImageUpload(bytes: Uint8Array, declaredMime: string): AllowedImageMime {
  if (!bytes || bytes.length === 0) throw new BlossomError("empty", "The image file is empty.");
  if (bytes.length > MAX_BLOB_BYTES) throw new BlossomError("too-large", "The image is larger than the 20 MiB limit.");
  const declared = normalizeImageMime(declaredMime);
  if (!declared) throw new BlossomError("invalid-type", "Unsupported image type. Use PNG, JPEG, WebP, GIF, or AVIF.");
  const detected = detectImageMime(bytes);
  if (!detected) throw new BlossomError("invalid-type", "The file content is not a supported image (PNG, JPEG, WebP, GIF, or AVIF).");
  if (detected !== declared) throw new BlossomError("invalid-type", "The file content does not match its declared image type.");
  return detected;
}

function readTag(event: NostrEvent, name: string): string | null {
  for (const tag of event.tags) {
    if (!Array.isArray(tag) || tag[0] !== name) continue;
    return typeof tag[1] === "string" ? tag[1] : null;
  }
  return null;
}

function serverListTags(servers: readonly string[]): string[][] {
  return servers.map((server) => ["server", server]);
}

export function makeSignedServerListEvent(
  servers: readonly string[],
  identityPriv: Uint8Array,
  identityPubHex: string,
  createdAt: number,
  options: BlossomUrlOptions = {},
): NostrEvent {
  const normalized = normalizeBlossomServerList(servers, options);
  if (normalized.length === 0) throw new BlossomError("empty", "Add at least one valid Blossom server URL.");
  if (normalized.length !== servers.length) {
    // Reject rather than silently drop entries the user configured.
    const validCount = servers.filter((s) => normalizeBlossomServerURL(s, options) !== null).length;
    if (validCount !== servers.length) throw new BlossomError("invalid-server", "One or more Blossom server URLs are invalid.");
  }
  if (!Number.isSafeInteger(createdAt) || createdAt < 0) throw new BlossomError("invalid-server", "Invalid server list timestamp.");
  return signEvent(
    { kind: BLOSSOM_KIND_SERVER_LIST, pubkey: identityPubHex, created_at: createdAt, tags: serverListTags(normalized), content: "" },
    identityPriv,
    identityPubHex,
  );
}

/** Parses a BUD-03 kind-10063 server list in priority order. Callers still verify event author. */
export function parseServerListEvent(event: NostrEvent, options: BlossomUrlOptions = {}): string[] | null {
  if (!event || event.kind !== BLOSSOM_KIND_SERVER_LIST || !verifyEvent(event)) return null;
  if (event.pubkey.length !== 64) return null;
  const out: string[] = [];
  for (const tag of event.tags) {
    if (!Array.isArray(tag) || tag[0] !== "server" || typeof tag[1] !== "string") continue;
    const normalized = normalizeBlossomServerURL(tag[1], options);
    if (!normalized || out.includes(normalized)) continue;
    out.push(normalized);
    if (out.length >= MAX_BLOSSOM_SERVERS) break;
  }
  return out;
}

export interface BlossomAuthOptions extends BlossomUrlOptions {
  sha256?: string;
  server?: string;
  action?: string;
  nowSec?: number;
  expirationSec?: number;
}

function base64Url(bytes: Uint8Array): string {
  return bytesToBase64(bytes).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

export function makeBlossomAuthEvent(identityPriv: Uint8Array, options: BlossomAuthOptions = {}): NostrEvent {
  const nowSec = Math.max(0, Math.trunc(options.nowSec ?? Math.floor(Date.now() / 1000)));
  const requested = Math.trunc(options.expirationSec ?? DEFAULT_BLOSSOM_AUTH_SECONDS);
  const lifespan = Math.min(Math.max(requested, 1), MAX_BLOSSOM_AUTH_SECONDS);
  const action = (options.action ?? "upload").trim() || "upload";
  const tags: string[][] = [
    ["t", action],
    ["expiration", String(nowSec + lifespan)],
  ];
  if (options.sha256) {
    const sha = options.sha256.toLowerCase();
    if (!HEX64.test(sha)) throw new BlossomError("invalid-url", "Invalid blob hash for Blossom authorization.");
    tags.push(["x", sha]);
  }
  if (options.server) {
    const normalized = normalizeBlossomServerURL(options.server, options);
    if (!normalized) throw new BlossomError("invalid-server", "Invalid Blossom server URL.");
    tags.push(["server", new URL(normalized).host.toLowerCase()]);
  }
  const content = options.sha256 ? action.charAt(0).toUpperCase() + action.slice(1) + " " + options.sha256.toLowerCase() : action.charAt(0).toUpperCase() + action.slice(1);
  return signEvent({ kind: BLOSSOM_AUTH_KIND, pubkey: "", created_at: nowSec, tags, content }, identityPriv);
}

export function makeBlossomAuthHeader(identityPriv: Uint8Array, options: BlossomAuthOptions = {}): string {
  const event = makeBlossomAuthEvent(identityPriv, options);
  return "Nostr " + base64Url(utf8Encode(signedEventJSON(event)));
}

export interface BlobDescriptor {
  url: string;
  sha256: string;
  size: number;
  type: AllowedImageMime;
  uploaded: number;
}

export interface BlobDescriptorOptions extends BlossomUrlOptions {}

export function parseBlobDescriptor(input: unknown, options: BlobDescriptorOptions = {}): BlobDescriptor | null {
  if (!input || typeof input !== "object" || Array.isArray(input)) return null;
  const d = input as Record<string, unknown>;
  if (typeof d.url !== "string" || d.url.length === 0 || d.url.length > MAX_DESCRIPTOR_URL_BYTES) return null;
  if (!isAllowedBlossomMediaURL(d.url, options)) return null;
  if (typeof d.sha256 !== "string" || !HEX64.test(d.sha256)) return null;
  if (typeof d.size !== "number" || !Number.isSafeInteger(d.size) || d.size < 0 || d.size > MAX_BLOB_BYTES) return null;
  if (typeof d.type !== "string") return null;
  const mime = normalizeImageMime(d.type);
  if (!mime) return null;
  if (typeof d.uploaded !== "number" || !Number.isSafeInteger(d.uploaded) || d.uploaded < 0) return null;
  return { url: d.url, sha256: d.sha256, size: d.size, type: mime, uploaded: d.uploaded };
}

function statusErrorCode(status: number): BlossomFailureCode {
  if (status === 401 || status === 403) return "unauthorized";
  if (status === 402) return "payment-required";
  if (status === 413) return "too-large";
  if (status === 415) return "unsupported";
  if (status === 429) return "rate-limited";
  return "http";
}

async function responseReason(response: Response): Promise<string> {
  const header = response.headers.get("x-reason");
  if (header && header.trim()) return header.trim().slice(0, 200);
  try {
    const text = (await response.text()).trim();
    if (text) return text.slice(0, 200);
  } catch {
    /* unreadable body */
  }
  return "";
}

function serverError(response: Response, reason: string, action: string): BlossomError {
  const code = statusErrorCode(response.status);
  const detail = reason ? ": " + reason : "";
  return new BlossomError(code, "Blossom " + action + " failed (" + response.status + ")" + detail, {
    status: response.status,
    reason,
  });
}

function resolveFetch(fetchFn?: typeof fetch): typeof fetch {
  if (fetchFn) return fetchFn;
  return globalThis.fetch.bind(globalThis);
}

function parseJsonDescriptor(text: string, options: BlobDescriptorOptions): BlobDescriptor | null {
  try {
    return parseBlobDescriptor(JSON.parse(text), options);
  } catch {
    return null;
  }
}

export interface BlossomRequestOptions extends BlossomUrlOptions {
  fetchFn?: typeof fetch;
  nowSec?: number;
  expirationSec?: number;
  timeoutMs?: number;
}

async function fetchWithTimeout(fetchFn: typeof fetch, url: string, init: RequestInit, timeoutMs: number): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetchFn(url, { ...init, signal: controller.signal });
  } catch (err) {
    if (err instanceof BlossomError) throw err;
    const message = err instanceof Error ? err.message : String(err);
    throw new BlossomError("network", "Could not reach the Blossom server: " + message);
  } finally {
    clearTimeout(timer);
  }
}

function authForUpload(
  identityPriv: Uint8Array,
  sha256: string,
  server: string,
  options: BlossomRequestOptions,
  action: string,
): string {
  return makeBlossomAuthHeader(identityPriv, {
    sha256,
    server,
    action,
    nowSec: options.nowSec,
    expirationSec: options.expirationSec,
    allowLoopback: options.allowLoopback,
  });
}

function allowedMethodsFromResponse(response: Response): Set<string> | null {
  const raw = response.headers.get("allow") ?? response.headers.get("access-control-allow-methods");
  if (!raw) return null;
  const tokens = raw
    .split(",")
    .map((token) => token.trim().toUpperCase())
    .filter((token) => /^[A-Z]+$/.test(token));
  return tokens.length > 0 ? new Set(tokens) : null;
}

/** BUD-01/13: discovers supported methods with an unauthenticated OPTIONS /<sha256> probe. */
async function discoverAllowedMethods(
  fetchFn: typeof fetch,
  server: string,
  sha256: string,
  timeoutMs: number,
): Promise<Set<string> | null> {
  try {
    const response = await fetchWithTimeout(
      fetchFn,
      server + "/" + sha256,
      {
        method: "OPTIONS",
        credentials: "omit",
        referrerPolicy: "no-referrer",
        cache: "no-store",
      },
      Math.min(timeoutMs, 5000),
    );
    return allowedMethodsFromResponse(response);
  } catch {
    return null;
  }
}

async function uploadValidatedImage(
  server: string,
  bytes: Uint8Array,
  declaredMime: string,
  identityPriv: Uint8Array,
  options: BlossomRequestOptions,
  fetchFn: typeof fetch,
  timeoutMs: number,
  methods: Set<string> | null,
): Promise<BlobDescriptor> {
  const mime = validateImageUpload(bytes, declaredMime);
  const sha256 = sha256Hex(bytes);
  const ext = MIME_EXTENSION[mime];
  const auth = authForUpload(identityPriv, sha256, server, options, "upload");

  const attempt = async (url: string): Promise<Response> => {
    return fetchWithTimeout(
      fetchFn,
      url,
      {
        method: "PUT",
        headers: { Authorization: auth, "Content-Type": mime },
        body: bytes as unknown as BodyInit,
        credentials: "omit",
        referrerPolicy: "no-referrer",
        cache: "no-store",
      },
      timeoutMs,
    );
  };

  const canUsePath = methods === null || methods.has("PUT");
  let response: Response;
  if (canUsePath) {
    response = await attempt(server + "/" + sha256);
    if (response.status === 404 || response.status === 405 || response.status === 501) {
      response = await attempt(server + "/upload");
    }
  } else {
    response = await attempt(server + "/upload");
  }
  if (!response.ok) {
    throw serverError(response, await responseReason(response), "upload");
  }
  const text = (await response.text()).trim();
  let descriptor: BlobDescriptor | null = null;
  if (text) {
    descriptor = parseJsonDescriptor(text, options);
    if (!descriptor) throw new BlossomError("invalid-response", "The Blossom server returned an invalid blob descriptor.");
  } else {
    const uploaded = Math.max(1, Math.trunc(options.nowSec ?? Math.floor(Date.now() / 1000)));
    descriptor = { url: server + "/" + sha256 + ext, sha256, size: bytes.length, type: mime, uploaded };
  }
  if (descriptor.sha256 !== sha256) throw new BlossomError("hash-mismatch", "The Blossom server returned a different blob hash.");
  if (descriptor.size !== bytes.length) throw new BlossomError("invalid-response", "The Blossom server returned an unexpected blob size.");
  return descriptor;
}

/** Uploads validated image bytes using OPTIONS capability discovery, BUD-13 PUT /<sha256>, then legacy BUD-02 PUT /upload. */
export async function uploadImageToServer(
  serverRaw: string,
  bytes: Uint8Array,
  declaredMime: string,
  identityPriv: Uint8Array,
  options: BlossomRequestOptions = {},
): Promise<BlobDescriptor> {
  const server = normalizeBlossomServerURL(serverRaw, options);
  if (!server) throw new BlossomError("invalid-server", "That Blossom server URL isn't valid.");
  validateImageUpload(bytes, declaredMime);
  const fetchFn = resolveFetch(options.fetchFn);
  const timeoutMs = options.timeoutMs ?? 30000;
  const methods = await discoverAllowedMethods(fetchFn, server, sha256Hex(bytes), timeoutMs);
  return uploadValidatedImage(server, bytes, declaredMime, identityPriv, options, fetchFn, timeoutMs, methods);
}

export interface BlobFetchResult {
  bytes: Uint8Array;
  mime: AllowedImageMime;
  url: string;
}

async function readResponseBytes(response: Response, maxBytes: number): Promise<Uint8Array> {
  const declaredLength = response.headers.get("content-length");
  if (declaredLength !== null) {
    const parsed = Number(declaredLength);
    if (Number.isFinite(parsed) && parsed > maxBytes) {
      throw new BlossomError("too-large", "The image is larger than the 20 MiB limit.");
    }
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
          /* ignore cancel failure */
        }
        throw new BlossomError("too-large", "The image is larger than the 20 MiB limit.");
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
  if (buffer.length > maxBytes) throw new BlossomError("too-large", "The image is larger than the 20 MiB limit.");
  return buffer;
}

/** Fetches image bytes over HTTPS (loopback HTTP only in tests), verifies MIME magic and SHA-256. */
export async function fetchVerifiedBlob(
  url: string,
  expectedSha256: string,
  options: BlossomRequestOptions = {},
): Promise<BlobFetchResult> {
  const trimmed = url.trim();
  if (!isAllowedBlossomMediaURL(trimmed, options)) {
    throw new BlossomError("invalid-url", "The image address isn't a secure Blossom URL.");
  }
  const expected = expectedSha256.toLowerCase();
  if (!HEX64.test(expected)) throw new BlossomError("invalid-url", "Invalid expected blob hash.");
  const fetchFn = resolveFetch(options.fetchFn);
  const timeoutMs = options.timeoutMs ?? 30000;
  const response = await fetchWithTimeout(
    fetchFn,
    trimmed,
    {
      method: "GET",
      headers: { Accept: ALLOWED_IMAGE_MIME_TYPES.join(", ") },
      credentials: "omit",
      referrerPolicy: "no-referrer",
      cache: "no-store",
    },
    timeoutMs,
  );
  if (!response.ok) throw serverError(response, await responseReason(response), "download");
  const declared = response.headers.get("content-type");
  const declaredMime = declared ? normalizeImageMime(declared) : null;
  if (declared && declared.trim() && !declaredMime) {
    throw new BlossomError("invalid-type", "The image response has an unsupported content type.");
  }
  const bytes = await readResponseBytes(response, MAX_BLOB_BYTES);
  if (bytes.length === 0) throw new BlossomError("empty", "The image response was empty.");
  const detected = detectImageMime(bytes);
  if (!detected) throw new BlossomError("invalid-type", "The downloaded file is not a supported image.");
  if (declaredMime && declaredMime !== detected) {
    throw new BlossomError("invalid-type", "The image content does not match its declared type.");
  }
  const actual = sha256Hex(bytes);
  if (actual !== expected) throw new BlossomError("hash-mismatch", "The downloaded image failed its SHA-256 integrity check.");
  return { bytes, mime: detected, url: trimmed };
}

/**
 * Mirrors a blob to a Blossom server: BUD-13 POST /<sha256> with source references, then
 * verified fetch + PUT fallback.
 */
export async function mirrorBlobToServer(
  serverRaw: string,
  sha256: string,
  sources: readonly string[],
  identityPriv: Uint8Array,
  options: BlossomRequestOptions = {},
): Promise<BlobDescriptor> {
  const server = normalizeBlossomServerURL(serverRaw, options);
  if (!server) throw new BlossomError("invalid-server", "That Blossom server URL isn't valid.");
  const expected = sha256.toLowerCase();
  if (!HEX64.test(expected)) throw new BlossomError("invalid-url", "Invalid blob hash for mirroring.");
  const fetchFn = resolveFetch(options.fetchFn);
  const timeoutMs = options.timeoutMs ?? 30000;
  const auth = authForUpload(identityPriv, expected, server, options, "upload");
  const validSources: string[] = [];
  for (const source of sources) {
    const trimmed = source.trim();
    if (!trimmed || !isAllowedBlossomMediaURL(trimmed, options)) continue;
    if (validSources.includes(trimmed)) continue;
    validSources.push(trimmed);
    if (validSources.length >= MAX_BLOSSOM_SOURCES) break;
  }
  const methods = await discoverAllowedMethods(fetchFn, server, expected, timeoutMs);
  const canPostMirror = methods === null || methods.has("POST");
  let lastError: BlossomError | null = null;
  if (validSources.length > 0 && canPostMirror) {
    try {
      const response = await fetchWithTimeout(
        fetchFn,
        server + "/" + expected,
        {
          method: "POST",
          headers: { Authorization: auth, "Content-Type": "text/plain" },
          body: validSources.join("\n") + "\n",
          credentials: "omit",
          referrerPolicy: "no-referrer",
          cache: "no-store",
        },
        timeoutMs,
      );
      if (response.ok) {
        const text = (await response.text()).trim();
        if (text) {
          const descriptor = parseJsonDescriptor(text, options);
          if (descriptor && descriptor.sha256 === expected) return descriptor;
          throw new BlossomError("invalid-response", "The Blossom server returned an invalid mirror descriptor.");
        }
        const uploaded = Math.max(1, Math.trunc(options.nowSec ?? Math.floor(Date.now() / 1000)));
        return { url: server + "/" + expected, sha256: expected, size: 0, type: "image/png", uploaded };
      }
      const reason = await responseReason(response);
      lastError = serverError(response, reason, "mirror");
    } catch (err) {
      if (err instanceof BlossomError) lastError = err;
      else lastError = new BlossomError("network", "Could not reach the Blossom server.");
    }
  }
  for (const source of validSources) {
    try {
      const blob = await fetchVerifiedBlob(source, expected, options);
      return await uploadValidatedImage(server, blob.bytes, blob.mime, identityPriv, options, fetchFn, timeoutMs, methods);
    } catch (err) {
      if (err instanceof BlossomError) lastError = err;
    }
  }
  throw lastError ?? new BlossomError("network", "Mirroring requires at least one valid source URL.");
}

export interface BlossomServerListFetchOptions extends BlossomUrlOptions {
  limit?: number;
}

/** Fetches the newest valid kind-10063 server list for one author from the given relays. */
export async function fetchAuthorBlossomServers(
  transport: RelayTransport,
  relays: readonly string[],
  pubkeyHex: string,
  options: BlossomServerListFetchOptions = {},
): Promise<string[]> {
  if (!HEX64.test(pubkeyHex) || relays.length === 0) return [];
  const filter = JSON.stringify({ kinds: [BLOSSOM_KIND_SERVER_LIST], authors: [pubkeyHex], limit: options.limit ?? 5 });
  const settled = await Promise.allSettled(
    relays.map(async (relayUrl) => {
      const raw = await transport.fetch(filter, relayUrl);
      const events: NostrEvent[] = [];
      for (const text of raw) {
        const event = parseNostrEvent(text);
        if (!event) continue;
        if (event.kind !== BLOSSOM_KIND_SERVER_LIST) continue;
        if (event.pubkey !== pubkeyHex) continue;
        if (!verifyEvent(event)) continue;
        events.push(event);
      }
      return events;
    }),
  );
  let best: NostrEvent | null = null;
  for (const result of settled) {
    if (result.status !== "fulfilled") continue;
    for (const event of result.value) {
      if (!best) {
        best = event;
        continue;
      }
      if (event.created_at > best.created_at) best = event;
      else if (event.created_at === best.created_at && (event.id ?? "") < (best.id ?? "")) best = event;
    }
  }
  if (!best) return [];
  return parseServerListEvent(best, options) ?? [];
}

/** Lazy reader discovery: queries relays for the author's latest kind-10063 list. */
export async function discoverAuthorBlossomServers(
  pubkeyHex: string,
  relays: readonly string[],
  options: BlossomUrlOptions = {},
): Promise<string[]> {
  if (relays.length === 0) return [];
  const client = new RelayClient({ connectMs: 6000, ackMs: 6000, fetchMs: 8000 });
  return fetchAuthorBlossomServers(client, relays, pubkeyHex, { allowLoopback: options.allowLoopback });
}

export interface BlossomImageReference {
  hash: string;
  ext: string;
  sources: string[];
}

export interface ExtractedImageReferences {
  blossom: BlossomImageReference[];
  nonBlossom: string[];
}

const MAX_SCANNED_IMAGES = 32;
const MD_IMAGE = /!\[[^\]]*\]\(\s*<?([^)\s>]+)>?(?:\s+(?:"[^"]*"|'[^']*'|\([^)]*\)))?\s*\)/g;

/** Extracts bounded Markdown image URLs and separates hash-addressed Blossom images from others. */
export function extractImageReferences(body: string, extraUrls: readonly string[] = []): ExtractedImageReferences {
  const urls: string[] = [];
  const push = (raw: string) => {
    const trimmed = raw.trim();
    if (!trimmed || urls.includes(trimmed)) return;
    if (urls.length >= MAX_SCANNED_IMAGES) return;
    urls.push(trimmed);
  };
  if (typeof body === "string") {
    let match: RegExpExecArray | null;
    MD_IMAGE.lastIndex = 0;
    while ((match = MD_IMAGE.exec(body)) !== null) {
      push(match[1]);
      if (urls.length >= MAX_SCANNED_IMAGES) break;
    }
  }
  for (const extra of extraUrls) push(extra);
  const byHash = new Map<string, BlossomImageReference>();
  const blossom: BlossomImageReference[] = [];
  const nonBlossom: string[] = [];
  for (const url of urls) {
    const loc = extractBlossomHash(url);
    if (loc && isAllowedBlossomMediaURL(url, { allowLoopback: true })) {
      const existing = byHash.get(loc.hash);
      if (existing) {
        if (!existing.sources.includes(url)) existing.sources.push(url);
        if (!existing.ext && loc.ext) existing.ext = loc.ext;
      } else {
        const entry: BlossomImageReference = { hash: loc.hash, ext: loc.ext, sources: [url] };
        byHash.set(loc.hash, entry);
        blossom.push(entry);
      }
    } else {
      nonBlossom.push(url);
    }
  }
  return { blossom, nonBlossom };
}

export function isBlossomConfigured(servers: readonly string[], options: BlossomUrlOptions = {}): boolean {
  return normalizeBlossomServerList(servers, options).length > 0;
}
