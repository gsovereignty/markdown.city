import { describe, expect, it } from "vitest";
import { signEvent } from "../src/core/event";
import { hexToBytes } from "../src/core/hex";
import type { RelayTransport } from "../src/core/sync/relayClient";
import type { NostrEvent } from "../src/core/types";
import {
  fetchAuthorProfile,
  isPublicClearnetHostname,
  isValidNip05Identifier,
  parseKind0Metadata,
  verifyNip05,
} from "../src/core/public/authorProfile";

const PRIV = hexToBytes("55".repeat(32))!;
const PUB = signEvent({ kind: 1, pubkey: "", created_at: 1, tags: [], content: "x" }, PRIV).pubkey;

function kind0(content: string, createdAt = 100): NostrEvent {
  return signEvent({ kind: 0, pubkey: "", created_at: createdAt, tags: [], content }, PRIV);
}

class FakeTransport implements RelayTransport {
  events = new Map<string, NostrEvent[]>();
  async publish(): Promise<string> {
    throw new Error("not used");
  }
  async fetch(_filter: string, relayUrl: string): Promise<string[]> {
    return (this.events.get(relayUrl) ?? []).map((ev) => JSON.stringify(ev));
  }
}

describe("kind-0 metadata and NIP-05 validation", () => {
  it("parses bounded metadata, prefers display_name, and drops invalid NIP-05", () => {
    expect(parseKind0Metadata(JSON.stringify({ display_name: "  Alice\n ", name: "alice", nip05: "alice@example.com" }))).toEqual({
      displayName: "Alice",
      name: "alice",
      nip05: "alice@example.com",
    });
    expect(parseKind0Metadata(JSON.stringify({ name: "Bob" }))?.displayName).toBe("Bob");
    expect(parseKind0Metadata(JSON.stringify({ name: "Bob", nip05: "not-an-id" }))?.nip05).toBeNull();
    expect(parseKind0Metadata(JSON.stringify({ name: "Bob", nip05: "alice@localhost" }))?.nip05).toBeNull();
    expect(parseKind0Metadata("not json")).toBeNull();
    expect(parseKind0Metadata(JSON.stringify({ display_name: "x".repeat(200) }))?.displayName).toBe("x".repeat(80));
    expect(parseKind0Metadata(" ".repeat(17000))).toBeNull();
  });

  it("validates NIP-05 identifiers and public hostnames", () => {
    expect(isValidNip05Identifier("alice@example.com")).toBe(true);
    expect(isValidNip05Identifier("_@example.com")).toBe(true);
    expect(isValidNip05Identifier("alice+tag@example.com")).toBe(false);
    expect(isValidNip05Identifier("alice@localhost")).toBe(false);
    expect(isValidNip05Identifier("alice@127.0.0.1")).toBe(false);
    expect(isValidNip05Identifier("alice@example")).toBe(false);
    expect(isValidNip05Identifier("alice@")).toBe(false);
    expect(isValidNip05Identifier("@example.com")).toBe(false);
    expect(isValidNip05Identifier("a@b@example.com")).toBe(false);
    expect(isPublicClearnetHostname("example.com")).toBe(true);
    expect(isPublicClearnetHostname("sub.example.com")).toBe(true);
    expect(isPublicClearnetHostname("10.0.0.1")).toBe(false);
    expect(isPublicClearnetHostname("example.onion")).toBe(false);
  });
});

