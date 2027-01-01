import { openWrap, createWrap, createSidecarWrap, makeRumor, makeSidecarRumor } from "../giftwrap";
import { parseNostrEvent, signedEventJSON, verifyEvent } from "../event";
import { isValidPrivateKey, publicKeyXOnly, randomOpId, randomUUID } from "../hex";
import { identityPublicKeyHex, npubEncode, nsecEncode } from "../identity";
import { makeDeleteOperation, makePutOperation, parseOperation } from "../op";
import { normalizeSummary, normalizeKeywords, normalizeModel, contentHash as sidecarContentHash } from "../sidecar";
import {
  DEFAULT_RELAYS,
  type IngestOutcome,
  type Note,
  type NostrEvent,
  type Operation,
  type RelayEntry,
  type RelayHealth,
  type RelayReplacement,
  type RelayStatus,
  type Sidecar,
  type SyncSummary,
} from "../types";
import {
  entriesFromURLs,
  entriesToSpecs,
  isValidRelayURL,
  normalizeEntries,
  normalizeRelayURL,
  parseEntrySpec,
  parseRelayLines,
  relayEntriesText,
  validateSecureRelays,
} from "../relay";
import { makeSignedRelayListEvent, NIP65_KIND, parseRelayListEntries, relayListTags } from "../model/nip65";
import {
  BLOSSOM_KIND_SERVER_LIST,
  makeSignedServerListEvent,
  normalizeBlossomServerList,
  normalizeBlossomServerURL,
  parseServerListEvent,
} from "../public/blossom";
import { DEFAULT_DISCOVERY_CONFIG, selectRelayCandidates, type RelayDiscoveryConfig } from "../model/nip66";
import type { MarkdownCityStore } from "../store/store";
import { RelayClient, type RelayTransport } from "./relayClient";

export interface SyncEngineOptions {
  now?: () => number;
  discoveryConfig?: RelayDiscoveryConfig;
  allowLoopbackBlossom?: boolean;
}

export class SyncEngine {
  public readonly store: MarkdownCityStore;
  public readonly identityPriv: Uint8Array;
  public readonly identityPubHex: string;
  public readonly deviceId: string;
  public relayEntries: RelayEntry[];
  public readonly discoveryConfig: RelayDiscoveryConfig;
  public readonly allowLoopbackBlossom: boolean;
  public now: () => number;
  private relayHealth: Map<string, RelayHealth> = new Map();

  private constructor(store: MarkdownCityStore, identityPriv: Uint8Array, deviceId: string, relayEntries: RelayEntry[], options: SyncEngineOptions) {
    this.store = store;
    this.identityPriv = identityPriv;
    this.identityPubHex = identityPublicKeyHex(identityPriv);
    this.deviceId = deviceId;
    this.relayEntries = relayEntries;
    this.discoveryConfig = options.discoveryConfig ?? DEFAULT_DISCOVERY_CONFIG;
    this.allowLoopbackBlossom = options.allowLoopbackBlossom === true;
    this.now = options.now ?? (() => Date.now());
  }

  static async create(store: MarkdownCityStore, identityPriv: Uint8Array, options: SyncEngineOptions = {}): Promise<SyncEngine> {
    if (!isValidPrivateKey(identityPriv)) throw new Error("invalid identity private key");
    const now = options.now ?? (() => Date.now());
    let deviceId = await store.getSetting("device_id");
    if (!deviceId) {
      deviceId = randomUUID();
      await store.setSetting("device_id", deviceId);
    }

    const storedUrls: string[] = [];
    const seen = new Set<string>();
    const rawRelays = await store.getSetting("relays");
    if (rawRelays) {
      try {
        const arr = JSON.parse(rawRelays);
        if (Array.isArray(arr)) {
          for (const raw of arr) {
            if (typeof raw !== "string") continue;
            const s = raw.trim();
            if (isValidRelayURL(s) && !seen.has(normalizeRelayURL(s))) {
              seen.add(normalizeRelayURL(s));
              storedUrls.push(s);
            }
          }
        }
      } catch {
        /* ignore corrupt setting; falls back to defaults */
      }
    }
    const roleByKey = new Map<string, { read: boolean; write: boolean }>();
    const rawEntries = await store.getSetting("relay_entries");
    if (rawEntries) {
      try {
        const arr = JSON.parse(rawEntries);
        if (Array.isArray(arr)) {
          for (const spec of arr) {
            if (typeof spec !== "string") continue;
            try {
              const entry = parseEntrySpec(spec);
              roleByKey.set(normalizeRelayURL(entry.url), { read: entry.read, write: entry.write });
            } catch {
              /* skip invalid legacy entry */
            }
          }
        }
      } catch {
        /* ignore corrupt role settings */
      }
    }
    let loadedEntries: RelayEntry[];
    let resetToDefaults: boolean;
    if (storedUrls.length === 0) {
      loadedEntries = entriesFromURLs([...DEFAULT_RELAYS]);
      resetToDefaults = true;
    } else {
      loadedEntries = storedUrls.map((url) => {
        const roles = roleByKey.get(normalizeRelayURL(url)) ?? { read: true, write: true };
        return { url, read: roles.read, write: roles.write };
      });
      if (!loadedEntries.some((e) => e.write)) {
        loadedEntries = loadedEntries.map((e) => ({ ...e, read: true, write: true }));
      }
      resetToDefaults = false;
    }
    const sanitized = JSON.stringify(loadedEntries.map((e) => e.url));
    const specsJson = JSON.stringify(entriesToSpecs(loadedEntries));
    if (resetToDefaults) {
      await store.setSetting("relays", sanitized);
      await store.setSetting("relay_entries", specsJson);
    } else {
      if ((await store.getSetting("relays")) !== sanitized) await store.setSetting("relays", sanitized);
      if ((await store.getSetting("relay_entries")) !== specsJson) await store.setSetting("relay_entries", specsJson);
    }

    const existingDirty = await store.getSetting("relay_list_dirty");
    if (existingDirty === undefined || resetToDefaults) {
      await store.setSetting("relay_list_dirty", "1");
      await store.setSetting("relay_list_updated_at", String(now()));
      await store.setSetting("relay_list_pending_event", "");
    } else if (existingDirty === "1") {
      if ((await store.getSetting("relay_list_updated_at")) === undefined) {
        await store.setSetting("relay_list_updated_at", String(now()));
      }
    }

    const engine = new SyncEngine(store, identityPriv, deviceId, loadedEntries, { ...options, now });
    await engine.loadHealth();
    if ((await store.getSetting("mc2_rescan_v1")) === undefined) {
      await store.clearProcessedEvents();
      await store.setSetting("mc2_rescan_v1", "1");
    }
    return engine;
  }

