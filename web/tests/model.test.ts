import { describe, expect, it } from "vitest";
import { deriveTitle, displayTitle, noteSnippet, titleForSave } from "../src/core/model/title";
import { parseCommaTags, searchNotes } from "../src/core/model/search";
import { entrySpec, normalizeEntries, normalizeRelayURL, parseEntrySpec, parseRelayLines, validateSecureRelays } from "../src/core/relay";
import { isPublicClearnetRelayURL, selectRelayCandidates, DEFAULT_DISCOVERY_CONFIG } from "../src/core/model/nip66";
import { parseRelayListEntries, relayListTags, makeSignedRelayListEvent } from "../src/core/model/nip65";
import { signEvent } from "../src/core/event";
import { hexToBytes } from "../src/core/hex";
import type { Note, RelayEntry } from "../src/core/types";
import { renderMarkdown } from "../src/core/model/markdown";

const vectors = JSON.parse(await import("node:fs").then((fs) => fs.readFileSync("../shared/vectors/vectors.json", "utf8")));

describe("title derivation and snippets", () => {
  it("prefers first markdown heading", () => {
    expect(deriveTitle("# Hello\n\nBody")).toBe("Hello");
    expect(deriveTitle("intro\n## Sub ##")).toBe("Sub");
    expect(deriveTitle("  # Spaced  ")).toBe("# Spaced");
    expect(deriveTitle("# Spaced  ")).toBe("Spaced");
    expect(deriveTitle("####### not heading")).toBe("####### not heading");
    expect(deriveTitle("#NoSpace")).toBe("#NoSpace");
    expect(deriveTitle("\n\nfirst line\nsecond")).toBe("first line");
    expect(deriveTitle("")).toBe("");
  });
  it("display title and stored-title fallback", () => {
    expect(displayTitle("# H", "stored")).toBe("H");
    expect(displayTitle("", "stored")).toBe("stored");
    expect(displayTitle("", "")).toBe("(Untitled)");
    expect(titleForSave("body", "Old")).toBe("body");
    expect(titleForSave("", "Old")).toBe("Old");
    expect(titleForSave("", "")).toBe("Untitled");
  });
  it("snippet removes title line and joins remaining lines", () => {
    expect(noteSnippet("# Title\n\nLine one\nLine two")).toBe("Line one Line two");
    expect(noteSnippet("plain first\nmore")).toBe("more");
    expect(noteSnippet("only")).toBe("");
    expect(noteSnippet("a\r\nb\r\nc")).toBe("b c");
  });
  it("parses comma tags", () => {
    expect(parseCommaTags("a, b ,, c ")).toEqual(["a", "b", "c"]);
  });
});

describe("search", () => {
  const base: Note = {
    id: "1", title: "Title", body: "Body text", tags: ["tagged-only", "Ünïcode"], created_at: 1, updated_at: 2,
    deleted: false, win_ts: 2, win_rank: 0, win_device: "d", win_op_id: "o",
  };
  const notes = [
    { ...base, id: "1", updated_at: 3 },
    { ...base, id: "2", title: "Other", body: "nothing", tags: [], updated_at: 2 },
    { ...base, id: "3", title: "Hash # literal", body: "x", tags: ["hash"], updated_at: 1 },
  ];
  it("matches unicode case-insensitively", () => {
    expect(searchNotes(notes, "ünïcode").map((n) => n.id)).toEqual(["1"]);
    expect(searchNotes(notes, "TEXT").map((n) => n.id)).toEqual(["1"]);
  });
  it("leading # matches tag entries and literal title/body", () => {
    expect(searchNotes(notes, "#tagged-only").map((n) => n.id)).toEqual(["1"]);
    expect(searchNotes(notes, "#hash").map((n) => n.id)).toEqual(["3"]);
    expect(searchNotes(notes, "#").map((n) => n.id)).toEqual(["3"]);
  });
  it("empty query returns original order", () => {
    expect(searchNotes(notes, "  ").map((n) => n.id)).toEqual(["1", "2", "3"]);
  });
});

