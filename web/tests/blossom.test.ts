import { describe, expect, it } from "vitest";
import { bytesToHex, hexToBytes, sha256Hex, utf8Encode } from "../src/core/hex";
import { parseNostrEvent, verifyEvent, signedEventJSON } from "../src/core/event";
import type { RelayTransport } from "../src/core/sync/relayClient";
import type { NostrEvent } from "../src/core/types";
import {
  ALLOWED_IMAGE_MIME_TYPES,
  BLOSSOM_AUTH_KIND,
  BLOSSOM_KIND_SERVER_LIST,
  BlossomError,
  detectImageMime,
  extractBlossomHash,
  extractImageReferences,
  fetchAuthorBlossomServers,
  fetchVerifiedBlob,
  isAllowedBlossomMediaURL,
  isBlossomConfigured,
  makeBlossomAuthEvent,
  makeBlossomAuthHeader,
  makeSignedServerListEvent,
  mirrorBlobToServer,
  normalizeBlossomServerList,
  normalizeBlossomServerURL,
  parseBlobDescriptor,
  parseServerListEvent,
  uploadImageToServer,
  validateImageUpload,
  MAX_BLOB_BYTES,
  type BlobDescriptor,
} from "../src/core/public/blossom";

const PRIV = hexToBytes("22".repeat(32))!;
const PUB = "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27";
const VECTOR_LIST_ID = "88b953a99ad60ca34431701051c6959925caf4214d5bd8138501cad6f7374ae0";
const VECTOR_LIST_SIG =
  "8482e85f7b093e677333e38ed53f616e0e7d039fc686be4b37abc418dc85df71c564a1b5679dfa451f3cbf5a2d3130d18c4cf19118962a556004eafbe2f3ce4f";
const VECTOR_AUTH_ID = "b3b080a3113993e254ae2de836d81c9ec7613da1c6c0a9088bacae62a8208f23";
const VECTOR_AUTH_SIG =
  "f373b3bfeb29a048c5822388e49d9bd539e47a9e514ad79bb00f1451b94816c8412839a169c1e32f1a73eb0883c4a03573ebd8bfab0d2ee30588dc5fda002f6b";

const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 1]);
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 1]);
const GIF = new Uint8Array(utf8Encode("GIF89a1234"));
const WEBP = new Uint8Array([...utf8Encode("RIFF"), 0, 0, 0, 0, ...utf8Encode("WEBP")]);
const AVIF = new Uint8Array([0, 0, 0, 24, ...utf8Encode("ftyp"), ...utf8Encode("avif")]);
const SVG = new Uint8Array(utf8Encode('<svg xmlns="http://www.w3.org/2000/svg"></svg>'));

function hexOf(bytes: Uint8Array): string {
  return bytesToHex(bytes);
}

class FakeTransport implements RelayTransport {
  events = new Map<string, NostrEvent[]>();
  calls: Array<{ relay: string; filter: any }> = [];
  failing = new Set<string>();

  async publish(): Promise<string> {
    throw new Error("not used");
  }

  async fetch(filterJson: string, relayUrl: string): Promise<string[]> {
    this.calls.push({ relay: relayUrl, filter: JSON.parse(filterJson) });
    if (this.failing.has(relayUrl)) throw new Error("relay down");
    return (this.events.get(relayUrl) ?? []).map((event) => signedEventJSON(event));
  }
}

interface FetchCall {
  url: string;
  init: RequestInit | undefined;
}

function fakeFetch(handler: (url: string, init?: RequestInit) => Response | Promise<Response>) {
  const calls: FetchCall[] = [];
  const fn = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
    calls.push({ url, init });
    return handler(url, init);
  }) as typeof fetch;
  return { fn, calls };
}

function descriptorFor(server: string, bytes: Uint8Array, mime: string): BlobDescriptor {
  const sha = sha256Hex(bytes);
  const ext = mime === "image/png" ? ".png" : mime === "image/jpeg" ? ".jpg" : mime === "image/webp" ? ".webp" : mime === "image/gif" ? ".gif" : ".avif";
  return { url: server + "/" + sha + ext, sha256: sha, size: bytes.length, type: mime as BlobDescriptor["type"], uploaded: 1766700000 };
}

