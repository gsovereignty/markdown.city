import { describe, expect, it } from "vitest";
import { signEvent } from "../src/core/event";
import { hexToBytes } from "../src/core/hex";
import type { RelayTransport } from "../src/core/sync/relayClient";
import type { NostrEvent } from "../src/core/types";
import {
  MAX_NIP89_HANDLERS,
  NIP89_HANDLER_KIND,
  NIP89_RECOMMENDATION_KIND,
  buildHandlerURL,
  fetchNip89Handlers,
  isValidHandlerTemplate,
} from "../src/core/public/nip89";

const HANDLER_PRIV = hexToBytes("33".repeat(32))!;
const REC_PRIV = hexToBytes("44".repeat(32))!;
const HANDLER_PUB = signEvent({ kind: 1, pubkey: "", created_at: 1, tags: [], content: "x" }, HANDLER_PRIV).pubkey;
const REC_PUB = signEvent({ kind: 1, pubkey: "", created_at: 1, tags: [], content: "x" }, REC_PRIV).pubkey;
const NADDR = "naddr1qqjrqe3cveskgdtz94jrjcmz956rvwtx94snzd3495mnqwpkxumnywpex5cx2qgnwaehxw309aex2mrp0yhx27rpd4cxcegzyprx6l72u437tjcf5rgcwza4sq6ysprp0pu6zj2feu3zshcm4cljwqcyqqq823cspx9c2";

function handlerEvent(options: {
  d?: string;
  name?: string;
  about?: string;
  web?: unknown;
  kinds?: string[];
  priv?: Uint8Array;
  createdAt?: number;
  contentOverride?: string;
}): NostrEvent {
  const content =
    options.contentOverride ??
    JSON.stringify({
      name: options.name ?? "App",
      ...(options.about !== undefined ? { about: options.about } : {}),
      web: options.web ?? "https://app.example/open/<bech32>",
    });
  return signEvent(
    {
      kind: NIP89_HANDLER_KIND,
      pubkey: "",
      created_at: options.createdAt ?? 100,
      tags: [
        ["d", options.d ?? "app"],
        ...(options.kinds ?? ["30023"]).map((k) => ["k", k]),
      ],
      content,
    },
    options.priv ?? HANDLER_PRIV,
  );
}

function recommendationEvent(coord: string, createdAt = 200): NostrEvent {
  return signEvent(
    {
      kind: NIP89_RECOMMENDATION_KIND,
      pubkey: "",
      created_at: createdAt,
      tags: [
        ["d", "30023"],
        ["a", coord],
      ],
      content: "",
    },
    REC_PRIV,
  );
}

class FakeTransport implements RelayTransport {
  events = new Map<string, NostrEvent[]>();
  async publish(): Promise<string> {
    throw new Error("not used");
  }
  async fetch(filterJson: string, relayUrl: string): Promise<string[]> {
    const filter = JSON.parse(filterJson);
    const list = this.events.get(relayUrl) ?? [];
    return list
      .filter((ev) => !filter.kinds || filter.kinds.includes(ev.kind))
      .filter((ev) => {
        for (const [key, values] of Object.entries(filter)) {
          if (!key.startsWith("#") || !Array.isArray(values)) continue;
          const tag = key.slice(1);
          if (!ev.tags.some((t) => t[0] === tag && values.includes(t[1]))) return false;
        }
        return true;
      })
      .map((ev) => JSON.stringify(ev));
  }
}

describe("NIP-89 handler templates", () => {
  it("accepts only HTTPS templates with the bech32 placeholder", () => {
    expect(isValidHandlerTemplate("https://app.example/open/<bech32>")).toBe(true);
    expect(isValidHandlerTemplate("https://app.example/a/<bech32>?ref=nostr")).toBe(true);
    expect(isValidHandlerTemplate("http://app.example/open/<bech32>")).toBe(false);
    expect(isValidHandlerTemplate("https://app.example/open/<bech32>")).toBe(true);
    expect(isValidHandlerTemplate("https://app.example/open")).toBe(false);
    expect(isValidHandlerTemplate("https://localhost/open/<bech32>")).toBe(false);
    expect(isValidHandlerTemplate("https://127.0.0.1/open/<bech32>")).toBe(false);
    expect(isValidHandlerTemplate("https://user:pass@app.example/open/<bech32>")).toBe(false);
    expect(isValidHandlerTemplate("javascript:alert(1)<bech32>")).toBe(false);
    expect(isValidHandlerTemplate("https://app.example/" + "a".repeat(3000) + "<bech32>")).toBe(false);
  });

  it("substitutes and URI-encodes the bech32 entity", () => {
    expect(buildHandlerURL("https://app.example/open/<bech32>", NADDR)).toBe(
      "https://app.example/open/" + encodeURIComponent(NADDR),
    );
    expect(buildHandlerURL("https://app.example/open/<bech32>", "naddr1a/b")).toBe(
      "https://app.example/open/naddr1a%2Fb",
    );
    expect(buildHandlerURL("http://app.example/open/<bech32>", NADDR)).toBeNull();
  });
});