  get npub(): string {
    return npubEncode(publicKeyXOnly(this.identityPriv));
  }

  get nsec(): string {
    return nsecEncode(this.identityPriv);
  }

  get relayText(): string {
    return relayEntriesText(this.relayEntries);
  }

  async isRelayListDirty(): Promise<boolean> {
    return (await this.store.getSetting("relay_list_dirty")) === "1";
  }

  private async settingString(key: string): Promise<string | undefined> {
    return this.store.getSetting(key);
  }

  private async settingInt(key: string): Promise<number> {
    const raw = await this.store.getSetting(key);
    if (!raw) return 0;
    const n = Number(raw);
    return Number.isFinite(n) ? Math.trunc(n) : 0;
  }

  // MARK: relays

  private async persistEntries(entries: RelayEntry[]): Promise<void> {
    await this.store.setSetting("relays", JSON.stringify(entries.map((e) => e.url)));
    await this.store.setSetting("relay_entries", JSON.stringify(entriesToSpecs(entries)));
  }

  private async markRelayListDirty(): Promise<void> {
    await this.store.setSetting("relay_list_dirty", "1");
    await this.store.setSetting("relay_list_updated_at", String(this.now()));
    await this.store.setSetting("relay_list_pending_event", "");
  }

  async setRelayEntries(rawEntries: RelayEntry[], markListDirty: boolean = true, secureOnly: boolean = false): Promise<void> {
    const cleaned = normalizeEntries(rawEntries);
    if (secureOnly) validateSecureRelays(cleaned);
    this.relayEntries = cleaned;
    await this.persistEntries(cleaned);
    this.pruneHealth();
    await this.saveHealth();
    if (markListDirty) await this.markRelayListDirty();
  }

  async setRelayText(text: string, secureOnly: boolean = false): Promise<void> {
    const entries = parseRelayLines(text);
    await this.setRelayEntries(entries, true, secureOnly);
  }

  async resetRelays(secureOnly: boolean = false): Promise<void> {
    await this.setRelayEntries(entriesFromURLs([...DEFAULT_RELAYS]), true, secureOnly);
  }

  // MARK: Blossom media servers (BUD-03 kind 10063)

  async readMediaServers(): Promise<string[]> {
    const raw = await this.store.getSetting("media_servers");
    if (!raw) return [];
    try {
      const arr = JSON.parse(raw);
      if (!Array.isArray(arr)) return [];
      return normalizeBlossomServerList(
        arr.filter((item): item is string => typeof item === "string"),
        { allowLoopback: this.allowLoopbackBlossom },
      );
    } catch {
      return [];
    }
  }

  async setMediaServers(servers: readonly string[]): Promise<string[]> {
    const cleaned: string[] = [];
    for (const raw of servers) {
      if (typeof raw !== "string") throw new Error("Invalid Blossom server URL.");
      const trimmed = raw.trim();
      if (!trimmed) continue;
      const normalized = normalizeBlossomServerURL(trimmed, { allowLoopback: this.allowLoopbackBlossom });
      if (!normalized) {
        throw new Error("Invalid Blossom server URL: " + trimmed + ". Use a secure HTTPS server address (plain HTTP is only accepted for loopback local testing).");
      }
      if (!cleaned.includes(normalized)) cleaned.push(normalized);
      if (cleaned.length > 16) throw new Error("At most 16 Blossom media servers are supported.");
    }
    const nowMs = this.now();
    await this.store.setSetting("media_servers", JSON.stringify(cleaned));
    await this.store.setSetting("media_list_updated_at", String(nowMs));
    await this.store.setSetting("media_list_pending_event", "");
    if (cleaned.length === 0) {
      // Clearing the local list does not publish an empty kind-10063 event; mark the remote
      // list as seen so a stale remote list is not immediately re-imported.
      await this.store.setSetting("media_list_dirty", "0");
      const existingSeen = await this.settingInt("media_list_last_seen_at");
      await this.store.setSetting("media_list_last_seen_at", String(Math.max(existingSeen, Math.floor(nowMs / 1000))));
    } else {
      await this.store.setSetting("media_list_dirty", "1");
    }
    return cleaned;
  }

