import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { MarkdownCityStore } from "../src/core/store/store";
import { SyncEngine } from "../src/core/sync/syncEngine";
import type { RelayTransport } from "../src/core/sync/relayClient";
import { reachableRelayCount } from "../src/core/model/syncSummary";
import { hexToBytes } from "../src/core/hex";
import { makeUnsignedRumor, makeSeal, makeWrap, openWrap } from "../src/core/giftwrap";
import { signedEventJSON, signEvent, parseNostrEvent } from "../src/core/event";
import { makeSignedServerListEvent } from "../src/core/public/blossom";
import { makeSignedRelayListEvent } from "../src/core/model/nip65";
import type { NostrEvent } from "../src/core/types";

const vectors = JSON.parse(await import("node:fs").then((fs) => fs.readFileSync("../shared/vectors/vectors.json", "utf8")));
const ID = vectors.keys[0];
const PRIV = hexToBytes(ID.priv_hex)!;
const PUB = ID.pub_hex;

let dbc = 0;
function dbName(prefix: string): string {
  dbc += 1;
  return "mc-sync-" + prefix + "-" + dbc + "-" + Math.random().toString(16).slice(2);
}

class FakeRelay implements RelayTransport {
  stores = new Map<string, Map<string, string>>();
  failPublish = new Set<string>();
  failFetch = new Set<string>();
  publishLog: { relay: string; json: string }[] = [];

  ensure(relay: string): Map<string, string> {
    let m = this.stores.get(relay);
    if (!m) {
      m = new Map();
      this.stores.set(relay, m);
    }
    return m;
  }

  addEvent(relay: string, eventJson: string | NostrEvent): string {
    const json = typeof eventJson === "string" ? eventJson : signedEventJSON(eventJson);
    const ev = parseNostrEvent(json)!;
    this.ensure(relay).set(ev.id!, json);
    return ev.id!;
  }

  eventsFor(relay: string): NostrEvent[] {
    return [...this.ensure(relay).values()].map((j) => parseNostrEvent(j)!);
  }

  async publish(eventJson: string, relayUrl: string): Promise<string> {
    if (this.failPublish.has(relayUrl)) throw new Error("publish failed: offline");
    const ev = parseNostrEvent(eventJson);
    if (!ev || !ev.id) throw new Error("bad event");
    this.publishLog.push({ relay: relayUrl, json: eventJson });
    const store = this.ensure(relayUrl);
    const existed = store.has(ev.id);
    store.set(ev.id, eventJson);
    if (existed) throw new Error("duplicate: already have this event");
    return ev.id;
  }

  async fetch(filterJson: string, relayUrl: string): Promise<string[]> {
    if (this.failFetch.has(relayUrl)) throw new Error("fetch failed: offline");
    const filter = JSON.parse(filterJson) as Record<string, unknown>;
    const out: string[] = [];
    for (const json of this.ensure(relayUrl).values()) {
      const ev = parseNostrEvent(json)!;
      if (Array.isArray(filter.kinds) && !(filter.kinds as number[]).includes(ev.kind)) continue;
      if (Array.isArray(filter.authors) && !(filter.authors as string[]).includes(ev.pubkey)) continue;
      let ok = true;
      for (const [k, v] of Object.entries(filter)) {
        if (!k.startsWith("#") || !Array.isArray(v)) continue;
        const tagName = k.slice(1);
        if (!ev.tags.some((t) => t[0] === tagName && (v as string[]).includes(t[1]))) ok = false;
      }
      if (ok) out.push(json);
    }
    if (typeof filter.limit === "number") return out.slice(0, filter.limit);
    return out;
  }
}

async function makeEngine(prefix: string, relay: FakeRelay, opts: { now?: () => number; relays?: string[]; configure?: boolean; discoveryConfig?: any } = {}) {
  const store = await MarkdownCityStore.open(dbName(prefix));
  let clock = opts.now ? opts.now() : 1_700_000_000_000;
  const now = opts.now ?? (() => clock);
  const engine = await SyncEngine.create(store, PRIV, { now, discoveryConfig: opts.discoveryConfig });
  if (opts.configure !== false) {
    const relays = opts.relays ?? ["wss://relay.test"];
    await engine.setRelayEntries(relays.map((u) => ({ url: u, read: true, write: true })));
  }
  return { store, engine, setClock: (v: number) => { clock = v; } };
}

