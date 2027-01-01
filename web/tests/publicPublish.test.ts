import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { nip19 } from "nostr-tools";
import { AppService } from "../src/core/app/appService";
import { parseNostrEvent, signedEventJSON, verifyEvent } from "../src/core/event";
import { bytesToHex, hexToBytes, sha256Hex, utf8Encode } from "../src/core/hex";
import { identityPublicKeyHex } from "../src/core/identity";
import { decodeNip19Pointer, encodeNaddr } from "../src/core/public/nip19";
import {
  MAX_CONTENT_BYTES,
  NIP23_KIND,
} from "../src/core/public/nip23";
import {
  PUBLIC_CLIENT_TAG,
  PublicPublishError,
  buildPublicDocumentEvent,
  publishPublicDocument,
  retryPublicDocumentPublish,
  sanitizePublicTags,
  sanitizePublicTitle,
  isUnchangedPublicDocument,
  type PublicPublishProgress,
} from "../src/core/public/publish";
import type { RelayTransport } from "../src/core/sync/relayClient";
import type { Note, NostrEvent } from "../src/core/types";

const PRIV = hexToBytes("22".repeat(32))!;
const PUBKEY = identityPublicKeyHex(PRIV);
const NOTE_ID = "0f8fad5b-d9cb-469f-a165-70867728950e";
const VECTOR_ID = "470c460cb5a3cdb050616222cd8149239fae1cd038c07316d25d448f929be30f";
const VECTOR_SIG =
  "eeb5a20d683a74a650f4870f97bcdfca02d651d9b7824ec43a80b4a685cec64c31c976a636489117ec940b390c5bd3011bf8ac2d96aee4904fbd0ae029f0926f";
const VECTOR_NADDR =
  "naddr1qqjrqe3cveskgdtz94jrjcmz956rvwtx94snzd3495mnqwpkxumnywpex5cx2qgnwaehxw309aex2mrp0yhx27rpd4cxcegzyprx6l72u437tjcf5rgcwza4sq6ysprp0pu6zj2feu3zshcm4cljwqcyqqq823cspx9c2";

function makeNote(overrides: Partial<Note> = {}): Note {
  return {
    id: NOTE_ID,
    title: "Launch Notes",
    body: "# Launch Notes\n\nHello **Nostr**.\n",
    tags: ["markdown", "nostr"],
    created_at: 1766700000000,
    updated_at: 1766700000000,
    deleted: false,
    win_ts: 1766700000000,
    win_rank: 0,
    win_device: "test-device",
    win_op_id: "abcdef0123456789",
    ...overrides,
  };
}

class FakePublishTransport implements RelayTransport {
  stored = new Map<string, Map<string, NostrEvent>>();
  failPublish = new Set<string>();
  failFetch = new Set<string>();
  publishCalls: Array<{ relay: string; json: string }> = [];
  fetchCalls: Array<{ relay: string; filter: any }> = [];

  put(relay: string, event: NostrEvent): void {
    const map = this.stored.get(relay) ?? new Map<string, NostrEvent>();
    map.set(event.id!, event);
    this.stored.set(relay, map);
  }

  eventsFor(relay: string): NostrEvent[] {
    return [...(this.stored.get(relay)?.values() ?? [])];
  }

  async publish(eventJson: string, relayUrl: string): Promise<string> {
    if (this.failPublish.has(relayUrl)) throw new Error("publish failed: offline");
    const event = parseNostrEvent(eventJson);
    if (!event || !event.id) throw new Error("bad event");
    this.publishCalls.push({ relay: relayUrl, json: eventJson });
    this.put(relayUrl, event);
    return event.id;
  }

  async fetch(filterJson: string, relayUrl: string): Promise<string[]> {
    const filter = JSON.parse(filterJson);
    this.fetchCalls.push({ relay: relayUrl, filter });
    if (this.failFetch.has(relayUrl)) throw new Error("connection error");
    return this.eventsFor(relayUrl).map((event) => JSON.stringify(event));
  }
}

