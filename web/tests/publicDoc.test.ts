import { describe, expect, it } from "vitest";
import { nip19 } from "nostr-tools";
import { signEvent, signedEventJSON } from "../src/core/event";
import { hexToBytes } from "../src/core/hex";
import { decodeNip19Pointer, encodeNaddr } from "../src/core/public/nip19";
import {
  MAX_CONTENT_BYTES,
  NIP23_KIND,
  compareDocuments,
  parseNip23,
  selectNewest,
  type PublicDocument,
} from "../src/core/public/nip23";
import {
  fetchPublicDocument,
  normalizePublicRelayURL,
  type PublicDocumentTarget,
} from "../src/core/public/fetchDocument";
import type { RelayTransport } from "../src/core/sync/relayClient";
import type { NostrEvent } from "../src/core/types";
import { renderPublicMarkdown } from "../src/core/model/markdown";
import { isPublicRoute, parseHash, routeToHash, sameRoute } from "../src/ui/router";

function signRaw(
  draft: { kind: number; created_at: number; tags: string[][]; content: string },
  priv: Uint8Array,
): NostrEvent {
  return signEvent({ ...draft, pubkey: "" }, priv);
}

const PUB_PRIV = hexToBytes("477d6d39f66874b4e8d19d55db11120357d5b225ea3160dbedf0a6f9b1476b48")!;
const FOREIGN_PRIV = hexToBytes("22".repeat(32))!;
const PUBKEY = signRaw({ kind: NIP23_KIND, created_at: 1, tags: [["d", "x"]], content: "x" }, PUB_PRIV).pubkey;
const FOREIGN_PUBKEY = signRaw({ kind: NIP23_KIND, created_at: 1, tags: [["d", "x"]], content: "x" }, FOREIGN_PRIV).pubkey;

function docEvent(options: {
  priv?: Uint8Array;
  slug?: string;
  title?: string;
  summary?: string;
  body?: string;
  createdAt?: number;
  publishedAt?: number | null;
  extraTags?: string[][];
  kind?: number;
}): NostrEvent {
  const slug = options.slug ?? "index";
  const tags: string[][] = [["d", slug]];
  if (options.title !== undefined) tags.push(["title", options.title]);
  if (options.summary !== undefined) tags.push(["summary", options.summary]);
  if (options.publishedAt !== undefined && options.publishedAt !== null) {
    tags.push(["published_at", String(options.publishedAt)]);
  }
  if (options.extraTags) tags.push(...options.extraTags);
  return signRaw(
    {
      kind: options.kind ?? NIP23_KIND,
      created_at: options.createdAt ?? 1000,
      tags,
      content: options.body ?? "# Hello\n\nBody text.",
    },
    options.priv ?? PUB_PRIV,
  );
}

function naddrTarget(identifier: string, pubkey: string = PUBKEY, relays: string[] = []): PublicDocumentTarget {
  return { kind: "naddr", pointer: { type: "naddr", identifier, pubkey, kind: NIP23_KIND, relays } };
}

function matchesFilter(filter: any, event: NostrEvent): boolean {
  if (Array.isArray(filter.ids) && !filter.ids.includes(event.id)) return false;
  if (Array.isArray(filter.authors) && !filter.authors.includes(event.pubkey)) return false;
  if (Array.isArray(filter.kinds) && !filter.kinds.includes(event.kind)) return false;
  for (const [key, value] of Object.entries(filter)) {
    if (!key.startsWith("#") || !Array.isArray(value)) continue;
    const tagName = key.slice(1);
    const matched = event.tags.some((tag) => tag[0] === tagName && value.includes(tag[1]));
    if (!matched) return false;
  }
  return true;
}

class FakeTransport implements RelayTransport {
  events = new Map<string, NostrEvent[]>();
  failing = new Set<string>();
  calls: Array<{ relayUrl: string; filter: any }> = [];
  ignoreFilterOn: Set<string> = new Set();

  add(relayUrl: string, event: NostrEvent): void {
    const list = this.events.get(relayUrl) ?? [];
    list.push(event);
    this.events.set(relayUrl, list);
  }

  async publish(): Promise<string> {
    throw new Error("publish not used in public reader");
  }