describe("Blossom URL validation and hash extraction", () => {
  it("normalizes public HTTPS origins and only allows loopback HTTP when opted in", () => {
    expect(normalizeBlossomServerURL("https://Blossom.Band/")).toBe("https://blossom.band");
    expect(normalizeBlossomServerURL("https://blossom.band:443")).toBe("https://blossom.band");
    expect(normalizeBlossomServerURL("http://blossom.band")).toBeNull();
    expect(normalizeBlossomServerURL("http://127.0.0.1:8080")).toBeNull();
    expect(normalizeBlossomServerURL("http://127.0.0.1:8080", { allowLoopback: true })).toBe("http://127.0.0.1:8080");
    expect(normalizeBlossomServerURL("https://localhost:8443", { allowLoopback: true })).toBe("https://localhost:8443");
    expect(normalizeBlossomServerURL("https://user:pass@blossom.band")).toBeNull();
    expect(normalizeBlossomServerURL("https://blossom.band/path")).toBeNull();
    expect(normalizeBlossomServerURL("https://blossom.band?x=1")).toBeNull();
    expect(normalizeBlossomServerURL("https://blossom.band#frag")).toBeNull();
    expect(normalizeBlossomServerURL("https://192.168.1.2")).toBeNull();
    expect(normalizeBlossomServerURL("https://10.0.0.1")).toBeNull();
    expect(normalizeBlossomServerURL("https://169.254.169.254")).toBeNull();
    expect(normalizeBlossomServerURL("ws://blossom.band")).toBeNull();
  });

  it("dedupes, preserves order, and caps server lists", () => {
    const list = normalizeBlossomServerList([
      "https://b.example",
      "https://A.example/",
      "https://b.example",
      ...Array.from({ length: 20 }, (_, i) => "https://s" + i + ".example"),
    ]);
    expect(list[0]).toBe("https://b.example");
    expect(list[1]).toBe("https://a.example");
    expect(list).toHaveLength(16);
  });

  it("extracts the last 64-hex occurrence in the URL pathname with an optional extension", () => {
    const hash = "0123456789abcdef".repeat(4);
    expect(extractBlossomHash("https://cdn.example/" + hash + ".png")).toEqual({ hash, ext: ".png" });
    expect(extractBlossomHash("https://cdn.example/nested/" + hash + "?x=1#frag")).toEqual({ hash, ext: "" });
    expect(extractBlossomHash("https://cdn.example/aaaa/" + hash.toUpperCase() + ".WEBP")).toEqual({ hash, ext: ".webp" });
    expect(extractBlossomHash("https://cdn.example/" + hash + ".png/extra")).toEqual({ hash, ext: "" });
    expect(extractBlossomHash("https://cdn.example/notahash.png")).toBeNull();
    expect(extractBlossomHash("not a url")).toBeNull();
    expect(extractBlossomHash("https://cdn.example/?hash=" + hash)).toBeNull();
  });

  it("validates allowed media URLs for reader and upload paths", () => {
    const hash = "ab".repeat(32);
    expect(isAllowedBlossomMediaURL("https://cdn.example/" + hash + ".png")).toBe(true);
    expect(isAllowedBlossomMediaURL("http://cdn.example/" + hash + ".png")).toBe(false);
    expect(isAllowedBlossomMediaURL("http://127.0.0.1:9000/" + hash + ".png")).toBe(false);
    expect(isAllowedBlossomMediaURL("http://127.0.0.1:9000/" + hash + ".png", { allowLoopback: true })).toBe(true);
    expect(isAllowedBlossomMediaURL("https://user:pass@cdn.example/" + hash + ".png")).toBe(false);
    expect(isAllowedBlossomMediaURL("https://localhost/" + hash + ".png")).toBe(false);
  });
});