describe("public document builder", () => {
  it("matches the cross-platform deterministic vector", () => {
    const event = buildPublicDocumentEvent(makeNote(), PRIV, { createdAt: 1766700100, publishedAt: 1766700000 });
    expect(event.kind).toBe(NIP23_KIND);
    expect(event.pubkey).toBe("466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27");
    expect(event.created_at).toBe(1766700100);
    expect(event.id).toBe(VECTOR_ID);
    expect(event.sig).toBe(VECTOR_SIG);
    expect(verifyEvent(event)).toBe(true);
    expect(event.tags).toEqual([
      ["d", NOTE_ID],
      ["title", "Launch Notes"],
      ["published_at", "1766700000"],
      ["t", "markdown"],
      ["t", "nostr"],
      ["client", PUBLIC_CLIENT_TAG],
    ]);
    expect(event.content).toBe("# Launch Notes\n\nHello **Nostr**.\n");
    expect(signedEventJSON(event)).toContain('"client","markdown-city"');
  });

  it("encodes the address vector and round-trips through decodeNip19Pointer", () => {
    const naddr = encodeNaddr({ identifier: NOTE_ID, pubkey: PUBKEY, kind: NIP23_KIND, relays: ["wss://relay.example"] });
    expect(naddr).toBe(VECTOR_NADDR);
    expect(decodeNip19Pointer(naddr!)).toEqual({
      type: "naddr",
      identifier: NOTE_ID,
      pubkey: PUBKEY,
      kind: NIP23_KIND,
      relays: ["wss://relay.example"],
    });
  });

  it("sanitizes titles and tags to the reader bounds", () => {
    expect(sanitizePublicTitle("  Hello\n\tWorld\u0007  ")).toBe("Hello World");
    const longTitle = sanitizePublicTitle("é".repeat(200));
    expect(utf8Encode(longTitle).length).toBeLessThanOrEqual(256);
    expect(longTitle.length).toBe(128);
    expect(sanitizePublicTags(["  spaced  ", "a\u0001b", "", "x".repeat(60), "spaced", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"])).toEqual([
      "spaced",
      "ab",
      "x".repeat(48),
      "one",
      "two",
      "three",
      "four",
      "five",
      "six",
      "seven",
    ]);
    const event = buildPublicDocumentEvent(
      makeNote({ title: "\u0007", tags: ["  spaced  ", "a\u0001b"] }),
      PRIV,
      { createdAt: 100, publishedAt: 90 },
    );
    expect(event.tags).toEqual([
      ["d", NOTE_ID],
      ["published_at", "90"],
      ["t", "spaced"],
      ["t", "ab"],
      ["client", "markdown-city"],
    ]);
  });

  it("rejects invalid ids, oversized content, and oversized serialized events", () => {
    expect(() => buildPublicDocumentEvent(makeNote({ id: "Not A Slug" }), PRIV, { createdAt: 10, publishedAt: 10 })).toThrow(PublicPublishError);
    try {
      buildPublicDocumentEvent(makeNote({ body: "a".repeat(MAX_CONTENT_BYTES + 1) }), PRIV, { createdAt: 10, publishedAt: 10 });
      throw new Error("expected failure");
    } catch (err) {
      expect(err).toBeInstanceOf(PublicPublishError);
      expect((err as PublicPublishError).code).toBe("content-too-large");
    }
    try {
      buildPublicDocumentEvent(makeNote({ body: "\u0001".repeat(30000) }), PRIV, { createdAt: 10, publishedAt: 10 });
      throw new Error("expected failure");
    } catch (err) {
      expect(err).toBeInstanceOf(PublicPublishError);
      expect((err as PublicPublishError).code).toBe("event-too-large");
    }
  });
});

describe("publishPublicDocument", () => {
  it("publishes to configured write relays and returns an naddr with relay hints", async () => {
    const transport = new FakePublishTransport();
    const relays = ["wss://relay-a.example", "wss://relay-b.example"];
    const result = await publishPublicDocument(makeNote(), PRIV, relays, {
      transport,
      nowMs: 1766700100000,
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.createdAt).toBe(1766700100);
    expect(result.publishedAt).toBe(1766700100);
    expect(result.relays.map((outcome) => outcome.ok)).toEqual([true, true]);
    expect(result.relayHints).toEqual(relays);
    const decoded = decodeNip19Pointer(result.naddr);
    expect(decoded).toEqual({
      type: "naddr",
      identifier: NOTE_ID,
      pubkey: PUBKEY,
      kind: NIP23_KIND,
      relays,
    });
    for (const relay of relays) {
      const events = transport.eventsFor(relay);
      expect(events).toHaveLength(1);
      const event = events[0];
      expect(event.id).toBe(result.eventId);
      expect(event.pubkey).toBe(PUBKEY);
      expect(verifyEvent(event)).toBe(true);
      expect(event.tags).toContainEqual(["d", NOTE_ID]);
      expect(event.tags).toContainEqual(["published_at", String(result.publishedAt)]);
      expect(transport.fetchCalls.some((call) => call.relay === relay && call.filter.kinds?.[0] === NIP23_KIND)).toBe(true);
    }
  });

  it("bumps created_at past the newest existing event and preserves published_at", async () => {
    const transport = new FakePublishTransport();
    const relay = "wss://relay-a.example";
    const existing = buildPublicDocumentEvent(makeNote({ title: "Old Title", body: "# Old" }), PRIV, {
      createdAt: 1766700200,
      publishedAt: 1766000000,
    });
    transport.put(relay, existing);
    const result = await publishPublicDocument(makeNote({ title: "New Title", body: "# New" }), PRIV, [relay], {
      transport,
      nowMs: 1766700100000,
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.createdAt).toBe(1766700201);
    expect(result.publishedAt).toBe(1766000000);
    expect(result.eventId).not.toBe(existing.id);
    const stored = transport.eventsFor(relay);
    expect(stored).toHaveLength(2);
    const newer = stored.find((event) => event.id === result.eventId)!;
    expect(newer.created_at).toBe(1766700201);
    expect(newer.tags).toContainEqual(["published_at", "1766000000"]);
    expect(newer.content).toBe("# New");
  });

  it("uses the note update time when it is newer than now", async () => {
    const transport = new FakePublishTransport();
    const result = await publishPublicDocument(makeNote({ updated_at: 1766800000000 }), PRIV, ["wss://relay-a.example"], {
      transport,
      nowMs: 1766700100000,
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.createdAt).toBe(1766800000);
    expect(result.publishedAt).toBe(1766700100);
  });

  it("keeps partial success, limits relay hints, and reports per-relay failures", async () => {
    const transport = new FakePublishTransport();
    const relays = ["wss://r1.example", "wss://r2.example", "wss://r3.example", "wss://r4.example", "wss://r5.example"];
    transport.failPublish.add("wss://r2.example");
    transport.failFetch.add("wss://r3.example");
    const result = await publishPublicDocument(makeNote(), PRIV, relays, { transport, nowMs: 1766700100000 });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.relays).toEqual([
      { relay: "wss://r1.example", ok: true, error: null },
      { relay: "wss://r2.example", ok: false, error: "publish failed: offline" },
      { relay: "wss://r3.example", ok: true, error: null },
      { relay: "wss://r4.example", ok: true, error: null },
      { relay: "wss://r5.example", ok: true, error: null },
    ]);
    expect(result.relayHints).toEqual(["wss://r1.example", "wss://r3.example", "wss://r4.example", "wss://r5.example"]);
    const decoded = decodeNip19Pointer(result.naddr);
    expect(decoded?.type).toBe("naddr");
    if (decoded?.type === "naddr") expect(decoded.relays).toEqual(result.relayHints);
  });

  it("fails cleanly when every relay rejects the publish", async () => {
    const transport = new FakePublishTransport();
    const relays = ["wss://r1.example", "wss://r2.example"];
    for (const relay of relays) transport.failPublish.add(relay);
    const result = await publishPublicDocument(makeNote(), PRIV, relays, { transport, nowMs: 1766700100000 });
    expect(result.ok).toBe(false);
    if (result.ok) return;
    expect(result.code).toBe("publish-failed");
    expect(result.message).toBe("Couldn't publish to any relay.");
    expect(result.relays).toHaveLength(2);
    expect(result.relays.every((outcome) => !outcome.ok && outcome.error === "publish failed: offline")).toBe(true);
  });

  it("rejects deleted notes, oversized content, invalid ids, and missing write relays without network", async () => {
    const transport = new FakePublishTransport();
    const deleted = await publishPublicDocument(makeNote({ deleted: true }), PRIV, ["wss://r1.example"], { transport, nowMs: 1000000 });
    expect(deleted.ok).toBe(false);
    if (!deleted.ok) expect(deleted.code).toBe("invalid-note");
    const oversized = await publishPublicDocument(makeNote({ body: "a".repeat(MAX_CONTENT_BYTES + 1) }), PRIV, ["wss://r1.example"], { transport, nowMs: 1000000 });
    expect(oversized.ok).toBe(false);
    if (!oversized.ok) expect(oversized.code).toBe("content-too-large");
    const invalid = await publishPublicDocument(makeNote({ id: "bad id" }), PRIV, ["wss://r1.example"], { transport, nowMs: 1000000 });
    expect(invalid.ok).toBe(false);
    if (!invalid.ok) expect(invalid.code).toBe("invalid-note");
    const noRelays = await publishPublicDocument(makeNote(), PRIV, [], { transport, nowMs: 1000000 });
    expect(noRelays.ok).toBe(false);
    if (!noRelays.ok) expect(noRelays.code).toBe("no-relays");
    expect(transport.publishCalls).toHaveLength(0);
    expect(transport.fetchCalls).toHaveLength(0);
  });
});

describe("publish correctness (lookup, idempotency, gap retry)", () => {
  it("fails with lookup-failed and does not publish when every lookup relay fails", async () => {
    const transport = new FakePublishTransport();
    const relays = ["wss://r1.example", "wss://r2.example"];
    for (const relay of relays) transport.failFetch.add(relay);
    const result = await publishPublicDocument(makeNote(), PRIV, relays, { transport, nowMs: 1766700100000 });
    expect(result.ok).toBe(false);
    if (result.ok) return;
    expect(result.code).toBe("lookup-failed");
    expect(result.message).toBe("Couldn't check whether this note was already published. Try again.");
    expect(result.relays).toEqual([
      { relay: "wss://r1.example", ok: false, error: "connection error" },
      { relay: "wss://r2.example", ok: false, error: "connection error" },
    ]);
    expect(transport.publishCalls).toHaveLength(0);
  });

  it("publishes as a first publication when at least one lookup relay answers with no event", async () => {
    const transport = new FakePublishTransport();
    const relays = ["wss://r1.example", "wss://r2.example"];
    transport.failFetch.add("wss://r2.example");
    const result = await publishPublicDocument(makeNote(), PRIV, relays, { transport, nowMs: 1766700100000 });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.unchanged).toBe(false);
    expect(result.relays).toEqual([
      { relay: "wss://r1.example", ok: true, error: null },
      { relay: "wss://r2.example", ok: true, error: null },
    ]);
    expect(transport.publishCalls).toHaveLength(2);
  });

  it("returns unchanged without signing or broadcasting when title, body, and tags are identical", async () => {
    const transport = new FakePublishTransport();
    const relay = "wss://relay-a.example";
    const first = await publishPublicDocument(makeNote(), PRIV, [relay], { transport, nowMs: 1766700100000 });
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    expect(first.unchanged).toBe(false);
    const callsBefore = transport.publishCalls.length;
    const second = await publishPublicDocument(makeNote({ updated_at: 1766700500000 }), PRIV, [relay], {
      transport,
      nowMs: 1766700600000,
    });
    expect(second.ok).toBe(true);
    if (!second.ok) return;
    expect(second.unchanged).toBe(true);
    expect(second.eventId).toBe(first.eventId);
    expect(second.createdAt).toBe(first.createdAt);
    expect(second.publishedAt).toBe(first.publishedAt);
    expect(second.naddr).toBe(first.naddr);
    expect(second.relays).toEqual([{ relay, ok: true, error: null }]);
    expect(second.eventJson).toBe(first.eventJson);
    expect(transport.publishCalls).toHaveLength(callsBefore);
  });

  it("ignores transport-only fields when checking unchanged content", async () => {
    const transport = new FakePublishTransport();
    const relay = "wss://relay-a.example";
    const old = buildPublicDocumentEvent(makeNote(), PRIV, { createdAt: 1700000000, publishedAt: 1600000000 });
    transport.put(relay, old);
    const result = await publishPublicDocument(makeNote(), PRIV, [relay], { transport, nowMs: 1766700100000 });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.unchanged).toBe(true);
    expect(result.eventId).toBe(old.id);
    expect(result.createdAt).toBe(1700000000);
    expect(result.publishedAt).toBe(1600000000);
    expect(transport.publishCalls).toHaveLength(0);
  });

  it("publishes a new event when title, body, or tags change", async () => {
    const transport = new FakePublishTransport();
    const relay = "wss://relay-a.example";
    const first = await publishPublicDocument(makeNote(), PRIV, [relay], { transport, nowMs: 1766700100000 });
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    const changedTag = await publishPublicDocument(makeNote({ tags: ["markdown", "nostr", "new-tag"] }), PRIV, [relay], {
      transport,
      nowMs: 1766700200000,
    });
    expect(changedTag.ok).toBe(true);
    if (!changedTag.ok) return;
    expect(changedTag.unchanged).toBe(false);
    expect(changedTag.eventId).not.toBe(first.eventId);
    expect(changedTag.createdAt).toBeGreaterThan(first.createdAt);
    expect(changedTag.publishedAt).toBe(first.publishedAt);
    const stored = transport.eventsFor(relay);
    const newest = stored.find((event) => event.id === changedTag.eventId)!;
    expect(newest.tags).toContainEqual(["t", "new-tag"]);
  });

  it("retries only failed relays with the exact signed event and updates hints", async () => {
    const transport = new FakePublishTransport();
    const relays = ["wss://r1.example", "wss://r2.example", "wss://r3.example"];
    transport.failPublish.add("wss://r2.example");
    const first = await publishPublicDocument(makeNote(), PRIV, relays, { transport, nowMs: 1766700100000 });
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    expect(first.relays.map((outcome) => outcome.ok)).toEqual([true, false, true]);
    expect(first.relayHints).toEqual(["wss://r1.example", "wss://r3.example"]);
    const callsBefore = transport.publishCalls.length;
    transport.failPublish.delete("wss://r2.example");
    const retried = await retryPublicDocumentPublish(first.eventJson, first.relays, {
      transport,
      expectedPubkey: PUBKEY,
      expectedD: NOTE_ID,
    });
    expect(retried.ok).toBe(true);
    if (!retried.ok) return;
    expect(retried.eventId).toBe(first.eventId);
    expect(retried.createdAt).toBe(first.createdAt);
    expect(retried.publishedAt).toBe(first.publishedAt);
    expect(retried.eventJson).toBe(first.eventJson);
    expect(retried.relays).toEqual([
      { relay: "wss://r1.example", ok: true, error: null },
      { relay: "wss://r2.example", ok: true, error: null },
      { relay: "wss://r3.example", ok: true, error: null },
    ]);
    expect(retried.relayHints).toEqual(["wss://r1.example", "wss://r3.example", "wss://r2.example"]);
    expect(transport.publishCalls).toHaveLength(callsBefore + 1);
    expect(transport.publishCalls[callsBefore]).toEqual({ relay: "wss://r2.example", json: first.eventJson });
    const decoded = decodeNip19Pointer(retried.naddr);
    expect(decoded?.type).toBe("naddr");
    if (decoded?.type === "naddr") {
      expect(decoded.identifier).toBe(NOTE_ID);
      expect(decoded.pubkey).toBe(PUBKEY);
      expect(decoded.relays).toEqual(retried.relayHints);
    }
  });

  it("keeps the existing success and gaps when a failed relay still fails on retry", async () => {
    const transport = new FakePublishTransport();
    const relays = ["wss://r1.example", "wss://r2.example"];
    transport.failPublish.add("wss://r2.example");
    const first = await publishPublicDocument(makeNote(), PRIV, relays, { transport, nowMs: 1766700100000 });
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    const retried = await retryPublicDocumentPublish(first.eventJson, first.relays, { transport });
    expect(retried.ok).toBe(true);
    if (!retried.ok) return;
    expect(retried.eventId).toBe(first.eventId);
    expect(retried.relays).toEqual([
      { relay: "wss://r1.example", ok: true, error: null },
      { relay: "wss://r2.example", ok: false, error: "publish failed: offline" },
    ]);
    expect(retried.relayHints).toEqual(["wss://r1.example"]);
    expect(retried.naddr).toBe(first.naddr);
  });

  it("rejects a retry event that does not match the expected author or note", async () => {
    const transport = new FakePublishTransport();
    const relay = "wss://r1.example";
    const first = await publishPublicDocument(makeNote(), PRIV, [relay], { transport, nowMs: 1766700100000 });
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    const wrongAuthor = await retryPublicDocumentPublish(first.eventJson, first.relays, {
      transport,
      expectedPubkey: "00".repeat(32),
    });
    expect(wrongAuthor.ok).toBe(false);
    if (!wrongAuthor.ok) expect(wrongAuthor.code).toBe("invalid-note");
    const wrongNote = await retryPublicDocumentPublish(first.eventJson, first.relays, {
      transport,
      expectedD: "another-note",
    });
    expect(wrongNote.ok).toBe(false);
    if (!wrongNote.ok) expect(wrongNote.code).toBe("invalid-note");
    expect(transport.publishCalls).toHaveLength(1);
  });
});

describe("AppService publish RPC", () => {
  it("signs with the app identity key and leaves local note state untouched", async () => {
    const transport = new FakePublishTransport();
    let dbCounter = 0;
    dbCounter += 1;
    const service = await AppService.create({
      dbName: "mc-publish-test-" + dbCounter + "-" + Math.random().toString(16).slice(2),
      now: () => 1766700100000,
      publishTransport: transport,
    });
    await service.bootstrap();
    await service.setRelayText("ws://127.0.0.1:7777");
    const snapshotBefore = await service.buildSnapshot();
    const created = await service.createNote();
    const saved = await service.saveNote(created.id, "# Public Note\n\nBody text.", ["public-tag"]);
    const pendingBefore = (await service.buildSnapshot()).pendingCount;
    const result = await service.publishPublicNote(saved.id);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.relays).toEqual([{ relay: "ws://127.0.0.1:7777", ok: true, error: null }]);
    const published = transport.eventsFor("ws://127.0.0.1:7777");
    expect(published).toHaveLength(1);
    expect(published[0].pubkey).toBe(snapshotBefore.pubkeyHex);
    expect(verifyEvent(published[0])).toBe(true);
    expect(published[0].tags).toContainEqual(["d", saved.id]);
    expect(published[0].tags).toContainEqual(["title", "Public Note"]);
    expect(published[0].tags).toContainEqual(["t", "public-tag"]);
    expect(bytesToHex(utf8Encode(published[0].content))).toBe(bytesToHex(utf8Encode("# Public Note\n\nBody text.")));
    const snapshotAfter = await service.buildSnapshot();
    expect(snapshotAfter.notes.find((note) => note.id === saved.id)?.body).toBe("# Public Note\n\nBody text.");
    expect(snapshotAfter.pendingCount).toBe(pendingBefore);

    const missing = await service.publishPublicNote("00000000-0000-4000-8000-000000000000");
    expect(missing.ok).toBe(false);
    if (!missing.ok) expect(missing.code).toBe("invalid-note");
    await service.getStore().close();
  });
});