  async fetch(filterJson: string, relayUrl: string): Promise<string[]> {
    const filter = JSON.parse(filterJson);
    this.calls.push({ relayUrl, filter });
    if (this.failing.has(relayUrl)) throw new Error("connection error");
    const list = this.events.get(relayUrl) ?? [];
    const events = this.ignoreFilterOn.has(relayUrl) ? list : list.filter((event) => matchesFilter(filter, event));
    let limited = events;
    if (typeof filter.limit === "number") limited = limited.slice(0, filter.limit);
    return limited.map((event) => JSON.stringify(event));
  }
}

const BASE_RELAYS = ["wss://relay-a.example", "wss://relay-b.example"];

describe("nip23 parsing and bounds", () => {
  it("parses valid tags, body, and published_at", () => {
    const event = docEvent({
      title: "Markdown City",
      summary: "A summary",
      body: "# Heading\n\nBody",
      publishedAt: 900,
      createdAt: 1000,
      extraTags: [
        ["t", "markdown"],
        ["t", "nostr"],
        ["image", "https://example.com/cover.png"],
        ["L", "ISO-639-1"],
        ["l", "en", "ISO-639-1"],
      ],
    });
    const doc = parseNip23(event)!;
    expect(doc).not.toBeNull();
    expect(doc.title).toBe("Markdown City");
    expect(doc.summary).toBe("A summary");
    expect(doc.body).toBe("# Heading\n\nBody");
    expect(doc.tags).toEqual(["markdown", "nostr"]);
    expect(doc.publishedAt).toBe(900);
    expect(doc.createdAt).toBe(1000);
    expect(doc.d).toBe("index");
    expect(doc.eventId).toBe(event.id);
    expect(doc.language).toBe("en");
    expect(doc.eventJson).toBe(signedEventJSON(event));
    expect(JSON.parse(doc.eventJson).sig).toBe(event.sig);
  });

  it("reads language only from scoped ISO-639-1 NIP-32 labels", () => {
    const wrongNamespace = parseNip23(
      docEvent({
        extraTags: [
          ["L", "ISO-639-1"],
          ["l", "en", "other"],
        ],
      }),
    )!;
    expect(wrongNamespace.language).toBeNull();
    const missingNamespace = parseNip23(docEvent({ extraTags: [["l", "en", "ISO-639-1"]] }))!;
    expect(missingNamespace.language).toBeNull();
    expect(parseNip23(docEvent({ extraTags: [["L", "ISO-639-1"], ["l", "EN", "ISO-639-1"]] }))!.language).toBeNull();
    expect(parseNip23(docEvent({ extraTags: [["L", "ISO-639-1"], ["l", "eng", "ISO-639-1"]] }))!.language).toBeNull();
    expect(parseNip23(docEvent({ extraTags: [["L", "ISO-639-1"], ["l", "xx", "ISO-639-1"]] }))!.language).toBeNull();
    expect(parseNip23(docEvent({ extraTags: [["L", "ISO-639-1"], ["l", "ja", "ISO-639-1"]] }))!.language).toBe("ja");
  });

  it("falls back to the first heading, then d, then Untitled", () => {
    expect(parseNip23(docEvent({ body: "# From Heading\n\nText" }))!.title).toBe("From Heading");
    expect(parseNip23(docEvent({ slug: "my-page", body: "No heading here" }))!.title).toBe("my-page");
    const empty = signRaw(
      { kind: NIP23_KIND, created_at: 1, tags: [["d", ""]], content: "No heading" },
      PUB_PRIV,
    );
    expect(parseNip23(empty)!.title).toBe("Untitled");
  });

  it("rejects missing d, wrong kind, oversized content, and excess tags", () => {
    const noD = signRaw({ kind: NIP23_KIND, created_at: 1, tags: [["title", "x"]], content: "x" }, PUB_PRIV);
    expect(parseNip23(noD)).toBeNull();
    expect(parseNip23(docEvent({ kind: 1 }))).toBeNull();
    expect(parseNip23(docEvent({ body: "a".repeat(MAX_CONTENT_BYTES + 1) }))).toBeNull();
    const manyTopics = Array.from({ length: 11 }, (_, i) => ["t", "tag" + i] as [string, string]);
    expect(parseNip23(docEvent({ extraTags: manyTopics }))).toBeNull();
    expect(parseNip23(docEvent({ extraTags: [["t", "x".repeat(49)]] }))).toBeNull();
    expect(parseNip23(docEvent({ title: "t".repeat(257) }))).toBeNull();
    expect(parseNip23(docEvent({ summary: "s".repeat(301) }))).toBeNull();
  });
});