describe("fetchNip89Handlers", () => {
  it("orders recommended handlers first and returns bounded external links", async () => {
    const transport = new FakeTransport();
    const first = handlerEvent({ d: "one", name: "First App", about: "Reads long-form", web: "https://one.example/read/<bech32>" });
    const second = handlerEvent({ d: "two", name: "Second App", web: "https://two.example/read/<bech32>" });
    transport.events.set("wss://relay-a.example", [first, second, recommendationEvent(NIP89_HANDLER_KIND + ":" + HANDLER_PUB + ":two")]);
    const handlers = await fetchNip89Handlers(["wss://relay-a.example"], NADDR, { transport });
    expect(handlers.map((h) => h.name)).toEqual(["Second App", "First App"]);
    expect(handlers[0].recommended).toBe(true);
    expect(handlers[1].recommended).toBe(false);
    expect(handlers[0].url).toBe("https://two.example/read/" + encodeURIComponent(NADDR));
    expect(handlers[1].about).toBe("Reads long-form");
    expect(handlers[0].pubkey).toBe(HANDLER_PUB);
  });

  it("dedupes URLs, caps results, and ignores malformed or insecure handlers", async () => {
    const transport = new FakeTransport();
    const list: NostrEvent[] = [
      handlerEvent({ d: "bad-http", name: "HTTP", web: "http://insecure.example/<bech32>" }),
      handlerEvent({ d: "bad-local", name: "Local", web: "https://localhost/<bech32>" }),
      handlerEvent({ d: "bad-cred", name: "Cred", web: "https://u:p@host.example/<bech32>" }),
      handlerEvent({ d: "bad-tpl", name: "NoPlaceholder", web: "https://plain.example/read" }),
      handlerEvent({ d: "bad-json", contentOverride: "not json" }),
      handlerEvent({ d: "wrong-kind", name: "Video", kinds: ["1"], web: "https://wrongkind.example/<bech32>" }),
      handlerEvent({ d: "dup-a", name: "Duplicate A", web: "https://dup.example/<bech32>", createdAt: 110 }),
      handlerEvent({ d: "dup-b", name: "Duplicate B", web: "https://dup.example/<bech32>", createdAt: 105 }),
      ...Array.from({ length: 8 }, (_, i) =>
        handlerEvent({ d: "app" + i, name: "App " + i, web: "https://app" + i + ".example/<bech32>", createdAt: 100 + i }),
      ),
    ];
    transport.events.set("wss://relay-a.example", list);
    const handlers = await fetchNip89Handlers(["wss://relay-a.example"], NADDR, { transport });
    expect(handlers.length).toBeLessThanOrEqual(MAX_NIP89_HANDLERS);
    expect(handlers.length).toBe(5);
    expect(new Set(handlers.map((h) => h.url)).size).toBe(handlers.length);
    expect(handlers.every((h) => h.url.startsWith("https://"))).toBe(true);
    expect(handlers.some((h) => h.name === "HTTP" || h.name === "Local" || h.name === "Cred" || h.name === "NoPlaceholder" || h.name === "Video")).toBe(false);
    expect(handlers.filter((h) => h.url.includes("dup.example"))).toHaveLength(1);
  });

  it("falls back to sanitized host name and returns empty without relays", async () => {
    const transport = new FakeTransport();
    const unnamed = handlerEvent({ d: "nameless", name: "", web: "https://nameless.example/open/<bech32>" });
    transport.events.set("wss://relay-a.example", [unnamed]);
    const handlers = await fetchNip89Handlers(["wss://relay-a.example"], NADDR, { transport });
    expect(handlers).toHaveLength(1);
    expect(handlers[0].name).toBe("nameless.example");
    expect(await fetchNip89Handlers([], NADDR, { transport })).toEqual([]);
  });
});