describe("Blossom MIME allowlist and upload validation", () => {
  it("detects allowlisted raster magic and rejects SVG and non-images", () => {
    expect(detectImageMime(PNG)).toBe("image/png");
    expect(detectImageMime(JPEG)).toBe("image/jpeg");
    expect(detectImageMime(GIF)).toBe("image/gif");
    expect(detectImageMime(WEBP)).toBe("image/webp");
    expect(detectImageMime(AVIF)).toBe("image/avif");
    expect(detectImageMime(SVG)).toBeNull();
    expect(detectImageMime(new Uint8Array([1, 2, 3, 4]))).toBeNull();
    expect(ALLOWED_IMAGE_MIME_TYPES).toEqual(["image/png", "image/jpeg", "image/webp", "image/gif", "image/avif"]);
  });

  it("validates declared MIME against content and enforces size limits", () => {
    expect(validateImageUpload(PNG, "image/png")).toBe("image/png");
    expect(validateImageUpload(PNG, "image/png; charset=binary")).toBe("image/png");
    expect(() => validateImageUpload(PNG, "image/jpeg")).toThrow(BlossomError);
    expect(() => validateImageUpload(SVG, "image/svg+xml")).toThrow(BlossomError);
    expect(() => validateImageUpload(SVG, "image/png")).toThrow(BlossomError);
    expect(() => validateImageUpload(new Uint8Array(0), "image/png")).toThrow(BlossomError);
    expect(() => validateImageUpload(new Uint8Array(MAX_BLOB_BYTES + 1), "image/png")).toThrow(BlossomError);
    try {
      validateImageUpload(PNG, "image/jpeg");
      throw new Error("expected");
    } catch (err) {
      expect((err as BlossomError).code).toBe("invalid-type");
    }
  });
});

describe("kind 10063 server list events", () => {
  it("matches the deterministic cross-platform vector", () => {
    const event = makeSignedServerListEvent(
      ["https://blossom.band", "https://cdn.nostrcheck.me"],
      PRIV,
      PUB,
      1766700100,
      { allowLoopback: true },
    );
    expect(event.kind).toBe(BLOSSOM_KIND_SERVER_LIST);
    expect(event.pubkey).toBe(PUB);
    expect(event.tags).toEqual([
      ["server", "https://blossom.band"],
      ["server", "https://cdn.nostrcheck.me"],
    ]);
    expect(event.content).toBe("");
    expect(event.id).toBe(VECTOR_LIST_ID);
    expect(event.sig).toBe(VECTOR_LIST_SIG);
    expect(verifyEvent(event)).toBe(true);
    expect(parseServerListEvent(event)).toEqual(["https://blossom.band", "https://cdn.nostrcheck.me"]);
  });

  it("parses in priority order, dedupes, skips invalid URLs, and rejects tampered events", () => {
    const event = makeSignedServerListEvent(
      ["https://b.example", "https://a.example", "https://b.example"],
      PRIV,
      PUB,
      100,
      { allowLoopback: true },
    );
    expect(parseServerListEvent(event)).toEqual(["https://b.example", "https://a.example"]);
    const tampered = { ...event, content: "changed" };
    expect(parseServerListEvent(tampered)).toBeNull();
    const wrongKind = makeSignedServerListEvent(["https://b.example"], PRIV, PUB, 100, { allowLoopback: true });
    expect(parseServerListEvent({ ...wrongKind, kind: 1 })).toBeNull();
  });

  it("rejects empty or invalid server lists and invalid timestamps", () => {
    expect(() => makeSignedServerListEvent([], PRIV, PUB, 100)).toThrow(BlossomError);
    expect(() => makeSignedServerListEvent(["http://blossom.band"], PRIV, PUB, 100)).toThrow(BlossomError);
    expect(() => makeSignedServerListEvent(["https://blossom.band"], PRIV, PUB, -1)).toThrow(BlossomError);
  });
});