describe("document selection", () => {
  const base: PublicDocument = {
    eventId: "a".repeat(64),
    authorHex: PUBKEY,
    d: "index",
    title: "A",
    summary: "",
    body: "A",
    tags: [],
    image: null,
    publishedAt: null,
    createdAt: 10,
    language: null,
    eventJson: "",
  };

  it("newest created_at wins", () => {
    const older = { ...base, eventId: "1".repeat(64), createdAt: 10 };
    const newer = { ...base, eventId: "f".repeat(64), createdAt: 11 };
    expect(selectNewest([older, newer])).toBe(newer);
    expect(compareDocuments(newer, older)).toBeLessThan(0);
  });

  it("ties break on the lexicographically lowest id", () => {
    const low = { ...base, eventId: "0".repeat(64), createdAt: 10 };
    const high = { ...base, eventId: "f".repeat(64), createdAt: 10 };
    expect(selectNewest([high, low])).toBe(low);
    expect(compareDocuments(low, high)).toBeLessThan(0);
  });

  it("returns null for an empty list", () => {
    expect(selectNewest([])).toBeNull();
  });
});

describe("nip19 encoding and decoding", () => {
  it("decodes naddr and nevent pointers", () => {
    const naddr = nip19.naddrEncode({ identifier: "index", pubkey: PUBKEY, kind: NIP23_KIND, relays: ["wss://relay.example"] });
    const decodedNaddr = decodeNip19Pointer(naddr);
    expect(decodedNaddr).toEqual({
      type: "naddr",
      identifier: "index",
      pubkey: PUBKEY,
      kind: NIP23_KIND,
      relays: ["wss://relay.example"],
    });

    const id = "ab".repeat(32);
    const nevent = nip19.neventEncode({ id, author: PUBKEY, kind: NIP23_KIND, relays: ["wss://relay.example"] });
    expect(decodeNip19Pointer(nevent)).toEqual({
      type: "nevent",
      id,
      author: PUBKEY,
      kind: NIP23_KIND,
      relays: ["wss://relay.example"],
    });
  });

  it("encodes naddr matching nostr-tools and round-trips", () => {
    const relays = ["wss://relay.example", "ws://127.0.0.1:7777"];
    const input = { identifier: "0f8fad5b-d9cb-469f-a165-70867728950e", pubkey: PUBKEY, kind: NIP23_KIND, relays };
    const encoded = encodeNaddr(input);
    expect(encoded).toBe(nip19.naddrEncode(input));
    expect(decodeNip19Pointer(encoded!)).toEqual({ type: "naddr", ...input });
    const noRelays = encodeNaddr({ ...input, relays: [] });
    expect(noRelays).toBe(nip19.naddrEncode({ ...input, relays: [] }));
    expect(noRelays).not.toBeNull();
    expect(noRelays!.length).toBeLessThan(200);
    expect(encodeNaddr({ ...input, pubkey: "not-hex" })).toBeNull();
    expect(encodeNaddr({ ...input, kind: -1 })).toBeNull();
    expect(encodeNaddr({ ...input, relays: ["wss://relay.example"] })).not.toBeNull();
  });

  it("rejects malformed or non-document entities", () => {
    expect(decodeNip19Pointer("")).toBeNull();
    expect(decodeNip19Pointer("not-bech32")).toBeNull();
    expect(decodeNip19Pointer(nip19.npubEncode(PUBKEY))).toBeNull();
    expect(decodeNip19Pointer("naddr1" + "q".repeat(5005))).toBeNull();
  });
});