  private async syncMediaListMetadata(client: RelayTransport, nowMs: number): Promise<void> {
    const entries = [...this.relayEntries];
    const localList = await this.readMediaServers();
    const filter = JSON.stringify({ kinds: [BLOSSOM_KIND_SERVER_LIST], authors: [this.identityPubHex], limit: 5 });
    const batches = await Promise.all(
      entries.map(async (entry) => {
        try {
          return await client.fetch(filter, entry.url);
        } catch {
          return [] as string[];
        }
      }),
    );
    let best: NostrEvent | null = null;
    const seenIds = new Set<string>();
    for (const batch of batches) {
      for (const raw of batch) {
        const ev = parseNostrEvent(raw);
        if (!ev || ev.kind !== BLOSSOM_KIND_SERVER_LIST || ev.pubkey !== this.identityPubHex || !verifyEvent(ev) || !ev.id) continue;
        if (seenIds.has(ev.id)) continue;
        seenIds.add(ev.id);
        if (!best) {
          best = ev;
        } else if (ev.created_at > best.created_at || (ev.created_at === best.created_at && ev.id < (best.id ?? ""))) {
          best = ev;
        }
      }
    }
    let dirty = (await this.store.getSetting("media_list_dirty")) === "1";
    let lastSeenAt = await this.settingInt("media_list_last_seen_at");
    let lastSeenId = (await this.settingString("media_list_last_seen_id")) ?? "";
    const updatedAtMs = await this.settingInt("media_list_updated_at");
    let currentList = localList;
    if (best && best.id) {
      const remote = best;
      const remoteId = remote.id!;
      const beats = remote.created_at > lastSeenAt || (remote.created_at === lastSeenAt && (lastSeenId === "" || remoteId < lastSeenId));
      if (beats) {
        const remoteList = parseServerListEvent(remote, { allowLoopback: this.allowLoopbackBlossom }) ?? [];
        const localWins = dirty && Math.floor(updatedAtMs / 1000) >= remote.created_at;
        if (localWins) {
          lastSeenAt = remote.created_at;
          lastSeenId = remoteId;
          const pendingRaw = await this.store.getSetting("media_list_pending_event");
          if (pendingRaw) {
            const pending = parseNostrEvent(pendingRaw);
            if (pending && pending.created_at <= remote.created_at) {
              await this.store.setSetting("media_list_pending_event", "");
            }
          }
        } else if (currentList.length > 0 && remoteList.length < currentList.length) {
          // Thin list never overwrites a fuller one: keep the union in remote priority order and
          // mark the merged list for publication on this Sync.
          const merged: string[] = [...remoteList];
          for (const server of currentList) {
            if (!merged.includes(server)) merged.push(server);
          }
          currentList = normalizeBlossomServerList(merged, { allowLoopback: this.allowLoopbackBlossom });
          await this.store.setSetting("media_servers", JSON.stringify(currentList));
          await this.store.setSetting("media_list_dirty", "1");
          await this.store.setSetting("media_list_updated_at", String(nowMs));
          await this.store.setSetting("media_list_pending_event", "");
          dirty = true;
          lastSeenAt = remote.created_at;
          lastSeenId = remoteId;
        } else {
          currentList = remoteList;
          await this.store.setSetting("media_servers", JSON.stringify(currentList));
          await this.store.setSetting("media_list_dirty", "0");
          await this.store.setSetting("media_list_pending_event", "");
          await this.store.setSetting("media_list_updated_at", String(remote.created_at * 1000));
          dirty = false;
          lastSeenAt = remote.created_at;
          lastSeenId = remoteId;
        }
      }
    }
    await this.store.setSetting("media_list_last_seen_at", String(lastSeenAt));
    await this.store.setSetting("media_list_last_seen_id", lastSeenId);
    if (!dirty) return;
    if (currentList.length === 0) {
      await this.store.setSetting("media_list_dirty", "0");
      await this.store.setSetting("media_list_pending_event", "");
      return;
    }
    const lastPublishedAt = await this.settingInt("media_list_last_published_at");
    const nowSec = Math.floor(nowMs / 1000);
    let pendingEvent: NostrEvent | null = null;
    const pendingRaw = await this.store.getSetting("media_list_pending_event");
    if (pendingRaw) {
      const ev = parseNostrEvent(pendingRaw);
      const pendingList = ev ? parseServerListEvent(ev, { allowLoopback: this.allowLoopbackBlossom }) : null;
      if (
        ev &&
        ev.kind === BLOSSOM_KIND_SERVER_LIST &&
        ev.pubkey === this.identityPubHex &&
        verifyEvent(ev) &&
        ev.created_at > lastSeenAt &&
        ev.created_at > lastPublishedAt &&
        pendingList !== null &&
        JSON.stringify(pendingList) === JSON.stringify(currentList)
      ) {
        pendingEvent = ev;
      }
    }
    if (!pendingEvent) {
      const createdAt = Math.max(nowSec, Math.max(lastSeenAt, lastPublishedAt) + 1);
      let ev: NostrEvent;
      try {
        ev = makeSignedServerListEvent(currentList, this.identityPriv, this.identityPubHex, createdAt, { allowLoopback: this.allowLoopbackBlossom });
      } catch {
        return;
      }
      pendingEvent = ev;
      await this.store.setSetting("media_list_pending_event", signedEventJSON(ev));
    }
    const event = pendingEvent;
    const eventId = event.id;
    if (!eventId) return;
    const writeRelays = this.relayEntries.filter((e) => e.write).map((e) => e.url);
    if (writeRelays.length === 0) return;
    const eventJson = signedEventJSON(event);
    let acked = false;
    await Promise.all(
      writeRelays.map(async (relay) => {
        try {
          await client.publish(eventJson, relay);
          acked = true;
        } catch {
          /* per-relay metadata publish failures are non-fatal */
        }
      }),
    );
    if (acked) {
      await this.store.setSetting("media_list_dirty", "0");
      await this.store.setSetting("media_list_pending_event", "");
      await this.store.setSetting("media_list_last_published_at", String(event.created_at));
      await this.store.setSetting("media_list_last_seen_at", String(Math.max(lastSeenAt, event.created_at)));
      await this.store.setSetting("media_list_last_seen_id", eventId);
      await this.store.setSetting("media_list_last_synced_at", String(nowMs));
    }
  }