describe("BUD-11 kind 24242 authorization", () => {
  it("matches the deterministic cross-platform vector and auth header encoding", () => {
    const options = {
      sha256: "ab".repeat(32),
      server: "https://blossom.band",
      action: "upload",
      nowSec: 1766700000,
      expirationSec: 300,
      allowLoopback: true,
    };
    const event = makeBlossomAuthEvent(PRIV, options);
    expect(event.kind).toBe(BLOSSOM_AUTH_KIND);
    expect(event.created_at).toBe(1766700000);
    expect(event.tags).toEqual([
      ["t", "upload"],
      ["expiration", "1766700300"],
      ["x", "ab".repeat(32)],
      ["server", "blossom.band"],
    ]);
    expect(event.content).toBe("Upload " + "ab".repeat(32));
    expect(event.id).toBe(VECTOR_AUTH_ID);
    expect(event.sig).toBe(VECTOR_AUTH_SIG);
    expect(verifyEvent(event)).toBe(true);
    const header = makeBlossomAuthHeader(PRIV, options);
    expect(header.startsWith("Nostr ")).toBe(true);
    const encoded = header.slice("Nostr ".length);
    expect(encoded).not.toMatch(/[+/=]/);
    const pad = "=".repeat((4 - (encoded.length % 4)) % 4);
    const decoded = new TextDecoder().decode(Buffer.from(encoded.replace(/-/g, "+").replace(/_/g, "/") + pad, "base64"));
    expect(JSON.parse(decoded)).toEqual(event);
  });

  it("clamps expiration, supports action-only auth, and rejects invalid hashes", () => {
    const long = makeBlossomAuthEvent(PRIV, { nowSec: 1000, expirationSec: 999999 });
    expect(long.tags).toContainEqual(["expiration", "4600"]);
    const short = makeBlossomAuthEvent(PRIV, { nowSec: 1000, expirationSec: 0 });
    expect(short.tags).toContainEqual(["expiration", "1001"]);
    const plain = makeBlossomAuthEvent(PRIV, { nowSec: 10 });
    expect(plain.tags).toEqual([
      ["t", "upload"],
      ["expiration", "310"],
    ]);
    expect(plain.content).toBe("Upload");
    expect(() => makeBlossomAuthEvent(PRIV, { sha256: "zz".repeat(32) })).toThrow(BlossomError);
    expect(() => makeBlossomAuthEvent(PRIV, { server: "ftp://blossom.band" })).toThrow(BlossomError);
  });
});

describe("Blob descriptor parsing", () => {
  it("accepts valid descriptors and rejects insecure or unsupported ones", () => {
    const sha = "ab".repeat(32);
    const base = { url: "https://blossom.band/" + sha + ".png", sha256: sha, size: 12, type: "image/png", uploaded: 100 };
    expect(parseBlobDescriptor(base)).toEqual({
      url: base.url,
      sha256: sha,
      size: 12,
      type: "image/png",
      uploaded: 100,
    });
    expect(parseBlobDescriptor({ ...base, type: "image/svg+xml" })).toBeNull();
    expect(parseBlobDescriptor({ ...base, url: "http://blossom.band/" + sha + ".png" })).toBeNull();
    expect(parseBlobDescriptor({ ...base, url: "https://user@blossom.band/" + sha + ".png" })).toBeNull();
    expect(parseBlobDescriptor({ ...base, sha256: "not-hex" })).toBeNull();
    expect(parseBlobDescriptor({ ...base, size: -1 })).toBeNull();
    expect(parseBlobDescriptor({ ...base, size: MAX_BLOB_BYTES + 1 })).toBeNull();
    expect(parseBlobDescriptor({ ...base, uploaded: -1 })).toBeNull();
    expect(parseBlobDescriptor({ ...base, url: "x".repeat(3000) })).toBeNull();
    expect(parseBlobDescriptor(null)).toBeNull();
    expect(parseBlobDescriptor([])).toBeNull();
  });
});