describe("fetchPublicDocument", () => {
  it("selects the newest valid event for an author and identifier", async () => {
    const transport = new FakeTransport();
    const older = docEvent({ slug: "doc", title: "Older", createdAt: 100 });
    const newer = docEvent({ slug: "doc", title: "Newer", createdAt: 200 });
    transport.add("wss://relay-a.example", older);
    transport.add("wss://relay-a.example", newer);
    transport.add("wss://relay-b.example", older);
    const result = await fetchPublicDocument(naddrTarget("doc"), {
      transport,
      baseRelays: BASE_RELAYS,
      fetchAuthorRelays: false,
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.doc.title).toBe("Newer");
    expect(result.doc.eventId).toBe(newer.id);
    expect(result.provenance.authorHex).toBe(PUBKEY);
    expect(result.provenance.authorNpub).toMatch(/^npub1/);
    expect(result.provenance.relaysWithDoc).toEqual(["wss://relay-a.example"]);
    expect([...result.provenance.relaysTried].sort()).toEqual([...BASE_RELAYS].sort());

    const tampered = new FakeTransport();
    const valid = docEvent({ slug: "tampered", title: "Valid", createdAt: 100 });
    tampered.add("wss://relay-a.example", { ...valid, content: valid.content + " changed" });
    const broken = await fetchPublicDocument(naddrTarget("tampered"), {
      transport: tampered,
      baseRelays: BASE_RELAYS,
      fetchAuthorRelays: false,
    });
    expect(broken.ok).toBe(false);
    if (!broken.ok) expect(broken.code).toBe("not-found");
  });

  it("returns not-found for a reachable relay with no match and all-relays-failed when every relay errors", async () => {
    const empty = new FakeTransport();
    const missing = await fetchPublicDocument(naddrTarget("missing"), {
      transport: empty,
      baseRelays: BASE_RELAYS,
      fetchAuthorRelays: false,
    });
    expect(missing.ok).toBe(false);
    if (!missing.ok) expect(missing.code).toBe("not-found");

    const down = new FakeTransport();
    down.failing.add("wss://relay-a.example");
    down.failing.add("wss://relay-b.example");
    const failed = await fetchPublicDocument(naddrTarget("missing"), {
      transport: down,
      baseRelays: BASE_RELAYS,
      fetchAuthorRelays: false,
    });
    expect(failed.ok).toBe(false);
    if (!failed.ok) {
      expect(failed.code).toBe("all-relays-failed");
      expect(failed.relaysTried).toEqual(BASE_RELAYS);
    }
  });

  it("supports relay hints, rejects non-30023 kinds, and refuses other authors", async () => {
    const transport = new FakeTransport();
    const foreign = docEvent({ priv: FOREIGN_PRIV, slug: "about", title: "About", body: "# About" });
    const pointer = { type: "naddr" as const, identifier: "about", pubkey: FOREIGN_PUBKEY, kind: NIP23_KIND, relays: ["wss://relay-hint.example", "ws://evil.example"] };
    transport.add("wss://relay-hint.example", foreign);
    const result = await fetchPublicDocument({ kind: "naddr", pointer }, {
      transport,
      baseRelays: ["wss://relay-a.example"],
      fetchAuthorRelays: false,
    });
    expect(result.ok).toBe(true);
    if (result.ok) {
      expect(result.doc.title).toBe("About");
      expect(result.provenance.authorHex).toBe(FOREIGN_PUBKEY);
      expect(result.provenance.relaysTried).toContain("wss://relay-hint.example");
      expect(result.provenance.relaysTried).not.toContain("ws://evil.example");
    }

    const wrongKind = { ...pointer, kind: 1 };
    const rejected = await fetchPublicDocument({ kind: "naddr", pointer: wrongKind }, { transport, baseRelays: ["wss://relay-a.example"], fetchAuthorRelays: false });
    expect(rejected.ok).toBe(false);
    if (!rejected.ok) expect(rejected.code).toBe("invalid-target");

    const refusedAuthor = new FakeTransport();
    refusedAuthor.ignoreFilterOn.add("wss://relay-a.example");
    refusedAuthor.add("wss://relay-a.example", docEvent({ slug: "about", title: "Other author" }));
    const wrongAuthor = await fetchPublicDocument({ kind: "naddr", pointer }, { transport: refusedAuthor, baseRelays: ["wss://relay-a.example"], fetchAuthorRelays: false });
    expect(wrongAuthor.ok).toBe(false);
    if (!wrongAuthor.ok) expect(wrongAuthor.code).toBe("not-found");

    const oversizeIdentifier = "x".repeat(129);
    const tooLong = await fetchPublicDocument(naddrTarget(oversizeIdentifier), {
      transport,
      baseRelays: ["wss://relay-a.example"],
      fetchAuthorRelays: false,
    });
    expect(tooLong.ok).toBe(false);
    if (!tooLong.ok) expect(tooLong.code).toBe("invalid-target");
  });

  it("supports nevent snapshot lookup by event id", async () => {
    const transport = new FakeTransport();
    const target = docEvent({ title: "Snapshot", body: "# Snapshot", createdAt: 50 });
    const other = docEvent({ title: "Other", body: "# Other", createdAt: 60 });
    transport.add("wss://relay-a.example", target);
    transport.add("wss://relay-a.example", other);
    const result = await fetchPublicDocument(
      { kind: "nevent", pointer: { type: "nevent", id: target.id!, author: PUBKEY, kind: NIP23_KIND, relays: [] } },
      { transport, baseRelays: ["wss://relay-a.example"], fetchAuthorRelays: false },
    );
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.doc.eventId).toBe(target.id);
    expect(result.doc.title).toBe("Snapshot");
    expect(transport.calls[0].filter).toEqual({ ids: [target.id] });
  });

  it("validates relay overrides and replaces the base relay set", async () => {
    expect(normalizePublicRelayURL("wss://relay.example")).toBe("wss://relay.example");
    expect(normalizePublicRelayURL("ws://127.0.0.1:7777")).toBe("ws://127.0.0.1:7777");
    expect(normalizePublicRelayURL("ws://relay.example")).toBeNull();
    expect(normalizePublicRelayURL("http://relay.example")).toBeNull();
    expect(normalizePublicRelayURL("wss://user:pass@relay.example")).toBeNull();

    const transport = new FakeTransport();
    const doc = docEvent({ slug: "doc", title: "Local", body: "# Local" });
    transport.add("ws://127.0.0.1:7777", doc);
    const ok = await fetchPublicDocument(naddrTarget("doc"), {
      transport,
      relayOverride: ["ws://127.0.0.1:7777"],
      fetchAuthorRelays: false,
    });
    expect(ok.ok).toBe(true);
    expect(new Set(transport.calls.map((call) => call.relayUrl))).toEqual(new Set(["ws://127.0.0.1:7777"]));

    const tooMany = await fetchPublicDocument(naddrTarget("doc"), {
      transport,
      relayOverride: ["ws://127.0.0.1:1", "ws://127.0.0.1:2", "ws://127.0.0.1:3"],
      fetchAuthorRelays: false,
    });
    expect(tooMany.ok).toBe(false);
    if (!tooMany.ok) expect(tooMany.code).toBe("invalid-target");

    const insecure = await fetchPublicDocument(naddrTarget("doc"), {
      transport,
      relayOverride: ["ws://relay.example"],
      fetchAuthorRelays: false,
    });
    expect(insecure.ok).toBe(false);
    if (!insecure.ok) expect(insecure.code).toBe("invalid-target");
  });

  it("discovers and reads through a hint relay when every base relay is down", async () => {
    const transport = new FakeTransport();
    transport.failing.add("wss://relay-a.example");
    transport.failing.add("wss://relay-b.example");
    const doc = docEvent({ slug: "doc", title: "Hint discovery", body: "# Found through hint" });
    const relayList = signRaw(
      { kind: 10002, created_at: 10, tags: [["r", "wss://author.example"]], content: "" },
      PUB_PRIV,
    );
    transport.add("wss://hint.example", relayList);
    transport.add("wss://author.example", doc);
    const result = await fetchPublicDocument(naddrTarget("doc", PUBKEY, ["wss://hint.example"]), {
      transport,
      baseRelays: BASE_RELAYS,
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.doc.eventId).toBe(doc.id);
    expect(result.provenance.relaysWithDoc).toEqual(["wss://author.example"]);
    expect(result.provenance.relaysTried).toContain("wss://hint.example");
    expect(result.provenance.relaysTried).toContain("wss://author.example");
  });

  it("honors NIP-65 read/write markers and skips write-only author relays when reading", async () => {
    const transport = new FakeTransport();
    const relayList = signRaw(
      {
        kind: 10002,
        created_at: 10,
        tags: [
          ["r", "wss://write.example", "write"],
          ["r", "wss://read.example", "read"],
          ["r", "wss://both.example"],
        ],
        content: "",
      },
      PUB_PRIV,
    );
    transport.add("wss://base.example", relayList);
    const writeOnlyDoc = docEvent({ slug: "doc", title: "Write only", createdAt: 100 });
    transport.add("wss://write.example", writeOnlyDoc);
    const skipped = await fetchPublicDocument(naddrTarget("doc"), {
      transport,
      baseRelays: ["wss://base.example"],
    });
    expect(skipped.ok).toBe(false);
    if (!skipped.ok) expect(skipped.code).toBe("not-found");
    expect(transport.calls.some((call) => call.relayUrl === "wss://read.example")).toBe(true);
    expect(transport.calls.some((call) => call.relayUrl === "wss://both.example")).toBe(true);
    expect(transport.calls.some((call) => call.relayUrl === "wss://write.example")).toBe(false);

    const readDoc = docEvent({ slug: "read-doc", title: "Read me", createdAt: 200 });
    transport.add("wss://read.example", readDoc);
    const found = await fetchPublicDocument(naddrTarget("read-doc"), {
      transport,
      baseRelays: ["wss://base.example"],
    });
    expect(found.ok).toBe(true);
    if (!found.ok) return;
    expect(found.doc.title).toBe("Read me");
    expect(found.provenance.relaysWithDoc).toEqual(["wss://read.example"]);
  });

  it("discovers documents through the author's kind-10002 relay list", async () => {
    const transport = new FakeTransport();
    const doc = docEvent({ slug: "doc", title: "Found via list", body: "# Found" });
    const relayList = signRaw(
      { kind: 10002, created_at: 10, tags: [["r", "wss://author.example"]], content: "" },
      PUB_PRIV,
    );
    transport.add("wss://base.example", relayList);
    transport.add("wss://author.example", doc);
    const result = await fetchPublicDocument(naddrTarget("doc"), {
      transport,
      baseRelays: ["wss://base.example"],
    });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.provenance.relaysWithDoc).toEqual(["wss://author.example"]);
    expect(result.provenance.relaysTried).toContain("wss://author.example");
  });
});