  relayHealthFor(url: string): RelayHealth | undefined {
    return this.relayHealth.get(normalizeRelayURL(url));
  }

  // MARK: health

  private async loadHealth(): Promise<void> {
    const loaded = new Map<string, RelayHealth>();
    const raw = await this.store.getSetting("relay_health");
    if (raw) {
      try {
        const arr = JSON.parse(raw);
        if (Array.isArray(arr)) {
          for (const obj of arr) {
            if (!obj || typeof obj !== "object") continue;
            const o = obj as Record<string, unknown>;
            if (typeof o.url !== "string") continue;
            const key = normalizeRelayURL(o.url);
            loaded.set(key, {
              url: key,
              consecutiveFailures: typeof o.consecutiveFailures === "number" ? Math.trunc(o.consecutiveFailures) : 0,
              firstFailureAt: typeof o.firstFailureAt === "number" ? o.firstFailureAt : null,
              lastFailureAt: typeof o.lastFailureAt === "number" ? o.lastFailureAt : null,
              lastSuccessAt: typeof o.lastSuccessAt === "number" ? o.lastSuccessAt : null,
            });
          }
        }
      } catch {
        /* ignore corrupt health */
      }
    }
    this.relayHealth = loaded;
    this.pruneHealth();
    await this.saveHealth();
  }

  private pruneHealth(): void {
    const keys = new Set(this.relayEntries.map((e) => normalizeRelayURL(e.url)));
    for (const key of [...this.relayHealth.keys()]) {
      if (!keys.has(key)) this.relayHealth.delete(key);
    }
  }

  private async saveHealth(): Promise<void> {
    const keys = new Set(this.relayEntries.map((e) => normalizeRelayURL(e.url)));
    const arr: RelayHealth[] = [];
    for (const key of [...this.relayHealth.keys()].sort()) {
      if (!keys.has(key)) continue;
      const h = this.relayHealth.get(key)!;
      arr.push({
        url: key,
        consecutiveFailures: h.consecutiveFailures,
        firstFailureAt: h.firstFailureAt ?? null,
        lastFailureAt: h.lastFailureAt ?? null,
        lastSuccessAt: h.lastSuccessAt ?? null,
      });
    }
    await this.store.setSetting("relay_health", JSON.stringify(arr));
  }

  private async updateRelayHealth(statuses: RelayStatus[], nowMs: number): Promise<void> {
    const total = statuses.length;
    if (total === 0) return;
    const reachable = (s: RelayStatus) => s.fetchOk || s.publishSuccesses > 0;
    const healthyCount = statuses.filter(reachable).length;
    const unreachableCount = total - healthyCount;
    let minHealthy: number;
    if (total <= 2) minHealthy = 1;
    else if (total === 3) minHealthy = 2;
    else minHealthy = Math.max(3, Math.floor((total * 2 + 2) / 3));
    const countFailures = unreachableCount > 0 && healthyCount >= minHealthy;
    for (const status of statuses) {
      const key = normalizeRelayURL(status.relay);
      const h = this.relayHealth.get(key) ?? { url: key, consecutiveFailures: 0, firstFailureAt: null, lastFailureAt: null, lastSuccessAt: null };
      if (reachable(status)) {
        h.consecutiveFailures = 0;
        h.firstFailureAt = null;
        h.lastSuccessAt = nowMs;
      } else if (countFailures) {
        if (h.consecutiveFailures === 0) h.firstFailureAt = nowMs;
        h.consecutiveFailures += 1;
        h.lastFailureAt = nowMs;
      }
      this.relayHealth.set(key, h);
    }
    this.pruneHealth();
    await this.saveHealth();
  }