describe("upload, mirror, and verified fetch", () => {
  it("uploads with BUD-13 PUT /<sha256> and auth headers", async () => {
    const server = "https://blossom.band";
    const sha = sha256Hex(PNG);
    const { fn, calls } = fakeFetch((url) => {
      if (url === server + "/" + sha) return new Response(JSON.stringify(descriptorFor(server, PNG, "image/png")), { status: 200 });
      return new Response("no", { status: 404 });
    });
    const descriptor = await uploadImageToServer(server, PNG, "image/png", PRIV, { fetchFn: fn, nowSec: 1766700000 });
    expect(descriptor.sha256).toBe(sha);
    expect(calls).toHaveLength(2);
    expect(calls[0].url).toBe(server + "/" + sha);
    expect(calls[0].init?.method).toBe("OPTIONS");
    expect(calls[1].url).toBe(server + "/" + sha);
    expect(calls[1].init?.method).toBe("PUT");
    expect(calls[1].init?.credentials).toBe("omit");
    expect(calls[1].init?.referrerPolicy).toBe("no-referrer");
    expect(calls[1].init?.cache).toBe("no-store");
    expect(String(calls[1].init?.headers && (calls[1].init.headers as Record<string, string>).Authorization)).toMatch(/^Nostr /);
  });

  it("honors OPTIONS capability discovery before choosing the upload path", async () => {
    const server = "https://blossom.band";
    const sha = sha256Hex(PNG);
    const { fn, calls } = fakeFetch((url, init) => {
      if (init?.method === "OPTIONS") {
        return new Response(null, { status: 204, headers: { Allow: "GET, HEAD, OPTIONS" } });
      }
      if (url === server + "/upload") return new Response("", { status: 200 });
      return new Response("no", { status: 404 });
    });
    const descriptor = await uploadImageToServer(server, PNG, "image/png", PRIV, { fetchFn: fn, nowSec: 1766700000 });
    expect(descriptor.url).toBe(server + "/" + sha + ".png");
    expect(calls.map((c) => c.init?.method)).toEqual(["OPTIONS", "PUT"]);
    expect(calls[1].url).toBe(server + "/upload");
  });

  it("falls back to legacy PUT /upload and handles empty descriptor responses", async () => {
    const server = "https://blossom.band";
    const sha = sha256Hex(PNG);
    const { fn, calls } = fakeFetch((url) => {
      if (url === server + "/upload") return new Response("", { status: 200 });
      return new Response("not found", { status: 404 });
    });
    const descriptor = await uploadImageToServer(server, PNG, "image/png", PRIV, { fetchFn: fn, nowSec: 1766700000 });
    expect(calls.map((c) => c.init?.method)).toEqual(["OPTIONS", "PUT", "PUT"]);
    expect(calls.map((c) => c.url)).toEqual([server + "/" + sha, server + "/" + sha, server + "/upload"]);
    expect(descriptor).toEqual({
      url: server + "/" + sha + ".png",
      sha256: sha,
      size: PNG.length,
      type: "image/png",
      uploaded: 1766700000,
    });
  });

  it("maps status-specific failures and hash mismatches with X-Reason", async () => {
    const cases: Array<[number, string]> = [
      [401, "unauthorized"],
      [402, "payment-required"],
      [413, "too-large"],
      [415, "unsupported"],
      [429, "rate-limited"],
      [500, "http"],
    ];
    for (const [status, code] of cases) {
      const { fn } = fakeFetch(() => new Response("body", { status, headers: { "x-reason": "policy denied" } }));
      try {
        await uploadImageToServer("https://blossom.band", PNG, "image/png", PRIV, { fetchFn: fn });
        throw new Error("expected failure");
      } catch (err) {
        expect(err).toBeInstanceOf(BlossomError);
        expect((err as BlossomError).code).toBe(code);
        expect((err as BlossomError).status).toBe(status);
        expect((err as BlossomError).message).toContain("policy denied");
      }
    }
    const sha = sha256Hex(PNG);
    const { fn: mismatch } = fakeFetch(
      () =>
        new Response(
          JSON.stringify({ url: "https://blossom.band/" + "cd".repeat(32) + ".png", sha256: "cd".repeat(32), size: PNG.length, type: "image/png", uploaded: 1 }),
          { status: 200 },
        ),
    );
    try {
      await uploadImageToServer("https://blossom.band", PNG, "image/png", PRIV, { fetchFn: mismatch });
      throw new Error("expected mismatch");
    } catch (err) {
      expect((err as BlossomError).code).toBe("hash-mismatch");
    }
    expect(sha).toHaveLength(64);
  });

  it("mirrors via BUD-13 POST /<sha256> with source references", async () => {
    const server = "https://mirror.example";
    const sha = sha256Hex(PNG);
    const source = "https://origin.example/" + sha + ".png";
    const { fn, calls } = fakeFetch((url, init) => {
      if (url === server + "/" + sha && init?.method === "POST") {
        return new Response(JSON.stringify(descriptorFor(server, PNG, "image/png")), { status: 200 });
      }
      return new Response("no", { status: 404 });
    });
    const descriptor = await mirrorBlobToServer(server, sha, [source], PRIV, { fetchFn: fn, nowSec: 1766700000 });
    expect(descriptor.url).toBe(server + "/" + sha + ".png");
    expect(calls.map((c) => c.init?.method)).toEqual(["OPTIONS", "POST"]);
    expect(calls[1].url).toBe(server + "/" + sha);
    expect(String(calls[1].init?.body).trim()).toBe(source);
  });

  it("honors OPTIONS capability discovery before choosing the mirror path", async () => {
    const server = "https://mirror.example";
    const sha = sha256Hex(PNG);
    const source = "https://origin.example/" + sha + ".png";
    const { fn, calls } = fakeFetch((url, init) => {
      if (init?.method === "OPTIONS") {
        return new Response(null, { status: 204, headers: { "Access-Control-Allow-Methods": "GET, HEAD, PUT, OPTIONS" } });
      }
      if (url === source) return new Response(PNG, { status: 200, headers: { "content-type": "image/png" } });
      if (url === server + "/" + sha && init?.method === "PUT") {
        return new Response(JSON.stringify(descriptorFor(server, PNG, "image/png")), { status: 200 });
      }
      return new Response("no", { status: 404 });
    });
    const descriptor = await mirrorBlobToServer(server, sha, [source], PRIV, { fetchFn: fn, nowSec: 1766700000 });
    expect(descriptor.sha256).toBe(sha);
    expect(calls.map((c) => c.init?.method)).toEqual(["OPTIONS", "GET", "PUT"]);
  });

  it("falls back to verified source fetch + PUT when mirroring is unsupported", async () => {
    const server = "https://mirror.example";
    const sha = sha256Hex(PNG);
    const source = "https://origin.example/" + sha + ".png";
    const { fn, calls } = fakeFetch((url, init) => {
      if (url === server + "/" + sha && init?.method === "POST") return new Response("unsupported", { status: 405 });
      if (url === source) return new Response(PNG, { status: 200, headers: { "content-type": "image/png" } });
      if (url === server + "/" + sha && init?.method === "PUT") {
        return new Response(JSON.stringify(descriptorFor(server, PNG, "image/png")), { status: 200 });
      }
      return new Response("no", { status: 404 });
    });
    const descriptor = await mirrorBlobToServer(server, sha, [source], PRIV, { fetchFn: fn, nowSec: 1766700000 });
    expect(descriptor.sha256).toBe(sha);
    expect(calls.map((c) => c.init?.method)).toEqual(["OPTIONS", "POST", "GET", "PUT"]);
  });

  it("verifies fetched bytes, MIME, hash, size, and privacy options", async () => {
    const sha = sha256Hex(PNG);
    const url = "https://cdn.example/" + sha + ".png";
    const { fn, calls } = fakeFetch(() => new Response(PNG, { status: 200, headers: { "content-type": "image/png", "content-length": String(PNG.length) } }));
    const result = await fetchVerifiedBlob(url, sha, { fetchFn: fn });
    expect(result.mime).toBe("image/png");
    expect(hexOf(result.bytes)).toBe(hexOf(PNG));
    expect(calls[0].init?.credentials).toBe("omit");
    expect(calls[0].init?.referrerPolicy).toBe("no-referrer");
    expect(calls[0].init?.cache).toBe("no-store");

    const { fn: wrongHash } = fakeFetch(() => new Response(PNG, { status: 200 }));
    await expect(fetchVerifiedBlob(url, "cd".repeat(32), { fetchFn: wrongHash })).rejects.toMatchObject({ code: "hash-mismatch" });

    const { fn: svg } = fakeFetch(() => new Response(SVG, { status: 200, headers: { "content-type": "image/svg+xml" } }));
    await expect(fetchVerifiedBlob(url, sha, { fetchFn: svg })).rejects.toMatchObject({ code: "invalid-type" });

    const { fn: tooBig } = fakeFetch(() => new Response(PNG, { status: 200, headers: { "content-length": String(MAX_BLOB_BYTES + 1) } }));
    await expect(fetchVerifiedBlob(url, sha, { fetchFn: tooBig })).rejects.toMatchObject({ code: "too-large" });

    const { fn: http } = fakeFetch(() => new Response(PNG, { status: 200 }));
    await expect(fetchVerifiedBlob("http://cdn.example/" + sha + ".png", sha, { fetchFn: http })).rejects.toMatchObject({ code: "invalid-url" });
    const loop = await fetchVerifiedBlob("http://127.0.0.1:9000/" + sha + ".png", sha, { fetchFn: http, allowLoopback: true });
    expect(loop.mime).toBe("image/png");
  });

  it("aborts streaming downloads that exceed 20 MiB", async () => {
    const sha = "ab".repeat(32);
    const url = "https://cdn.example/" + sha + ".png";
    let pulls = 0;
    const chunk = new Uint8Array(1024 * 1024);
    chunk.set(PNG, 0);
    const stream = new ReadableStream<Uint8Array>({
      pull(controller) {
        pulls++;
        controller.enqueue(chunk);
        if (pulls > 30) controller.close();
      },
    });
    const response = { ok: true, status: 200, headers: new Headers({ "content-type": "image/png" }), body: stream } as unknown as Response;
    const { fn } = fakeFetch(() => response);
    await expect(fetchVerifiedBlob(url, sha, { fetchFn: fn })).rejects.toMatchObject({ code: "too-large" });
    expect(pulls).toBeLessThanOrEqual(22);
  });
});