describe("rich metadata, language tags, and NIP-27 references", () => {
  const PUB_HEX = PUBKEY;
  const HASH_A = "aa".repeat(32);
  const HASH_B = "bb".repeat(32);

  function refBody(): string {
    const npub = nip19.npubEncode(PUB_HEX);
    const noteHex = "11".repeat(32);
    const noteCode = nip19.noteEncode(noteHex);
    const nevent = nip19.neventEncode({ id: "22".repeat(32), author: PUB_HEX, kind: 1, relays: ["wss://hint.example"] });
    const nprofile = nip19.nprofileEncode({ pubkey: PUB_HEX, relays: ["wss://profile.example"] });
    const naddr = nip19.naddrEncode({ identifier: "doc-1", pubkey: PUB_HEX, kind: NIP23_KIND, relays: ["wss://doc.example"] });
    return [
      "# References",
      "",
      "nostr:" + npub,
      "nostr:" + npub,
      "nostr:" + nprofile,
      "nostr:" + noteCode,
      "nostr:" + nevent,
      "nostr:" + naddr,
      "nostr:npub1notavalidentity",
      "not a reference",
    ].join("\n");
  }

  it("emits optional metadata, NIP-32 language labels, and validated reference tags with hints", () => {
    const body = refBody();
    const event = buildPublicDocumentEvent(makeNote({ body }), PRIV, {
      createdAt: 1000,
      publishedAt: 900,
      metadata: {
        summary: "  A short summary \n ",
        image: "https://cdn.example/" + HASH_A + ".png",
        language: "fr",
      },
    });
    expect(event.tags).toContainEqual(["summary", "A short summary"]);
    expect(event.tags).toContainEqual(["image", "https://cdn.example/" + HASH_A + ".png"]);
    expect(event.tags).toContainEqual(["L", "ISO-639-1"]);
    expect(event.tags).toContainEqual(["l", "fr", "ISO-639-1"]);
    expect(event.tags).not.toContainEqual(["language", "fr"]);
    expect(event.tags.filter((tag) => tag[0] === "p")).toEqual([["p", PUB_HEX, "wss://profile.example"]]);
    expect(event.tags).toContainEqual(["e", "11".repeat(32)]);
    expect(event.tags).toContainEqual(["e", "22".repeat(32), "wss://hint.example"]);
    expect(event.tags).toContainEqual(["a", NIP23_KIND + ":" + PUB_HEX + ":doc-1", "wss://doc.example"]);
    const pTags = event.tags.filter((tag) => tag[0] === "p");
    expect(pTags).toHaveLength(1);
    expect(event.tags.filter((tag) => tag[0] === "e")).toHaveLength(2);
    expect(event.tags.filter((tag) => tag[0] === "a")).toHaveLength(1);
    expect(verifyEvent(event)).toBe(true);
  });

  it("omits empty optional metadata and clamps oversized summary to 300 UTF-8 bytes", () => {
    const plain = buildPublicDocumentEvent(makeNote(), PRIV, { createdAt: 100, publishedAt: 90 });
    expect(plain.tags.some((tag) => tag[0] === "summary" || tag[0] === "image" || tag[0] === "L" || tag[0] === "l")).toBe(false);
    const clamped = buildPublicDocumentEvent(makeNote(), PRIV, {
      createdAt: 100,
      publishedAt: 90,
      metadata: { summary: "é".repeat(200), language: "en", image: "", },
    });
    const summary = clamped.tags.find((tag) => tag[0] === "summary")?.[1] ?? "";
    expect(utf8Encode(summary).length).toBeLessThanOrEqual(300);
    expect(summary).toBe("é".repeat(150));
    expect(clamped.tags).toContainEqual(["l", "en", "ISO-639-1"]);
  });

  it("rejects invalid cover URLs and language codes before signing", () => {
    for (const image of ["http://cdn.example/" + HASH_A + ".png", "https://user:pass@cdn.example/a.png", "javascript:alert(1)"]) {
      try {
        buildPublicDocumentEvent(makeNote(), PRIV, { createdAt: 100, publishedAt: 90, metadata: { image } });
        throw new Error("expected failure");
      } catch (err) {
        expect(err).toBeInstanceOf(PublicPublishError);
        expect((err as PublicPublishError).code).toBe("invalid-note");
      }
    }
    for (const language of ["eng", "1a", "english", "en-US"]) {
      expect(() =>
        buildPublicDocumentEvent(makeNote(), PRIV, { createdAt: 100, publishedAt: 90, metadata: { language } }),
      ).toThrow(PublicPublishError);
    }
  });

  it("bounds reference tags and keeps the total tag count under 100", () => {
    const lines = ["# Many"];
    for (let i = 0; i < 60; i++) {
      const naddr = nip19.naddrEncode({ identifier: "ref-" + i, pubkey: PUB_HEX, kind: NIP23_KIND, relays: [] });
      lines.push("nostr:" + naddr);
    }
    const manyTags = Array.from({ length: 10 }, (_, i) => "topic" + i);
    const event = buildPublicDocumentEvent(makeNote({ body: lines.join("\n"), tags: manyTags }), PRIV, {
      createdAt: 100,
      publishedAt: 90,
      metadata: { summary: "s", image: "https://cdn.example/" + HASH_B + ".png", language: "en" },
    });
    expect(event.tags.length).toBeLessThanOrEqual(100);
    expect(event.tags.filter((tag) => tag[0] === "a").length).toBeLessThanOrEqual(32);
    expect(event.tags.filter((tag) => tag[0] === "a").length).toBeGreaterThan(10);
  });

  it("ignores malformed, wrong-kind, and duplicate references without leaking content", () => {
    const body = [
      "nostr:note1invalid",
      "nostr:npub1" + "q".repeat(100),
      "nostr:nevent1bad",
      "nostr:naddr1bad",
    ].join(" ");
    const event = buildPublicDocumentEvent(makeNote({ body }), PRIV, { createdAt: 100, publishedAt: 90 });
    expect(event.tags.filter((tag) => ["p", "e", "a"].includes(tag[0]))).toEqual([]);
  });

  it("treats metadata changes as real changes for idempotent publish", () => {
    const first = buildPublicDocumentEvent(makeNote(), PRIV, {
      createdAt: 100,
      publishedAt: 90,
      metadata: { summary: "One", image: "https://cdn.example/" + HASH_A + ".png", language: "en" },
    });
    expect(isUnchangedPublicDocument(makeNote(), first, { summary: "One", image: "https://cdn.example/" + HASH_A + ".png", language: "en" })).toBe(true);
    expect(isUnchangedPublicDocument(makeNote(), first, { summary: "Two", image: "https://cdn.example/" + HASH_A + ".png", language: "en" })).toBe(false);
    expect(isUnchangedPublicDocument(makeNote(), first, { summary: "One", image: "", language: "en" })).toBe(false);
    expect(isUnchangedPublicDocument(makeNote(), first, { summary: "One", image: "https://cdn.example/" + HASH_A + ".png", language: "fr" })).toBe(false);
    expect(isUnchangedPublicDocument(makeNote(), first)).toBe(false);
    const noMeta = buildPublicDocumentEvent(makeNote(), PRIV, { createdAt: 100, publishedAt: 90 });
    expect(isUnchangedPublicDocument(makeNote(), noMeta)).toBe(true);
    expect(isUnchangedPublicDocument(makeNote(), noMeta, { summary: "", image: "", language: "" })).toBe(true);
  });
});