  // MARK: local operations

  private async persistLocal(op: Operation): Promise<void> {
    const { event: rumor } = makeRumor(op, this.identityPubHex);
    if (!rumor.id) throw new Error("rumor id failed");
    const t = this.now();
    const wrap = createWrap(op, this.identityPriv, this.identityPubHex, t);
    if (!wrap.id) throw new Error("wrap id failed");
    await this.store.storeLocalOperation({
      op,
      rumorId: rumor.id,
      wrapEventId: wrap.id,
      wrapJson: signedEventJSON(wrap),
      nowMs: t,
    });
  }

  async createNote(title: string, body: string, tags: string[] = []): Promise<Note> {
    const t = this.now();
    const op = makePutOperation({
      id: randomUUID(),
      title,
      body,
      tags,
      createdAt: t,
      updatedAt: t,
      device: this.deviceId,
      opId: randomOpId(),
    });
    await this.persistLocal(op);
    const note = await this.store.getNote(op.id);
    if (!note) throw new Error("created note missing");
    return note;
  }

  async updateNote(id: string, title: string, body: string, tags: string[]): Promise<Note> {
    const existing = await this.store.getNote(id);
    if (!existing || existing.deleted) throw new Error("note not found: " + id);
    const t = Math.max(this.now(), existing.win_ts + 1);
    const op = makePutOperation({
      id,
      title,
      body,
      tags,
      createdAt: existing.created_at,
      updatedAt: t,
      device: this.deviceId,
      opId: randomOpId(),
    });
    await this.persistLocal(op);
    const note = await this.store.getNote(id);
    if (!note) throw new Error("updated note missing");
    return note;
  }

  async deleteNote(id: string): Promise<boolean> {
    const existing = await this.store.getNote(id);
    if (!existing || existing.deleted) return false;
    const t = Math.max(this.now(), existing.win_ts + 1);
    const op = makeDeleteOperation({ id, deletedAt: t, device: this.deviceId, opId: randomOpId() });
    await this.persistLocal(op);
    return true;
  }

  async listNotes(): Promise<Note[]> {
    return this.store.listNotes();
  }

  // MARK: mc2 sidecar gate and publishing

  async metaSharingEnabled(): Promise<boolean> {
    return (await this.store.getSetting("meta_sharing_enabled")) === "1";
  }

  async setMetaSharing(enabled: boolean): Promise<void> {
    await this.store.setSetting("meta_sharing_enabled", enabled ? "1" : "0");
  }

  async publishSidecar(noteId: string, summary: string, keywords: string[], model: string, generatedAt?: number): Promise<Sidecar> {
    if (!(await this.metaSharingEnabled())) {
      throw new Error("Sharing AI summaries is off. Enable it in Settings only after all syncing devices are updated to a build that supports Note Summary Sidecars.");
    }
    const note = await this.store.getNote(noteId);
    if (!note || note.deleted) throw new Error("note not found: " + noteId);
    const normSummary = normalizeSummary(summary);
    const normKeywords = normalizeKeywords(keywords);
    const normModel = normalizeModel(model);
    const hash = sidecarContentHash(note.title, note.body, note.tags);
    let t = generatedAt ?? this.now();
    const latest = await this.store.latestSidecarGeneratedAt(noteId, hash);
    if (latest !== null && t <= latest) t = latest + 1;
    const sidecar: Sidecar = {
      v: 2,
      op: "meta",
      id: noteId,
      content_hash: hash,
      summary: normSummary,
      keywords: normKeywords,
      model: normModel,
      generated_at: t,
      device: this.deviceId,
      op_id: randomOpId(),
    };
    const { event: rumor } = makeSidecarRumor(sidecar, this.identityPubHex);
    if (!rumor.id) throw new Error("rumor id failed");
    const stamp = this.now();
    const wrap = createSidecarWrap(sidecar, this.identityPriv, this.identityPubHex, stamp);
    if (!wrap.id) throw new Error("wrap id failed");
    await this.store.storeLocalSidecar({
      sidecar,
      rumorId: rumor.id,
      wrapEventId: wrap.id,
      wrapJson: signedEventJSON(wrap),
      nowMs: stamp,
    });
    return sidecar;
  }

  async rescanHistory(): Promise<void> {
    await this.store.clearProcessedEvents();
    await this.store.setSetting("mc2_rescan_v1", "1");
  }

  // MARK: ingest

  async ingest(wrap: NostrEvent): Promise<IngestOutcome> {
    const wid = wrap.id;
    if (!wid) return { kind: "invalid", reason: "event without id" };
    try {
      if (await this.store.isProcessed(wid)) return { kind: "duplicate" };
      const opened = openWrap(wrap, this.identityPriv);
      if (opened.kind === "unsupported") {
        return { kind: "unsupported", version: opened.version };
      }
      if (opened.kind === "operation") {
        const result = await this.store.commitIngestOperation({
          wrapEventId: wid,
          op: opened.op,
          rumorId: opened.rumorId,
          nowMs: this.now(),
        });
        if (result.outcome === "applied") {
          return { kind: "applied", noteId: result.noteId, op: result.op, resurrected: result.resurrected };
        }
        return { kind: "duplicate" };
      }
      const result = await this.store.commitIngestSidecar({
        wrapEventId: wid,
        sidecar: opened.sidecar,
        rumorId: opened.rumorId,
        nowMs: this.now(),
      });
      if (result.outcome === "applied") {
        return { kind: "appliedMeta", noteId: opened.sidecar.id, opId: opened.sidecar.op_id };
      }
      return { kind: "duplicate" };
    } catch (err) {
      await this.store.markProcessed(wid, this.now());
      return { kind: "invalid", reason: err instanceof Error ? err.message : String(err) };
    }
  }