describe("sync engine cross-device", () => {
  it("publishes, fetches, converges edits and deletes, and reports resurrection", async () => {
    const relay = new FakeRelay();
    let clockA = 1_700_000_000_000;
    let clockB = 1_700_000_000_000;
    const A = await makeEngine("a", relay, { now: () => clockA });
    const B = await makeEngine("b", relay, { now: () => clockB });

    const note = await A.engine.createNote("Groceries", "# List\n\n- milk", ["todo"]);
    let summary = await A.engine.sync(relay);
    expect(summary.published).toBe(1);
    expect(summary.pendingRemaining).toBe(0);
    expect(reachableRelayCount(summary)).toBe(1);

    summary = await B.engine.sync(relay);
    expect(summary.appliedOps).toBe(1);
    expect(summary.pendingRemaining).toBe(0);
    const bNotes = await B.store.listNotes();
    expect(bNotes).toHaveLength(1);
    expect(bNotes[0].id).toBe(note.id);
    expect(bNotes[0].body).toBe("# List\n\n- milk");
    expect(bNotes[0].win_op_id).toBe(note.win_op_id);

    clockB += 1000;
    await B.engine.updateNote(note.id, "Groceries", "# List\n\n- milk\n- eggs", ["todo", "food"]);
    await B.engine.sync(relay);
    await A.engine.sync(relay);
    expect((await A.store.getNote(note.id))?.body).toBe("# List\n\n- milk\n- eggs");
    expect((await A.store.getNote(note.id))?.tags).toEqual(["todo", "food"]);

    // A deletes while B has an offline newer edit queued
    clockB += 3000;
    await B.engine.updateNote(note.id, "Groceries", "# List\n\n- milk\n- eggs\n- bread", ["todo", "food"]);
    clockA += 1000;
    await A.engine.deleteNote(note.id);
    await A.engine.sync(relay);
    expect(await A.store.listNotes()).toEqual([]);

    // B syncs: local newer put stays winning; delete op is ingested
    summary = await B.engine.sync(relay);
    expect(summary.appliedOps).toBe(1);
    expect(summary.resurrectedTitles).toEqual([]);
    expect((await B.store.getNote(note.id))?.deleted).toBe(false);

    // A syncs: receives B's newer put and reports resurrection
    summary = await A.engine.sync(relay);
    expect(summary.appliedOps).toBe(1);
    expect(summary.resurrectedTitles).toEqual(["Groceries"]);
    const aNote = await A.store.getNote(note.id);
    const bNote = await B.store.getNote(note.id);
    expect(aNote).toEqual(bNote);
    expect(aNote?.body).toBe("# List\n\n- milk\n- eggs\n- bread");
    await A.store.close();
    await B.store.close();
  });

  it("keeps pending wraps byte-identical until acked and reports per-relay failures", async () => {
    const relay = new FakeRelay();
    const A = await makeEngine("pending", relay, { relays: ["wss://good.test", "wss://bad.test"] });
    relay.failPublish.add("wss://bad.test");
    const note = await A.engine.createNote("Pending", "body", []);
    let summary = await A.engine.sync(relay);
    expect(summary.published).toBe(1);
    expect(summary.pendingRemaining).toBe(0);
    const statuses = new Map(summary.relays.map((r) => [r.relay, r]));
    expect(statuses.get("wss://good.test")?.publishSuccesses).toBeGreaterThan(0);
    expect(statuses.get("wss://bad.test")?.publishErrors.length).toBeGreaterThan(0);

    // a single failing relay keeps the wrap pending and byte-identical across retries
    const B = await makeEngine("pending2", relay, { relays: ["wss://bad.test"] });
    const note2 = await B.engine.createNote("Pending2", "body", []);
    const first = await B.engine.sync(relay);
    expect(first.published).toBe(0);
    expect(first.pendingRemaining).toBe(1);
    const pending1 = await B.store.pendingOutbox();
    expect(pending1).toHaveLength(1);
    await B.engine.sync(relay);
    const pending2 = await B.store.pendingOutbox();
    expect(pending2[0].wrap_json).toBe(pending1[0].wrap_json);
    expect(pending2[0].wrap_event_id).toBe(pending1[0].wrap_event_id);
    relay.failPublish.delete("wss://bad.test");
    const final = await B.engine.sync(relay);
    expect(final.published).toBe(1);
    expect(final.pendingRemaining).toBe(0);
    expect(relay.eventsFor("wss://bad.test").some((e) => e.kind === 1059)).toBe(true);
    expect(note.id).not.toBe(note2.id);
    await A.store.close();
    await B.store.close();
  });

  it("ingests mc2 sidecars, shows matching metadata, hides stale metadata, and rescan is idempotent", async () => {
    const relay = new FakeRelay();
    let clockA = 1_700_000_000_000;
    let clockB = 1_700_000_000_000;
    const A = await makeEngine("meta-a", relay, { now: () => clockA });
    const B = await makeEngine("meta-b", relay, { now: () => clockB });
    const note = await A.engine.createNote("Groceries", "# List\n\n- milk", ["todo"]);
    await A.engine.sync(relay);
    await B.engine.sync(relay);

    await A.engine.setMetaSharing(true);
    const sidecar = await A.engine.publishSidecar(note.id, "  Grocery list: milk.  ", ["milk", "milk", " shopping "], "model#1");
    expect(sidecar.summary).toBe("Grocery list: milk.");
    expect(sidecar.keywords).toEqual(["milk", "shopping"]);
    const pending = await A.store.pendingOutbox();
    expect(pending[0].kind).toBe("sidecar");
    clockA += 100;
    const summaryA = await A.engine.sync(relay);
    expect(summaryA.published).toBe(1);

    const beforeB = await B.store.getNote(note.id);
    const summaryB = await B.engine.sync(relay);
    expect(summaryB.appliedMeta).toBe(1);
    expect(summaryB.appliedOps).toBe(0);
    expect(await B.store.getNote(note.id)).toEqual(beforeB);
    const shown = await B.store.displaySidecar(note.id);
    expect(shown?.summary).toBe("Grocery list: milk.");
    expect(shown?.op_id).toBe(sidecar.op_id);

    // editing hides stale sidecar
    clockB += 500;
    await B.engine.updateNote(note.id, "Groceries", "# List\n\n- milk\n- eggs", ["todo"]);
    expect(await B.store.displaySidecar(note.id)).toBeNull();
    // rescan re-ingests everything idempotently
    const notesBefore = await B.store.listNotes();
    await B.engine.rescanHistory();
    const rescan = await B.engine.sync(relay);
    expect(rescan.appliedOps).toBe(0);
    expect(rescan.resurrectedTitles).toEqual([]);
    expect(await B.store.listNotes()).toEqual(notesBefore);
    expect(await B.store.allSidecars(note.id)).toHaveLength(1);
    await A.store.close();
    await B.store.close();
  });

  it("defers unknown v-tags without poisoning processed_events and marks known-schema invalid wraps", async () => {
    const relay = new FakeRelay();
    const A = await makeEngine("unsupported", relay);
    const wrapPriv = hexToBytes(vectors.keys[1].priv_hex)!; // valid key for ephemeral wrap
    const unknownRumor = makeUnsignedRumor(PUB, 1700, [["d", "note:unknown"], ["v", "mc9"]], "{}");
    const seal1 = makeSeal(unknownRumor.json, PRIV, PUB, 1700, new Uint8Array(32).fill(7));
    const wrap1 = makeWrap(signedEventJSON(seal1), PUB, wrapPriv, 1699, new Uint8Array(32).fill(8));
    relay.addEvent("wss://relay.test", wrap1);
    const unknownId = wrap1.id!;

    const badRumor = makeUnsignedRumor(PUB, 1700, [["d", "note:unknown"], ["v", "mc1"]], "{}");
    const seal2 = makeSeal(badRumor.json, PRIV, PUB, 1701, new Uint8Array(32).fill(9));
    const wrap2 = makeWrap(signedEventJSON(seal2), PUB, wrapPriv, 1701, new Uint8Array(32).fill(10));
    relay.addEvent("wss://relay.test", wrap2);
    const badId = wrap2.id!;

    let summary = await A.engine.sync(relay);
    expect(summary.fetchedEvents).toBe(2);
    expect(summary.invalid).toBe(1);
    expect(await A.store.isProcessed(badId)).toBe(true);
    expect(await A.store.isProcessed(unknownId)).toBe(false);
    // second sync re-downloads unknown wrap but the bad one is deduped by processed_events
    summary = await A.engine.sync(relay);
    expect(summary.invalid).toBe(0);
    expect(summary.duplicates).toBe(1);
    expect(await A.store.isProcessed(unknownId)).toBe(false);
    await A.store.close();
  });

  it("NIP-65: adopts newer remote list and keeps dirty local list on top", async () => {
    const relay = new FakeRelay();
    let clockA = 1_700_000_000_000;
    const A = await makeEngine("nip65-a", relay, { now: () => clockA, relays: ["wss://relay-a.test"] });
    await A.engine.sync(relay);
    const metaEvents = relay.eventsFor("wss://relay-a.test").filter((e) => e.kind === 10002);
    expect(metaEvents).toHaveLength(1);
    expect(metaEvents[0].tags).toEqual([["r", "wss://relay-a.test"]]);

    const B = await makeEngine("nip65-b", relay, { now: () => clockA + 5000, relays: ["wss://relay-a.test"] });
    // mark B clean so it adopts remote metadata
    await B.store.setSetting("relay_list_dirty", "0");
    await B.store.setSetting("relay_list_last_seen_at", "0");
    await B.store.setSetting("relay_list_updated_at", "0");
    await B.engine.sync(relay);
    expect(B.engine.relayEntries).toEqual([{ url: "wss://relay-a.test", read: true, write: true }]);
    expect(await B.store.getSetting("relay_list_dirty")).toBe("0");

    // Dirty local edit with updated_at/1000 >= remote.created_at wins and publishes
    clockA += 10000;
    await B.engine.setRelayEntries([
      { url: "wss://relay-a.test", read: true, write: true },
      { url: "wss://relay-b.test", read: true, write: false },
    ]);
    await B.engine.sync(relay);
    const latest = relay.eventsFor("wss://relay-a.test").filter((e) => e.kind === 10002).sort((a, b) => b.created_at - a.created_at)[0];
    expect(latest.tags).toEqual([["r", "wss://relay-a.test"], ["r", "wss://relay-b.test", "read"]]);
    expect(await B.store.getSetting("relay_list_dirty")).toBe("0");
    await A.store.close();
    await B.store.close();
  });

  it("NIP-65: a newer thinner remote relay list never drops local relays and is republished merged", async () => {
    const relay = new FakeRelay();
    const localUrls = ["wss://local1.test", "wss://local2.test", "wss://local3.test", "wss://local4.test"];
    const A = await makeEngine("nip65-thin", relay, { relays: localUrls });
    const thin = makeSignedRelayListEvent([{ url: "wss://remote.test", read: true, write: true }], PRIV, PUB, 1_700_000_100);
    relay.addEvent("wss://local1.test", thin);
    await A.engine.sync(relay);
    const expected = ["wss://remote.test", ...localUrls];
    expect(A.engine.relayEntries).toEqual(expected.map((url) => ({ url, read: true, write: true })));
    expect(await A.store.getSetting("relay_list_dirty")).toBe("0");
    const latest = relay
      .eventsFor("wss://local1.test")
      .filter((e) => e.kind === 10002)
      .sort((a, b) => b.created_at - a.created_at)[0];
    expect(latest.tags).toEqual(expected.map((url) => ["r", url]));
    expect(latest.created_at).toBe(1_700_000_101);
    await A.store.close();
  });

  it("health hysteresis only counts failures when a healthy quorum exists", async () => {
    const relay = new FakeRelay();
    // total 3, healthy 1 < quorum 2 -> no counted failures
    const A = await makeEngine("health", relay, { relays: ["wss://r1.test", "wss://r2.test", "wss://r3.test"] });
    relay.failFetch.add("wss://r1.test");
    relay.failFetch.add("wss://r2.test");
    relay.failPublish.add("wss://r1.test");
    relay.failPublish.add("wss://r2.test");
    await A.engine.sync(relay);
    let health = JSON.parse((await A.store.getSetting("relay_health")) || "[]") as any[];
    const h1 = health.find((h) => h.url === "wss://r1.test");
    expect(h1?.consecutiveFailures ?? 0).toBe(0);

    // total 2, healthy 1 >= quorum 1 -> counted failures and fresh discovery eligibility
    const B = await makeEngine("health2", relay, { relays: ["wss://ok.test", "wss://bad.test"] });
    relay.failFetch.add("wss://bad.test");
    relay.failPublish.add("wss://bad.test");
    await B.engine.sync(relay);
    health = JSON.parse((await B.store.getSetting("relay_health")) || "[]") as any[];
    const hb = health.find((h) => h.url === "wss://bad.test");
    expect(hb.consecutiveFailures).toBe(1);
    expect(hb.firstFailureAt).toBeGreaterThan(0);
    await A.store.close();
    await B.store.close();
  });

  it("Blossom 10063: publishes on Sync, stays clean, and avoids duplicate events", async () => {
    const relay = new FakeRelay();
    const A = await makeEngine("media-publish", relay);
    await A.engine.setMediaServers(["https://b.example", "https://a.example"]);
    expect(await A.store.getSetting("media_list_dirty")).toBe("1");
    await A.engine.sync(relay);
    const events = relay.eventsFor("wss://relay.test").filter((e) => e.kind === 10063);
    expect(events).toHaveLength(1);
    expect(events[0].tags).toEqual([
      ["server", "https://b.example"],
      ["server", "https://a.example"],
    ]);
    expect(events[0].content).toBe("");
    expect(await A.store.getSetting("media_list_dirty")).toBe("0");
    expect(await A.store.getSetting("media_list_last_synced_at")).toBe("1700000000000");
    await A.engine.sync(relay);
    expect(relay.eventsFor("wss://relay.test").filter((e) => e.kind === 10063)).toHaveLength(1);
    await A.store.close();
  });

  it("Blossom 10063: clearing the list publishes nothing and does not re-import a stale remote list", async () => {
    const relay = new FakeRelay();
    const A = await makeEngine("media-clear", relay);
    const stale = makeSignedServerListEvent(["https://stale.example"], PRIV, PUB, 100, { allowLoopback: true });
    relay.addEvent("wss://relay.test", stale);
    await A.engine.setMediaServers([]);
    expect(await A.store.getSetting("media_list_dirty")).toBe("0");
    await A.engine.sync(relay);
    expect(await A.engine.readMediaServers()).toEqual([]);
    const publishedMedia = relay.publishLog
      .map((entry) => parseNostrEvent(entry.json))
      .filter((event) => event?.kind === 10063);
    expect(publishedMedia).toHaveLength(0);
    await A.store.close();
  });

  it("Blossom 10063: adopts a newer remote list from another device", async () => {
    const relay = new FakeRelay();
    const A = await makeEngine("media-a", relay);
    await A.engine.setMediaServers(["https://x.example", "https://y.example"]);
    await A.engine.sync(relay);
    const B = await makeEngine("media-b", relay);
    await B.engine.sync(relay);
    expect(await B.engine.readMediaServers()).toEqual(["https://x.example", "https://y.example"]);
    expect(await B.store.getSetting("media_list_dirty")).toBe("0");
    await B.engine.setMediaServers(["https://z.example", "https://x.example"]);
    await B.engine.sync(relay);
    await A.engine.sync(relay);
    expect(await A.engine.readMediaServers()).toEqual(["https://z.example", "https://x.example"]);
    expect(await A.store.getSetting("media_list_dirty")).toBe("0");
    await A.store.close();
    await B.store.close();
  });

  it("Blossom 10063: a newer thinner remote list never drops local servers and is republished merged", async () => {
    const relay = new FakeRelay();
    const A = await makeEngine("media-thin", relay);
    const local = ["https://local1.example", "https://local2.example", "https://local3.example", "https://local4.example"];
    await A.engine.setMediaServers(local);
    const thin = makeSignedServerListEvent(["https://remote.example"], PRIV, PUB, 1_700_000_100, { allowLoopback: true });
    relay.addEvent("wss://relay.test", thin);
    await A.engine.sync(relay);
    const expected = ["https://remote.example", ...local];
    expect(await A.engine.readMediaServers()).toEqual(expected);
    expect(await A.store.getSetting("media_list_dirty")).toBe("0");
    const latest = relay
      .eventsFor("wss://relay.test")
      .filter((e) => e.kind === 10063)
      .sort((a, b) => b.created_at - a.created_at)[0];
    expect(latest.tags).toEqual(expected.map((server) => ["server", server]));
    expect(latest.created_at).toBe(1_700_000_101);
    await A.store.close();
  });

  it("Blossom 10063: dirty local list newer than the remote list wins and republishes", async () => {
    const relay = new FakeRelay();
    const A = await makeEngine("media-local-wins", relay);
    const oldRemote = makeSignedServerListEvent(["https://old.example"], PRIV, PUB, 1_600_000_000, { allowLoopback: true });
    relay.addEvent("wss://relay.test", oldRemote);
    await A.engine.setMediaServers(["https://new.example"]);
    await A.engine.sync(relay);
    expect(await A.engine.readMediaServers()).toEqual(["https://new.example"]);
    expect(await A.store.getSetting("media_list_dirty")).toBe("0");
    const latest = relay
      .eventsFor("wss://relay.test")
      .filter((e) => e.kind === 10063)
      .sort((a, b) => b.created_at - a.created_at)[0];
    expect(latest.tags).toEqual([["server", "https://new.example"]]);
    await A.store.close();
  });

  it("Blossom 10063: rejects invalid server URLs and validates list bounds", async () => {
    const relay = new FakeRelay();
    const A = await makeEngine("media-validate", relay);
    await expect(A.engine.setMediaServers(["http://blossom.example"])).rejects.toThrow(/Invalid Blossom server URL/);
    await expect(
      A.engine.setMediaServers(Array.from({ length: 17 }, (_, i) => "https://s" + i + ".example")),
    ).rejects.toThrow(/At most 16/);
    await A.engine.setMediaServers(["https://ok.example", "https://ok.example"]);
    expect(await A.engine.readMediaServers()).toEqual(["https://ok.example"]);
    await A.store.close();
  });
});