const PNG_BYTES = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3, 4]);
const PNG_HASH = sha256Hex(PNG_BYTES);
const PNG_IMAGE_URL = "https://origin.example/" + PNG_HASH + ".png";

function pngDescriptor(server: string): Record<string, unknown> {
  return {
    url: server + "/" + PNG_HASH + ".png",
    sha256: PNG_HASH,
    size: PNG_BYTES.length,
    type: "image/png",
    uploaded: 1766700000,
  };
}

function blossomFetch(handler?: (url: string, init?: RequestInit) => Response | Promise<Response>) {
  const calls: Array<{ url: string; method: string; body: string }> = [];
  const fn = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
    const method = (init?.method ?? "GET").toUpperCase();
    const body = typeof init?.body === "string" ? init.body : init?.body instanceof Uint8Array ? "bytes:" + init.body.length : "";
    calls.push({ url, method, body });
    if (handler) return handler(url, init);
    if (method === "POST" && url.startsWith("https://mirror.example/")) {
      return new Response(JSON.stringify(pngDescriptor("https://mirror.example")), { status: 200 });
    }
    if (method === "GET" && url === PNG_IMAGE_URL) {
      return new Response(PNG_BYTES, { status: 200, headers: { "content-type": "image/png" } });
    }
    if (method === "PUT" && url.startsWith("https://mirror.example/")) {
      return new Response(JSON.stringify(pngDescriptor("https://mirror.example")), { status: 200 });
    }
    return new Response("not found", { status: 404 });
  }) as typeof fetch;
  return { fn, calls };
}