  async ingestJSON(wrapJson: string): Promise<IngestOutcome> {
    const ev = parseNostrEvent(wrapJson);
    if (!ev) return { kind: "invalid", reason: "bad event json" };
    return this.ingest(ev);
  }

  // MARK: sync

  async loadLastSync(): Promise<SyncSummary | null> {
    return this.store.loadLastSync();
  }

  private wrapFilter(limit: number = 5000): string {
    return '{"kinds":[1059],"#p":[' + JSON.stringify(this.identityPubHex) + '],"limit":' + limit + "}";
  }

  private async discoverReplacementIfNeeded(client: RelayTransport, statuses: RelayStatus[], nowMs: number): Promise<RelayReplacement[]> {
    const replacements: RelayReplacement[] = [];
    if (this.discoveryConfig.maxReplacementsPerSync <= 0) return replacements;
    const statusByKey = new Map<string, RelayStatus>();
    for (const status of statuses) statusByKey.set(normalizeRelayURL(status.relay), status);
    const eligible: RelayEntry[] = [];
    for (const entry of this.relayEntries) {
      const key = normalizeRelayURL(entry.url);
      const status = statusByKey.get(key);
      if (!status || status.fetchOk || status.publishSuccesses > 0) continue;
      const h = this.relayHealth.get(key);
      if (!h) continue;
      if (h.consecutiveFailures < this.discoveryConfig.failureThreshold) continue;
      if (h.firstFailureAt == null) continue;
      if (nowMs - h.firstFailureAt < this.discoveryConfig.minFailureSpanMs) continue;
      eligible.push(entry);
    }
    if (eligible.length === 0) return replacements;
    if (this.discoveryConfig.discoveryCooldownMs > 0) {
      const last = await this.settingInt("relay_discovery_last_at");
      if (last > 0 && nowMs - last < this.discoveryConfig.discoveryCooldownMs) return replacements;
    }
    const healthySources = statuses.filter((s) => s.fetchOk || s.publishSuccesses > 0).map((s) => s.relay);
    const probeFilter = this.wrapFilter(1);
    for (const oldEntry of eligible) {
      if (replacements.length >= this.discoveryConfig.maxReplacementsPerSync) break;
      const oldKey = normalizeRelayURL(oldEntry.url);
      // Re-probe the old relay first; if it answers now the failure was transient.
      try {
        await client.fetch(probeFilter, oldEntry.url);
        const h = this.relayHealth.get(oldKey) ?? { url: oldKey, consecutiveFailures: 0, firstFailureAt: null, lastFailureAt: null, lastSuccessAt: null };
        h.consecutiveFailures = 0;
        h.firstFailureAt = null;
        h.lastSuccessAt = nowMs;
        this.relayHealth.set(oldKey, h);
        await this.saveHealth();
        continue;
      } catch {
        /* still unreachable */
      }
      await this.store.setSetting("relay_discovery_last_at", String(nowMs));
      if (healthySources.length === 0) continue;
      const monitorFilter = '{"kinds":[30166],"#N":["59"],"limit":500}';
      const batches = await Promise.all(
        healthySources.map(async (source) => {
          try {
            return await client.fetch(monitorFilter, source);
          } catch {
            return [] as string[];
          }
        }),
      );
      const events: NostrEvent[] = [];
      for (const batch of batches) {
        for (const raw of batch) {
          const ev = parseNostrEvent(raw);
          if (ev) events.push(ev);
        }
      }
      const existingKeys = new Set(this.relayEntries.map((e) => normalizeRelayURL(e.url)));
      const candidates = selectRelayCandidates(events, existingKeys, Math.floor(nowMs / 1000), this.discoveryConfig);
      if (candidates.length === 0) continue;
      for (const candidate of candidates) {
        try {
          await client.fetch(probeFilter, candidate.url);
        } catch {
          continue;
        }
        const newEntry: RelayEntry = { url: candidate.url, read: oldEntry.read, write: oldEntry.write };
        const idx = this.relayEntries.findIndex((e) => normalizeRelayURL(e.url) === oldKey);
        if (idx < 0) break;
        const updated = [...this.relayEntries];
        updated[idx] = newEntry;
        let cleaned: RelayEntry[];
        try {
          cleaned = normalizeEntries(updated);
        } catch {
          break;
        }
        this.relayEntries = cleaned;
        await this.persistEntries(cleaned);
        this.relayHealth.delete(oldKey);
        const newKey = normalizeRelayURL(newEntry.url);
        this.relayHealth.set(newKey, { url: newKey, consecutiveFailures: 0, firstFailureAt: null, lastFailureAt: null, lastSuccessAt: nowMs });
        this.pruneHealth();
        await this.saveHealth();
        await this.markRelayListDirty();
        await this.store.setSetting("relay_discovery_last_at", String(nowMs));
        replacements.push({ old: oldEntry.url, new: newEntry.url });
        break;
      }
    }
    return replacements;
  }