describe("author media discovery and image reference extraction", () => {
  it("picks the newest valid kind-10063 event for the author", async () => {
    const transport = new FakeTransport();
    const old = makeSignedServerListEvent(["https://old.example"], PRIV, PUB, 100, { allowLoopback: true });
    const newest = makeSignedServerListEvent(["https://new.example", "https://second.example"], PRIV, PUB, 200, { allowLoopback: true });
    const wrongAuthor = { ...newest, pubkey: "00".repeat(32) };
    const tampered = { ...newest, content: "x" };
    transport.events.set("wss://a.example", [old, wrongAuthor, tampered]);
    transport.events.set("wss://b.example", [newest]);
    const servers = await fetchAuthorBlossomServers(transport, ["wss://a.example", "wss://b.example"], PUB);
    expect(servers).toEqual(["https://new.example", "https://second.example"]);
    expect(transport.calls[0].filter).toMatchObject({ kinds: [10063], authors: [PUB] });
    expect(await fetchAuthorBlossomServers(transport, [], PUB)).toEqual([]);
  });

  it("separates hash-addressed Blossom images from non-Blossom URLs and dedupes by hash", () => {
    const hashA = "aa".repeat(32);
    const hashB = "bb".repeat(32);
    const body = [
      "![one](https://cdn.example/" + hashA + ".png)",
      "![two](https://other.example/" + hashA + ".webp)",
      "![three](https://tracker.example/pixel.png)",
      "![four](https://cdn.example/" + hashB + ")",
      "![dup](https://cdn.example/" + hashA + ".png)",
    ].join("\n\n");
    const refs = extractImageReferences(body, ["https://cover.example/" + hashB + ".jpg"]);
    expect(refs.blossom.map((ref) => ref.hash)).toEqual([hashA, hashB]);
    expect(refs.blossom[0].sources).toEqual([
      "https://cdn.example/" + hashA + ".png",
      "https://other.example/" + hashA + ".webp",
    ]);
    expect(refs.blossom[0].ext).toBe(".png");
    expect(refs.blossom[1].sources).toEqual([
      "https://cdn.example/" + hashB,
      "https://cover.example/" + hashB + ".jpg",
    ]);
    expect(refs.nonBlossom).toEqual(["https://tracker.example/pixel.png"]);
  });

  it("recognizes configured servers including loopback when enabled", () => {
    expect(isBlossomConfigured([])).toBe(false);
    expect(isBlossomConfigured(["http://127.0.0.1:9000"])).toBe(false);
    expect(isBlossomConfigured(["http://127.0.0.1:9000"], { allowLoopback: true })).toBe(true);
    expect(isBlossomConfigured(["https://blossom.band"])).toBe(true);
  });
});