describe("publish media mirroring, gaps, and retry", () => {
  it("mirrors hash-addressed images to configured servers and skips the existing source server", async () => {
    const transport = new FakePublishTransport();
    const { fn, calls } = blossomFetch();
    const progress: PublicPublishProgress[] = [];
    const note = makeNote({ body: "# Pic\n\n![pic](" + PNG_IMAGE_URL + ")\n" });
    const result = await publishPublicDocument(note, PRIV, ["wss://relay-a.example"], {
      transport,
      nowMs: 1766700100000,
      mediaServers: ["https://origin.example", "https://mirror.example"],
      fetchFn: fn,
      onProgress: (event) => progress.push(event),
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.media).toEqual([
      { server: "https://origin.example", sha256: PNG_HASH, ok: true, error: null, url: PNG_IMAGE_URL },
      {
        server: "https://mirror.example",
        sha256: PNG_HASH,
        ok: true,
        error: null,
        url: "https://mirror.example/" + PNG_HASH + ".png",
      },
    ]);
    expect(calls.map((c) => c.method)).toEqual(["OPTIONS", "POST"]);
    expect(calls[1]).toMatchObject({ url: "https://mirror.example/" + PNG_HASH, method: "POST" });
    expect(calls[1].body.trim()).toBe(PNG_IMAGE_URL);
    expect(progress.some((e) => e.phase === "media" && e.status === "start" && e.server === "https://origin.example")).toBe(true);
    expect(progress.some((e) => e.phase === "media" && e.status === "ok" && e.server === "https://mirror.example")).toBe(true);
  });

  it("keeps the relay publish successful when media mirroring fails and records the gap", async () => {
    const transport = new FakePublishTransport();
    const { fn } = blossomFetch((url, init) => {
      const method = (init?.method ?? "GET").toUpperCase();
      if (method === "POST") return new Response("server busy", { status: 500, headers: { "x-reason": "maintenance" } });
      if (method === "GET" && url === PNG_IMAGE_URL) {
        return new Response(PNG_BYTES, { status: 200, headers: { "content-type": "image/png" } });
      }
      if (method === "PUT") return new Response("disk full", { status: 500, headers: { "x-reason": "maintenance" } });
      return new Response("not found", { status: 404 });
    });
    const note = makeNote({ body: "# Pic\n\n![pic](" + PNG_IMAGE_URL + ")\n" });
    const result = await publishPublicDocument(note, PRIV, ["wss://relay-a.example"], {
      transport,
      nowMs: 1766700100000,
      mediaServers: ["https://mirror.example"],
      fetchFn: fn,
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.relays).toEqual([{ relay: "wss://relay-a.example", ok: true, error: null }]);
    expect(result.media).toHaveLength(1);
    expect(result.media[0]).toMatchObject({
      server: "https://mirror.example",
      sha256: PNG_HASH,
      ok: false,
      url: null,
    });
    expect(result.media[0].error).toContain("maintenance");
  });

  it("retries only failed media destinations with the exact signed event", async () => {
    const transport = new FakePublishTransport();
    let failMirror = true;
    const calls: string[] = [];
    const { fn } = blossomFetch((url, init) => {
      const method = (init?.method ?? "GET").toUpperCase();
      calls.push(method + " " + url);
      if (method === "POST" && failMirror) return new Response("busy", { status: 503, headers: { "x-reason": "later" } });
      if (method === "POST") return new Response(JSON.stringify(pngDescriptor("https://mirror.example")), { status: 200 });
      if (method === "GET" && url === PNG_IMAGE_URL) return new Response(PNG_BYTES, { status: 200, headers: { "content-type": "image/png" } });
      if (method === "PUT" && failMirror) return new Response("busy", { status: 503, headers: { "x-reason": "later" } });
      if (method === "PUT") return new Response(JSON.stringify(pngDescriptor("https://mirror.example")), { status: 200 });
      return new Response("no", { status: 404 });
    });
    const note = makeNote({ body: "# Pic\n\n![pic](" + PNG_IMAGE_URL + ")\n" });
    const first = await publishPublicDocument(note, PRIV, ["wss://relay-a.example", "wss://relay-b.example"], {
      transport,
      nowMs: 1766700100000,
      mediaServers: ["https://origin.example", "https://mirror.example"],
      fetchFn: fn,
    });
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    expect(first.media.filter((m) => !m.ok)).toHaveLength(1);
    const callsBeforeRetry = calls.length;
    failMirror = false;
    const retried = await retryPublicDocumentPublish(first.eventJson, first.relays, {
      transport,
      expectedPubkey: PUBKEY,
      expectedD: NOTE_ID,
      previousMedia: first.media,
      identityPriv: PRIV,
      fetchFn: fn,
    });
    expect(retried.ok).toBe(true);
    if (!retried.ok) return;
    expect(retried.eventId).toBe(first.eventId);
    expect(retried.eventJson).toBe(first.eventJson);
    expect(retried.createdAt).toBe(first.createdAt);
    expect(retried.publishedAt).toBe(first.publishedAt);
    expect(retried.relays).toEqual(first.relays);
    expect(retried.media.every((m) => m.ok)).toBe(true);
    expect(retried.media.find((m) => m.server === "https://mirror.example")?.url).toBe(
      "https://mirror.example/" + PNG_HASH + ".png",
    );
    expect(calls.slice(callsBeforeRetry)).toEqual([
      "OPTIONS https://mirror.example/" + PNG_HASH,
      "POST https://mirror.example/" + PNG_HASH,
    ]);
  });

  it("reports a media retry gap when signing is unavailable and ignores non-Blossom images", async () => {
    const transport = new FakePublishTransport();
    const { fn, calls } = blossomFetch();
    const nonBlossom = await publishPublicDocument(makeNote({ body: "![bad](https://tracker.example/pixel.png)" }), PRIV, ["wss://relay-a.example"], {
      transport,
      nowMs: 1766700100000,
      mediaServers: ["https://mirror.example"],
      fetchFn: fn,
    });
    expect(nonBlossom.ok).toBe(true);
    if (!nonBlossom.ok) return;
    expect(nonBlossom.media).toEqual([]);
    expect(calls).toHaveLength(0);

    const noServers = await publishPublicDocument(makeNote({ body: "![pic](" + PNG_IMAGE_URL + ")" }), PRIV, ["wss://relay-a.example"], {
      transport,
      nowMs: 1766700100000,
      mediaServers: [],
      fetchFn: fn,
    });
    expect(noServers.ok).toBe(true);
    if (noServers.ok) expect(noServers.media).toEqual([]);
    expect(calls).toHaveLength(0);

    const retryTransport = new FakePublishTransport();
    const first = await publishPublicDocument(makeNote({ body: "![pic](" + PNG_IMAGE_URL + ")" }), PRIV, ["wss://relay-a.example"], {
      transport: retryTransport,
      nowMs: 1766700100000,
      mediaServers: ["https://origin.example"],
      fetchFn: fn,
    });
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    const failed = { ...first.media[0], ok: false, error: "busy", url: null };
    const retried = await retryPublicDocumentPublish(first.eventJson, first.relays, { transport: retryTransport, previousMedia: [failed] });
    expect(retried.ok).toBe(true);
    if (!retried.ok) return;
    expect(retried.media[0]).toMatchObject({ ok: false, error: "Signing key unavailable.", url: null });
  });
});

class DeferredTransport extends FakePublishTransport {
  pending = new Map<string, { resolve: () => void; reject: (err: Error) => void }>();

  override publish(eventJson: string, relayUrl: string): Promise<string> {
    return new Promise<string>((resolve, reject) => {
      this.pending.set(relayUrl, {
        resolve: () => {
          super.publish(eventJson, relayUrl).then(resolve, reject);
        },
        reject,
      });
    });
  }
}

describe("live publish progress", () => {
  it("streams relay completion order and lookup status", async () => {
    const transport = new DeferredTransport();
    const progress: PublicPublishProgress[] = [];
    const relays = ["wss://r1.example", "wss://r2.example"];
    const pending = publishPublicDocument(makeNote(), PRIV, relays, {
      transport,
      nowMs: 1766700100000,
      onProgress: (event) => progress.push(event),
    });
    for (let i = 0; i < 20 && transport.pending.size < 2; i++) {
      await new Promise((resolve) => setTimeout(resolve, 0));
    }
    expect(progress).toEqual([
      { phase: "lookup", status: "done", relayCount: 2, found: false },
      { phase: "relay", status: "start", relay: "wss://r1.example", error: null },
      { phase: "relay", status: "start", relay: "wss://r2.example", error: null },
    ]);
    transport.pending.get("wss://r2.example")!.resolve();
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(progress[progress.length - 1]).toEqual({
      phase: "relay",
      status: "ok",
      relay: "wss://r2.example",
      error: null,
    });
    transport.pending.get("wss://r1.example")!.resolve();
    const result = await pending;
    expect(result.ok).toBe(true);
    expect(progress[progress.length - 1]).toEqual({
      phase: "relay",
      status: "ok",
      relay: "wss://r1.example",
      error: null,
    });
  });

  it("emits error progress for failed relays and retries only failed relays", async () => {
    const transport = new FakePublishTransport();
    const progress: PublicPublishProgress[] = [];
    transport.failPublish.add("wss://r2.example");
    const first = await publishPublicDocument(makeNote(), PRIV, ["wss://r1.example", "wss://r2.example"], {
      transport,
      nowMs: 1766700100000,
      onProgress: (event) => progress.push(event),
    });
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    expect(progress.some((e) => e.phase === "relay" && e.status === "error" && e.relay === "wss://r2.example")).toBe(true);
    progress.length = 0;
    transport.failPublish.delete("wss://r2.example");
    const retried = await retryPublicDocumentPublish(first.eventJson, first.relays, {
      transport,
      onProgress: (event) => progress.push(event),
    });
    expect(retried.ok).toBe(true);
    expect(progress).toEqual([
      { phase: "relay", status: "start", relay: "wss://r2.example", error: null },
      { phase: "relay", status: "ok", relay: "wss://r2.example", error: null },
    ]);
  });
});

describe("AppService metadata, state, and image upload", () => {
  it("persists normalized publish metadata and last-published state per note", async () => {
    const transport = new FakePublishTransport();
    const service = await AppService.create({
      dbName: "mc-publish-state-" + Math.random().toString(16).slice(2),
      now: () => 1766700100000,
      publishTransport: transport,
    });
    await service.bootstrap();
    await service.setRelayText("ws://127.0.0.1:7777");
    const created = await service.createNote();
    const saved = await service.saveNote(created.id, "# State\n\nBody", ["tag"]);
    const result = await service.publishPublicNote(saved.id, {
      summary: "  Summary  ",
      image: "https://cdn.example/" + PNG_HASH + ".png",
      language: "en",
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    const published = transport.eventsFor("ws://127.0.0.1:7777")[0];
    expect(published.tags).toContainEqual(["summary", "Summary"]);
    expect(published.tags).toContainEqual(["image", "https://cdn.example/" + PNG_HASH + ".png"]);
    expect(published.tags).toContainEqual(["L", "ISO-639-1"]);
    expect(published.tags).toContainEqual(["l", "en", "ISO-639-1"]);
    expect(await service.getPublishMetadata(saved.id)).toEqual({
      summary: "Summary",
      image: "https://cdn.example/" + PNG_HASH + ".png",
      language: "en",
    });
    const state = await service.getPublishState(saved.id);
    expect(state).toMatchObject({
      eventId: result.eventId,
      d: saved.id,
      body: "# State\n\nBody",
      tags: ["tag"],
      metadata: { summary: "Summary", image: "https://cdn.example/" + PNG_HASH + ".png", language: "en" },
      publishedLocallyAt: 1766700100000,
    });
    expect(state?.eventJson).toBe(result.eventJson);

    const unchanged = await service.publishPublicNote(saved.id);
    expect(unchanged.ok && unchanged.unchanged).toBe(true);
    await service.saveNote(saved.id, "# State\n\nBody changed", ["tag"]);
    const changed = await service.publishPublicNote(saved.id);
    expect(changed.ok && !changed.unchanged).toBe(true);
    if (changed.ok) {
      expect((await service.getPublishState(saved.id))?.body).toBe("# State\n\nBody changed");
    }
    await service.getStore().close();
  });

  it("validates and uploads image bytes to configured Blossom servers", async () => {
    const { fn, calls } = blossomFetch((url, init) => {
      const method = (init?.method ?? "GET").toUpperCase();
      if (method === "PUT" && url.startsWith("https://blossom.example/")) {
        return new Response(
          JSON.stringify({
            url: "https://blossom.example/" + PNG_HASH + ".png",
            sha256: PNG_HASH,
            size: PNG_BYTES.length,
            type: "image/png",
            uploaded: 1766700000,
          }),
          { status: 200 },
        );
      }
      return new Response("not found", { status: 404 });
    });
    const service = await AppService.create({
      dbName: "mc-publish-upload-" + Math.random().toString(16).slice(2),
      now: () => 1766700100000,
      publishTransport: new FakePublishTransport(),
      blossomFetch: fn,
    });
    await service.bootstrap();
    await expect(service.uploadPublicImage(PNG_BYTES, "image/png", "pic.png")).rejects.toThrow(/No Blossom media servers/);
    await service.setMediaServers(["https://blossom.example"]);
    const uploaded = await service.uploadPublicImage(PNG_BYTES, "image/png", "pic.png");
    expect(uploaded.sha256).toBe(PNG_HASH);
    expect(uploaded.server).toBe("https://blossom.example");
    expect(uploaded.url).toBe("https://blossom.example/" + PNG_HASH + ".png");
    expect(uploaded.size).toBe(PNG_BYTES.length);
    expect(calls.some((c) => c.method === "PUT" && c.url === "https://blossom.example/" + PNG_HASH)).toBe(true);
    await expect(service.uploadPublicImage(PNG_BYTES, "image/svg+xml", "bad.svg")).rejects.toThrow();
    await service.getStore().close();
  });
});