  private async syncRelayListMetadata(client: RelayTransport, nowMs: number): Promise<void> {
    const entries = [...this.relayEntries];
    const filter = '{"kinds":[10002],"authors":[' + JSON.stringify(this.identityPubHex) + '],"limit":5}';
    const batches = await Promise.all(
      entries.map(async (entry) => {
        try {
          return await client.fetch(filter, entry.url);
        } catch {
          return [] as string[];
        }
      }),
    );
    let best: NostrEvent | null = null;
    const seenIds = new Set<string>();
    for (const batch of batches) {
      for (const raw of batch) {
        const ev = parseNostrEvent(raw);
        if (!ev || ev.kind !== NIP65_KIND || ev.pubkey !== this.identityPubHex || !verifyEvent(ev) || !ev.id) continue;
        if (seenIds.has(ev.id)) continue;
        seenIds.add(ev.id);
        if (best) {
          const currentId = best.id ?? "";
          if (ev.created_at > best.created_at || (ev.created_at === best.created_at && ev.id < currentId)) {
            best = ev;
          }
        } else {
          best = ev;
        }
      }
    }
    let dirty = await this.isRelayListDirty();
    let lastSeenAt = await this.settingInt("relay_list_last_seen_at");
    let lastSeenId = (await this.settingString("relay_list_last_seen_id")) ?? "";
    const updatedAtMs = await this.settingInt("relay_list_updated_at");
    if (best && best.id) {
      const remote = best;
      const remoteId = remote.id!;
      const beats = remote.created_at > lastSeenAt || (remote.created_at === lastSeenAt && (lastSeenId === "" || remoteId < lastSeenId));
      if (beats) {
        const remoteEntries = parseRelayListEntries(remote);
        if (remoteEntries) {
          const localWins = dirty && Math.floor(updatedAtMs / 1000) >= remote.created_at;
          if (localWins) {
            lastSeenAt = remote.created_at;
            lastSeenId = remoteId;
            const pendingRaw = await this.settingString("relay_list_pending_event");
            if (pendingRaw) {
              const pending = parseNostrEvent(pendingRaw);
              if (pending && pending.created_at <= remote.created_at) {
                await this.store.setSetting("relay_list_pending_event", "");
              }
            }
          } else if (this.relayEntries.length > 0 && remoteEntries.length < this.relayEntries.length) {
            // Thin list never overwrites a fuller one: keep the union in remote priority order
            // and mark the merged list for publication on this Sync.
            const merged: RelayEntry[] = [...remoteEntries];
            for (const entry of this.relayEntries) {
              const key = normalizeRelayURL(entry.url);
              if (!merged.some((m) => normalizeRelayURL(m.url) === key)) merged.push(entry);
            }
            this.relayEntries = merged;
            await this.persistEntries(merged);
            this.pruneHealth();
            await this.saveHealth();
            await this.store.setSetting("relay_list_dirty", "1");
            await this.store.setSetting("relay_list_updated_at", String(nowMs));
            await this.store.setSetting("relay_list_pending_event", "");
            dirty = true;
            lastSeenAt = remote.created_at;
            lastSeenId = remoteId;
          } else {
            this.relayEntries = remoteEntries;
            await this.persistEntries(remoteEntries);
            this.pruneHealth();
            await this.saveHealth();
            dirty = false;
            lastSeenAt = remote.created_at;
            lastSeenId = remoteId;
            await this.store.setSetting("relay_list_dirty", "0");
            await this.store.setSetting("relay_list_pending_event", "");
            await this.store.setSetting("relay_list_updated_at", String(remote.created_at * 1000));
          }
        }
      }
    }
    await this.store.setSetting("relay_list_last_seen_at", String(lastSeenAt));
    await this.store.setSetting("relay_list_last_seen_id", lastSeenId);
    if (!dirty) return;
    const lastPublishedAt = await this.settingInt("relay_list_last_published_at");
    const nowSec = Math.floor(nowMs / 1000);
    let pendingEvent: NostrEvent | null = null;
    const pendingRaw = await this.settingString("relay_list_pending_event");
    if (pendingRaw) {
      const ev = parseNostrEvent(pendingRaw);
      if (
        ev &&
        ev.kind === NIP65_KIND &&
        ev.pubkey === this.identityPubHex &&
        verifyEvent(ev) &&
        ev.created_at > lastSeenAt &&
        ev.created_at > lastPublishedAt &&
        JSON.stringify(ev.tags) === JSON.stringify(relayListTags(this.relayEntries))
      ) {
        pendingEvent = ev;
      }
    }
    if (!pendingEvent) {
      const createdAt = Math.max(nowSec, Math.max(lastSeenAt, lastPublishedAt) + 1);
      let ev: NostrEvent;
      try {
        ev = makeSignedRelayListEvent(this.relayEntries, this.identityPriv, this.identityPubHex, createdAt);
      } catch {
        return;
      }
      pendingEvent = ev;
      await this.store.setSetting("relay_list_pending_event", signedEventJSON(ev));
    }
    const event = pendingEvent;
    const eventId = event.id;
    if (!eventId) return;
    const writeRelays = this.relayEntries.filter((e) => e.write).map((e) => e.url);
    if (writeRelays.length === 0) return;
    const eventJson = signedEventJSON(event);
    let acked = false;
    await Promise.all(
      writeRelays.map(async (relay) => {
        try {
          await client.publish(eventJson, relay);
          acked = true;
        } catch {
          /* per-relay metadata publish failures are non-fatal */
        }
      }),
    );
    if (acked) {
      await this.store.setSetting("relay_list_dirty", "0");
      await this.store.setSetting("relay_list_pending_event", "");
      await this.store.setSetting("relay_list_last_published_at", String(event.created_at));
      await this.store.setSetting("relay_list_last_seen_at", String(Math.max(lastSeenAt, event.created_at)));
      await this.store.setSetting("relay_list_last_seen_id", eventId);
    }
  }