describe("relay spec validation", () => {
  it("parses plain and role entries, dedupes preserving order", () => {
    const entries = parseRelayLines("wss://a.example\nwss://b.example read\nwss://a.example write");
    expect(entries).toHaveLength(2);
    expect(entries[0]).toEqual({ url: "wss://a.example", read: true, write: true });
    expect(entries[1]).toEqual({ url: "wss://b.example", read: true, write: false });
  });
  it("rejects invalid lines naming the entry", () => {
    expect(() => parseRelayLines("wss://ok.example\nhttps://bad.example")).toThrow(/https:\/\/bad.example/);
    expect(() => parseRelayLines("wss://ok.example admin")).toThrow(/admin/);
    expect(() => parseRelayLines("wss://ok.example read")).toThrow(/write/);
    expect(() => parseRelayLines("  ")).toThrow(/at least one relay/);
  });
  it("dedupes and merges roles", () => {
    const entries = parseRelayLines("wss://A.example/ read\nwss://a.example write");
    expect(entries).toEqual([{ url: "wss://A.example/", read: true, write: true }]);
    expect(entrySpec(entries[0])).toBe("wss://A.example/");
  });
  it("normalizes URLs", () => {
    expect(normalizeRelayURL("WSS://Relay.Example:443/foo///")).toBe("wss://relay.example/foo");
    expect(normalizeRelayURL("ws://Relay.Example:80")).toBe("ws://relay.example");
  });
  it("normalizeEntries rejects invalid urls and write-less lists", () => {
    expect(() => normalizeEntries([{ url: "https://x", read: true, write: true }])).toThrow(/invalid relay URL/);
    expect(() => normalizeEntries([{ url: "wss://a.example", read: true, write: false }])).toThrow(/write/);
  });
  it("secure-only rejects non-loopback ws", () => {
    expect(() => validateSecureRelays([{ url: "ws://evil.example", read: true, write: true }])).toThrow();
    expect(() => validateSecureRelays([{ url: "ws://127.0.0.1:7777", read: true, write: true }])).not.toThrow();
    expect(() => validateSecureRelays([{ url: "wss://relay.example", read: true, write: true }])).not.toThrow();
  });
});

describe("NIP-65 relay list", () => {
  it("builds tags and parses signed kind 10002", () => {
    const entries: RelayEntry[] = [
      { url: "wss://a.example", read: true, write: true },
      { url: "wss://b.example", read: true, write: false },
      { url: "wss://c.example", read: false, write: true },
    ];
    expect(relayListTags(entries)).toEqual([["r", "wss://a.example"], ["r", "wss://b.example", "read"], ["r", "wss://c.example", "write"]]);
    const k = vectors.keys[0];
    const priv = hexToBytes(k.priv_hex)!;
    const ev = makeSignedRelayListEvent(entries, priv, k.pub_hex, 1234);
    const parsed = parseRelayListEntries(ev);
    expect(parsed).toEqual(entries);
    const unsignedBad = signEvent({ kind: 10002, pubkey: k.pub_hex, created_at: 1, tags: [["r", "wss://a.example", "read"]], content: "" }, priv);
    expect(parseRelayListEntries(unsignedBad)).toBeNull();
  });
});