describe("public router routes", () => {
  it("parses public routes with optional relay overrides", () => {
    expect(parseHash("#/")).toEqual({ kind: "list" });
    expect(parseHash("#/settings")).toEqual({ kind: "settings" });
    expect(parseHash("#/notes/abc")).toEqual({ kind: "note", id: "abc" });
    expect(parseHash("#/p/index")).toEqual({ kind: "list" });
    expect(parseHash("#/a/naddr1abc?relay=ws%3A%2F%2F127.0.0.1%3A7777&relay=wss%3A%2F%2Frelay.example")).toEqual({
      kind: "public-naddr",
      code: "naddr1abc",
      relays: ["ws://127.0.0.1:7777", "wss://relay.example"],
    });
    expect(parseHash("#/e/nevent1abc")).toEqual({ kind: "public-nevent", code: "nevent1abc", relays: [] });
    expect(isPublicRoute(parseHash("#/a/naddr1abc"))).toBe(true);
    expect(isPublicRoute(parseHash("#/p/index"))).toBe(false);
    expect(isPublicRoute(parseHash("#/"))).toBe(false);
  });

  it("round-trips and compares public routes", () => {
    const route = parseHash("#/a/naddr1abc?relay=ws%3A%2F%2F127.0.0.1%3A7777");
    expect(routeToHash(route)).toBe("#/a/naddr1abc?relay=ws%3A%2F%2F127.0.0.1%3A7777");
    expect(sameRoute(parseHash(routeToHash(route)), route)).toBe(true);
    expect(sameRoute(parseHash("#/a/naddr1abc"), parseHash("#/a/naddr1def"))).toBe(false);
    expect(routeToHash({ kind: "public-nevent", code: "nevent1abc", relays: [] })).toBe("#/e/nevent1abc");
  });
});