  async sync(client: RelayTransport = new RelayClient()): Promise<SyncSummary> {
    const started = this.now();
    const entriesSnapshot = [...this.relayEntries];
    const relays = entriesSnapshot.map((e) => e.url);
    const statuses: RelayStatus[] = relays.map((relay) => ({
      relay,
      publishAttempts: 0,
      publishSuccesses: 0,
      publishErrors: [],
      fetchOk: false,
      fetchedEvents: 0,
      fetchError: null,
    }));
    const statusIndex = new Map<string, number>();
    relays.forEach((r, i) => statusIndex.set(r, i));
    let published = 0;
    let duplicates = 0;
    let applied = 0;
    let appliedMeta = 0;
    let invalid = 0;
    let fetchedTotal = 0;
    const resurrectedTitles: string[] = [];

    // Phase 1: publish pending wraps to write/outbox relays.
    const writeRelays = entriesSnapshot.filter((e) => e.write).map((e) => e.url);
    const pending = await this.store.pendingOutbox();
    for (const entry of pending) {
      let acked = false;
      for (const relay of writeRelays) {
        const idx = statusIndex.get(relay);
        if (idx === undefined) continue;
        statuses[idx].publishAttempts += 1;
        try {
          await client.publish(entry.wrap_json, relay);
          statuses[idx].publishSuccesses += 1;
          acked = true;
        } catch (err) {
          if (statuses[idx].publishErrors.length < 5) {
            statuses[idx].publishErrors.push(entry.wrap_event_id.slice(0, 12) + "…: " + (err instanceof Error ? err.message : String(err)));
          }
        }
      }
      if (acked) {
        await this.store.markPublished(entry.wrap_event_id);
        published += 1;
      }
    }

    // Phase 2: fetch wraps addressed to this identity from all configured relays.
    const filter = this.wrapFilter();
    const allEvents: string[] = [];
    const fetchResults = await Promise.all(
      relays.map(async (relay) => {
        try {
          const evs = await client.fetch(filter, relay);
          return { relay, events: evs, err: null as string | null };
        } catch (err) {
          return { relay, events: null as string[] | null, err: err instanceof Error ? err.message : String(err) };
        }
      }),
    );
    for (const res of fetchResults) {
      const idx = statusIndex.get(res.relay);
      if (idx === undefined) continue;
      if (res.events) {
        statuses[idx].fetchOk = true;
        statuses[idx].fetchedEvents = res.events.length;
        allEvents.push(...res.events);
      } else {
        statuses[idx].fetchError = res.err;
      }
    }

    const seen = new Set<string>();
    for (const json of allEvents) {
      const wrap = parseNostrEvent(json);
      if (!wrap || !wrap.id) continue;
      if (seen.has(wrap.id)) continue;
      seen.add(wrap.id);
      const outcome = await this.ingest(wrap);
      switch (outcome.kind) {
        case "applied": {
          applied += 1;
          if (outcome.resurrected) {
            const note = await this.store.getNote(outcome.noteId);
            const title = note?.title ?? "";
            resurrectedTitles.push(title.length === 0 ? "(Untitled)" : title);
          }
          break;
        }
        case "appliedMeta":
          appliedMeta += 1;
          break;
        case "duplicate":
          duplicates += 1;
          break;
        case "unsupported":
          break;
        case "invalid":
          invalid += 1;
          break;
      }
    }
    fetchedTotal = seen.size;

    const healthNow = this.now();
    await this.updateRelayHealth(statuses, healthNow);
    const replaced = await this.discoverReplacementIfNeeded(client, statuses, healthNow);
    await this.syncRelayListMetadata(client, this.now());
    await this.syncMediaListMetadata(client, this.now());

    const remaining = await this.store.outboxPendingCount();
    const finished = this.now();
    const summary: SyncSummary = {
      startedAt: started,
      finishedAt: finished,
      published,
      pendingRemaining: remaining,
      fetchedEvents: fetchedTotal,
      appliedOps: applied,
      resurrectedTitles,
      duplicates,
      invalid,
      appliedMeta,
      relays: statuses,
      replacedRelays: replaced.length > 0 ? replaced : undefined,
    };
    await this.store.saveLastSync(summary);
    return summary;
  }
}