describe("verifyNip05", () => {
  function jsonResponse(body: unknown, status = 200): Response {
    return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
  }

  it("accepts a name mapping that matches the expected pubkey with privacy-safe fetch options", async () => {
    const calls: Array<{ url: string; init?: RequestInit }> = [];
    const fn = (async (url: RequestInfo | URL, init?: RequestInit) => {
      calls.push({ url: String(url), init });
      return jsonResponse({ names: { alice: PUB.toUpperCase() } });
    }) as typeof fetch;
    expect(await verifyNip05("alice@example.com", PUB, { fetchFn: fn })).toBe(true);
    expect(calls[0].url).toBe("https://example.com/.well-known/nostr.json?name=alice");
    expect(calls[0].init?.credentials).toBe("omit");
    expect(calls[0].init?.referrerPolicy).toBe("no-referrer");
    expect(calls[0].init?.cache).toBe("no-store");
    expect(await verifyNip05("alice@example.com", "00".repeat(32), { fetchFn: fn })).toBe(false);
  });

  it("rejects spoofed mappings, oversized bodies, non-200 answers, and invalid identifiers without fetching", async () => {
    const empty = (async () => jsonResponse({ names: { alice: "00".repeat(32) } })) as typeof fetch;
    expect(await verifyNip05("alice@example.com", PUB, { fetchFn: empty })).toBe(false);
    const serverError = (async () => jsonResponse({ names: { alice: PUB } }, 500)) as typeof fetch;
    expect(await verifyNip05("alice@example.com", PUB, { fetchFn: serverError })).toBe(false);
    const tooBig = (async () => new Response("{}", { status: 200, headers: { "content-length": "70000" } })) as typeof fetch;
    expect(await verifyNip05("alice@example.com", PUB, { fetchFn: tooBig })).toBe(false);
    const badJson = (async () => new Response("not json", { status: 200 })) as typeof fetch;
    expect(await verifyNip05("alice@example.com", PUB, { fetchFn: badJson })).toBe(false);
    const throws = (async () => {
      throw new Error("offline");
    }) as typeof fetch;
    expect(await verifyNip05("alice@example.com", PUB, { fetchFn: throws })).toBe(false);
    let called = false;
    const spy = (async () => {
      called = true;
      return jsonResponse({ names: { alice: PUB } });
    }) as typeof fetch;
    expect(await verifyNip05("alice@localhost", PUB, { fetchFn: spy })).toBe(false);
    expect(called).toBe(false);
  });
});

describe("fetchAuthorProfile", () => {
  it("uses the newest kind-0 event, verifies NIP-05, and keeps the npub fallback", async () => {
    const transport = new FakeTransport();
    const older = kind0(JSON.stringify({ name: "Old Name", nip05: "old@example.com" }), 50);
    const newer = kind0(JSON.stringify({ display_name: "Alice", name: "alice", nip05: "alice@example.com" }), 100);
    const tampered = { ...newer, content: JSON.stringify({ display_name: "Evil", nip05: "evil@example.com" }), created_at: 200 };
    transport.events.set("wss://relay-a.example", [older, tampered]);
    transport.events.set("wss://relay-b.example", [newer]);
    const fn = (async () => new Response(JSON.stringify({ names: { alice: PUB } }), { status: 200 })) as typeof fetch;
    const profile = await fetchAuthorProfile(PUB, ["wss://relay-a.example", "wss://relay-b.example"], {
      transport,
      fetchFn: fn,
    });
    expect(profile.displayName).toBe("Alice");
    expect(profile.npub).toMatch(/^npub1/);
    expect(profile.npub).toBe((await import("../src/core/identity")).npubEncode(hexToBytes(PUB)!));
    expect(profile.nip05).toBe("alice@example.com");
    expect(profile.nip05Verified).toBe(true);
    expect(profile.metadataUntrusted).toBe(true);
  });

  it("marks mismatched or spoofed NIP-05 as unverified and returns fallback without metadata", async () => {
    const transport = new FakeTransport();
    transport.events.set("wss://relay-a.example", [kind0(JSON.stringify({ display_name: "Bob", nip05: "bob@example.com" }))]);
    const spoof = (async () => new Response(JSON.stringify({ names: { bob: "00".repeat(32) } }), { status: 200 })) as typeof fetch;
    const profile = await fetchAuthorProfile(PUB, ["wss://relay-a.example"], { transport, fetchFn: spoof });
    expect(profile.displayName).toBe("Bob");
    expect(profile.nip05Verified).toBe(false);
    const fallback = await fetchAuthorProfile(PUB, ["wss://empty.example"], { transport });
    expect(fallback.displayName).toBeNull();
    expect(fallback.nip05).toBeNull();
    expect(fallback.npub).toMatch(/^npub1/);
    expect(await fetchAuthorProfile("not-hex", ["wss://relay-a.example"], { transport })).toMatchObject({
      displayName: null,
      npub: "",
      nip05Verified: false,
    });
  });
});