describe("public Markdown rendering", () => {
  it("allows external, hash-route, and nostr links with safe attributes", () => {
    const naddr = nip19.naddrEncode({ identifier: "index", pubkey: PUBKEY, kind: NIP23_KIND, relays: [] });
    const markdown = [
      "[external](https://example.com/doc)",
      "",
      "[internal](#/a/" + naddr + ")",
      "",
      "[nostr doc](nostr:" + naddr + ")",
      "",
      "[bad](javascript:alert(1))",
    ].join("\n");
    const html = renderPublicMarkdown(markdown);
    expect(html).toContain('href="https://example.com/doc"');
    expect(html).toContain('target="_blank"');
    expect(html).toContain('rel="noopener noreferrer"');
    expect(html).toContain('href="#/a/' + naddr + '"');
    expect(html).not.toContain('href="javascript:');
    expect(html).not.toContain("nostr:");
  });

  it("keeps images inert and escapes raw HTML", () => {
    const html = renderPublicMarkdown("# T\n\n![alt text](https://evil.example/tracker.png)\n\n<script>window.__xss=1</script>");
    expect(html).not.toContain("<img");
    expect(html).not.toContain("<script>");
    expect(html).toContain("md-image-inert");
    expect(html).toContain("[Image: alt text");
    expect(html).toContain("&lt;script&gt;");
  });
});