describe("NIP-66 candidate selection", () => {
  const now = 1_800_000_000;
  function monitorEvent(monitorPrivHex: string, d: string, overrides: Partial<{ created_at: number; tags: string[][]; kind: number }> = {}) {
    const priv = hexToBytes(monitorPrivHex)!;
    return signEvent(
      { kind: overrides.kind ?? 30166, pubkey: "", created_at: overrides.created_at ?? now - 100, tags: overrides.tags ?? [["d", d], ["N", "59"], ["N", "1"], ["n", "clearnet"], ["rtt-open", "50"]], content: "" },
      priv,
    );
  }
  it("rejects local/private/onion and non-wss candidates", () => {
    expect(isPublicClearnetRelayURL("wss://relay.example")).toBe(true);
    expect(isPublicClearnetRelayURL("wss://localhost")).toBe(false);
    expect(isPublicClearnetRelayURL("wss://192.168.1.2")).toBe(false);
    expect(isPublicClearnetRelayURL("ws://relay.example")).toBe(false);
    expect(isPublicClearnetRelayURL("wss://abc.onion")).toBe(false);
    expect(isPublicClearnetRelayURL("wss://[::1]")).toBe(false);
  });
  it("requires monitor agreement and ranks deterministically", () => {
    const m1 = vectors.keys[2].priv_hex;
    const m2 = vectors.keys[3].priv_hex;
    const m3 = vectors.keys[1].priv_hex;
    const events = [
      monitorEvent(m1, "wss://b.example", { tags: [["d", "wss://b.example"], ["N", "59"], ["N", "1"], ["rtt-open", "100"]] }),
      monitorEvent(m2, "wss://b.example", { tags: [["d", "wss://b.example"], ["N", "59"], ["N", "1"], ["rtt-open", "120"]] }),
      monitorEvent(m1, "wss://a.example", { tags: [["d", "wss://a.example"], ["N", "59"], ["N", "1"], ["rtt-open", "50"]] }),
      monitorEvent(m2, "wss://a.example", { tags: [["d", "wss://a.example"], ["N", "59"], ["N", "1"], ["rtt-open", "80"]] }),
      monitorEvent(m3, "wss://a.example", { tags: [["d", "wss://a.example"], ["N", "59"], ["N", "1"], ["rtt-open", "10"]] }),
      monitorEvent(m1, "wss://single.example", { tags: [["d", "wss://single.example"], ["N", "59"], ["N", "1"]] }),
      monitorEvent(m1, "wss://restricted.example", { tags: [["d", "wss://restricted.example"], ["N", "59"], ["N", "1"], ["R", "auth"]] }),
      monitorEvent(m2, "wss://restricted.example", { tags: [["d", "wss://restricted.example"], ["N", "59"], ["N", "1"]] }),
    ];
    const candidates = selectRelayCandidates(events, new Set(["wss://configured.example"]), now, DEFAULT_DISCOVERY_CONFIG);
    expect(candidates.map((c) => c.url)).toEqual(["wss://a.example", "wss://b.example"]);
    expect(candidates[0].monitorCount).toBe(3);
    expect(candidates[0].rttOpenMs).toBe(10);
  });
  it("rejects stale, future and configured relays", () => {
    const m1 = vectors.keys[2].priv_hex;
    const m2 = vectors.keys[3].priv_hex;
    const events = [
      monitorEvent(m1, "wss://stale.example", { created_at: now - 8 * 24 * 3600 }),
      monitorEvent(m2, "wss://stale.example", { created_at: now - 8 * 24 * 3600 }),
      monitorEvent(m1, "wss://future.example", { created_at: now + 301 }),
      monitorEvent(m2, "wss://future.example", { created_at: now + 301 }),
      monitorEvent(m1, "wss://configured.example", {}),
      monitorEvent(m2, "wss://configured.example", {}),
    ];
    expect(selectRelayCandidates(events, new Set(["wss://configured.example"]), now, DEFAULT_DISCOVERY_CONFIG)).toEqual([]);
  });
});

describe("markdown rendering safety", () => {
  it("renders core GFM features with html disabled", () => {
    const html = renderMarkdown("# H\n\n- item\n\n> quote\n\n---\n\n```\ncode\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n**bold** *italic* `code` ~~strike~~");
    expect(html).toContain("<h1>H</h1>");
    expect(html).toContain("<li>item</li>");
    expect(html).toContain("<blockquote>");
    expect(html).toContain("<hr>");
    expect(html).toContain("<pre><code>code");
    expect(html).toContain("<table>");
    expect(html).toContain("<strong>bold</strong>");
    expect(html).toContain("<em>italic</em>");
    expect(html).toContain("<code>code</code>");
    expect(html).toContain("<s>strike</s>");
  });
  it("neutralizes raw html, scripts, javascript links and images", () => {
    const html = renderMarkdown('<script>alert(1)</script>\n\n<img src=x onerror=alert(2)>\n\n[click](javascript:alert(3))\n\n![alt](https://tracker.example/a.png)');
    expect(html).not.toContain("<script");
    expect(html).not.toContain("<img");
    expect(html).not.toContain("<a ");
    expect(html).not.toContain('href="javascript');
    expect(html).toContain("&lt;script&gt;");
    expect(html).toContain("[Image: alt");
    expect(html).not.toContain('src="https://tracker.example');
  });
  it("hardens external links with noopener noreferrer", () => {
    const html = renderMarkdown("[site](https://example.com/a?x=1&y=2)");
    expect(html).toContain('href="https://example.com/a?x=1&amp;y=2"');
    expect(html).toContain('target="_blank"');
    expect(html).toContain('rel="noopener noreferrer"');
  });
  it("blocks disallowed schemes for links", () => {
    const html = renderMarkdown("[x](data:text/html,hi) [y](magnet:?xt=1)");
    expect(html).not.toContain("<a href");
  });
});
