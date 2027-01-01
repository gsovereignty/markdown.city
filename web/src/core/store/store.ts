import { openDB, deleteDB, type DBSchema, type IDBPDatabase } from "idb";
import { compareUtf8 } from "../hex";
import { compareOperations, operationRank, operationToJSON, operationTs, parseOperation } from "../op";
import { compareSidecars, contentHash as sidecarContentHash, parseSidecar, sidecarToJSON } from "../sidecar";
import type {
  Note,
  NoteMetaRow,
  NoteVersion,
  Operation,
  OutboxRow,
  RelayEntry,
  SettingRow,
  Sidecar,
  SyncSummary,
} from "../types";
import type { BackupOpRow } from "../backup";

export const DB_NAME = "markdown-city";

interface NoteRecord {
  id: string;
  title: string;
  body: string;
  tags: string[];
  created_at: number;
  updated_at: number;
  deleted: 0 | 1;
  win_ts: number;
  win_rank: number;
  win_device: string;
  win_op_id: string;
}

interface OpRecord {
  note_id: string;
  op_id: string;
  rumor_id: string;
  op_json: string;
  ts: number;
  rank: number;
  device: string;
}

interface OutboxRecord {
  seq?: number;
  note_id: string;
  op_id: string;
  wrap_event_id: string;
  wrap_json: string;
  published: 0 | 1;
  created_at: number;
  kind: "note" | "sidecar";
}

interface MarkdownCityDB extends DBSchema {
  notes: { key: string; value: NoteRecord; indexes: { by_deleted_updated: [number, number] } };
  ops: { key: [string, string]; value: OpRecord; indexes: { by_rumor_id: string } };
  outbox: { key: number; value: OutboxRecord; indexes: { by_wrap_event_id: string; by_published: number } };
  processed_events: { key: string; value: { event_id: string; received_at: number } };
  note_meta: {
    key: [string, string];
    value: NoteMetaRow;
    indexes: { by_rumor_id: string; by_note_content: [string, string] };
  };
  settings: { key: string; value: SettingRow };
  secrets: { key: string; value: { key: string; value: string } };
}

// The idb transaction type narrows per call; these helpers accept any readwrite transaction on this schema.
type Tx = any;

function toNote(rec: NoteRecord): Note {
  return {
    id: rec.id,
    title: rec.title,
    body: rec.body,
    tags: rec.tags,
    created_at: rec.created_at,
    updated_at: rec.updated_at,
    deleted: rec.deleted !== 0,
    win_ts: rec.win_ts,
    win_rank: rec.win_rank,
    win_device: rec.win_device,
    win_op_id: rec.win_op_id,
  };
}

function toOutboxRow(rec: OutboxRecord): OutboxRow {
  return {
    seq: rec.seq,
    note_id: rec.note_id,
    op_id: rec.op_id,
    wrap_event_id: rec.wrap_event_id,
    wrap_json: rec.wrap_json,
    published: rec.published !== 0,
    created_at: rec.created_at,
    kind: rec.kind,
  };
}

function noteKeyRange(noteId: string): IDBKeyRange {
  return IDBKeyRange.bound([noteId, ""], [noteId, "\uffff"]);
}

/** Runs an IDB transaction body, rolling back and swallowing the transaction's rejection on failure. */
async function withTx<T>(tx: Tx, fn: () => Promise<T>): Promise<T> {
  try {
    const result = await fn();
    await tx.done;
    return result;
  } catch (err) {
    try {
      tx.abort();
    } catch {
      /* transaction already aborted/finished */
    }
    try {
      await tx.done;
    } catch {
      /* expected rejection after abort */
    }
    throw err;
  }
}

export class MarkdownCityStore {
  private db: IDBPDatabase<MarkdownCityDB>;
  public readonly name: string;

  private constructor(db: IDBPDatabase<MarkdownCityDB>, name: string) {
    this.db = db;
    this.name = name;
  }

  static async open(name: string = DB_NAME): Promise<MarkdownCityStore> {
    const db = await openDB<MarkdownCityDB>(name, 1, {
      upgrade(database) {
        const notes = database.createObjectStore("notes", { keyPath: "id" });
        notes.createIndex("by_deleted_updated", ["deleted", "updated_at"]);
        const ops = database.createObjectStore("ops", { keyPath: ["note_id", "op_id"] });
        ops.createIndex("by_rumor_id", "rumor_id", { unique: true });
        const outbox = database.createObjectStore("outbox", { keyPath: "seq", autoIncrement: true });
        outbox.createIndex("by_wrap_event_id", "wrap_event_id", { unique: true });
        outbox.createIndex("by_published", "published");
        database.createObjectStore("processed_events", { keyPath: "event_id" });
        const meta = database.createObjectStore("note_meta", { keyPath: ["note_id", "op_id"] });
        meta.createIndex("by_rumor_id", "rumor_id", { unique: true });
        meta.createIndex("by_note_content", ["note_id", "content_hash"]);
        database.createObjectStore("settings", { keyPath: "key" });
        database.createObjectStore("secrets", { keyPath: "key" });
      },
      blocking() {
        // Another tab is upgrading/deleting the database; close our connection so it can proceed.
        db.close();
      },
    });
    return new MarkdownCityStore(db, name);
  }

  async close(): Promise<void> {
    this.db.close();
  }

  static async deleteDatabase(name: string = DB_NAME): Promise<void> {
    await deleteDB(name);
  }

  // MARK: settings / secrets

  async getSetting(key: string): Promise<string | undefined> {
    const row = await this.db.get("settings", key);
    return row?.value;
  }

  async setSetting(key: string, value: string): Promise<void> {
    await this.db.put("settings", { key, value });
  }

  async deleteSetting(key: string): Promise<void> {
    await this.db.delete("settings", key);
  }

  async setSettings(entries: Record<string, string>): Promise<void> {
    const tx = this.db.transaction("settings", "readwrite");
    await withTx(tx, async () => {
      for (const [key, value] of Object.entries(entries)) {
        await tx.store.put({ key, value });
      }
    });
  }

  async getSecret(key: string): Promise<string | undefined> {
    const row = await this.db.get("secrets", key);
    return row?.value;
  }

  async setSecret(key: string, value: string): Promise<void> {
    await this.db.put("secrets", { key, value });
  }

  async deleteSecret(key: string): Promise<void> {
    await this.db.delete("secrets", key);
  }

  // MARK: notes

  async listNotes(): Promise<Note[]> {
    const all = await this.db.getAll("notes");
    return all
      .filter((n) => n.deleted === 0)
      .map(toNote)
      .sort((a, b) => {
        if (a.updated_at !== b.updated_at) return b.updated_at - a.updated_at;
        return compareUtf8(a.id, b.id);
      });
  }

  async getNote(id: string): Promise<Note | null> {
    const rec = await this.db.get("notes", id);
    return rec ? toNote(rec) : null;
  }

  async noteCount(): Promise<number> {
    const all = await this.db.getAll("notes");
    return all.filter((n) => n.deleted === 0).length;
  }

  async opCount(): Promise<number> {
    return this.db.count("ops");
  }

  private async getNoteTx(tx: Tx, id: string): Promise<Note | null> {
    const rec = await tx.objectStore("notes").get(id);
    return rec ? toNote(rec) : null;
  }

  private async opsForNoteTx(tx: Tx, noteId: string): Promise<Operation[]> {
    const rows = await tx.objectStore("ops").getAll(noteKeyRange(noteId));
    return rows.map((r: OpRecord) => parseOperation(r.op_json));
  }

  private async recomputeNoteTx(tx: Tx, noteId: string): Promise<Note | null> {
    const ops = await this.opsForNoteTx(tx, noteId);
    if (ops.length === 0) return null;
    let winner = ops[0];
    for (let i = 1; i < ops.length; i++) {
      if (compareOperations(ops[i], winner) > 0) winner = ops[i];
    }
    const existing = await this.getNoteTx(tx, noteId);
    let rec: NoteRecord;
    if (winner.op === "delete") {
      rec = {
        id: noteId,
        title: "",
        body: "",
        tags: [],
        created_at: winner.created_at ?? existing?.created_at ?? 0,
        updated_at: operationTs(winner),
        deleted: 1,
        win_ts: operationTs(winner),
        win_rank: operationRank(winner),
        win_device: winner.device,
        win_op_id: winner.op_id,
      };
    } else {
      rec = {
        id: noteId,
        title: winner.title ?? "",
        body: winner.body ?? "",
        tags: winner.tags ?? [],
        created_at: winner.created_at ?? 0,
        updated_at: operationTs(winner),
        deleted: 0,
        win_ts: operationTs(winner),
        win_rank: operationRank(winner),
        win_device: winner.device,
        win_op_id: winner.op_id,
      };
    }
    await tx.objectStore("notes").put(rec);
    return toNote(rec);
  }

  private async insertOpIfNewTx(tx: Tx, op: Operation, rumorId: string): Promise<{ inserted: boolean; before: Note | null; after: Note | null }> {
    const opsStore = tx.objectStore("ops");
    const byRumor = await opsStore.index("by_rumor_id").get(rumorId);
    const existingKey = await opsStore.get([op.id, op.op_id]);
    const before = await this.getNoteTx(tx, op.id);
    if (byRumor || existingKey) {
      return { inserted: false, before, after: before };
    }
    await opsStore.add({
      note_id: op.id,
      op_id: op.op_id,
      rumor_id: rumorId,
      op_json: operationToJSON(op),
      ts: operationTs(op),
      rank: operationRank(op),
      device: op.device,
    });
    const after = await this.recomputeNoteTx(tx, op.id);
    return { inserted: true, before, after };
  }

  async applyOperation(op: Operation, rumorId: string): Promise<{ inserted: boolean; note: Note | null }> {
    const tx = this.db.transaction(["ops", "notes"], "readwrite");
    return withTx(tx, async () => {
      const result = await this.insertOpIfNewTx(tx, op, rumorId);
      return { inserted: result.inserted, note: result.after };
    });
  }

  async commitIngestOperation(params: {
    wrapEventId: string;
    op: Operation;
    rumorId: string;
    nowMs: number;
  }): Promise<{ outcome: "applied" | "duplicate"; resurrected: boolean; noteId: string; op: "put" | "delete" }> {
    const tx = this.db.transaction(["ops", "notes", "processed_events"], "readwrite");
    return withTx(tx, async () => {
      const processed = tx.objectStore("processed_events");
      const already = await processed.get(params.wrapEventId);
      if (already) {
        return { outcome: "duplicate" as const, resurrected: false, noteId: params.op.id, op: params.op.op };
      }
      const result = await this.insertOpIfNewTx(tx, params.op, params.rumorId);
      await processed.put({ event_id: params.wrapEventId, received_at: params.nowMs });
      const resurrected = result.inserted && params.op.op === "put" && result.before?.deleted === true && result.after?.deleted === false;
      return {
        outcome: result.inserted ? ("applied" as const) : ("duplicate" as const),
        resurrected,
        noteId: params.op.id,
        op: params.op.op,
      };
    });
  }

  async storeLocalOperation(params: {
    op: Operation;
    rumorId: string;
    wrapEventId: string;
    wrapJson: string;
    nowMs: number;
  }): Promise<Note | null> {
    const tx = this.db.transaction(["ops", "notes", "outbox", "processed_events"], "readwrite");
    return withTx(tx, async () => {
      const result = await this.insertOpIfNewTx(tx, params.op, params.rumorId);
      await tx.objectStore("outbox").add({
        note_id: params.op.id,
        op_id: params.op.op_id,
        wrap_event_id: params.wrapEventId,
        wrap_json: params.wrapJson,
        published: 0,
        created_at: params.nowMs,
        kind: "note",
      });
      await tx.objectStore("processed_events").put({ event_id: params.wrapEventId, received_at: params.nowMs });
      return result.after;
    });
  }

  async allOps(noteId: string): Promise<Operation[]> {
    const rows = await this.db.getAll("ops", noteKeyRange(noteId));
    const ops = rows.map((r) => parseOperation(r.op_json));
    ops.sort(compareOperations);
    return ops;
  }

  async historyVersions(noteId: string): Promise<NoteVersion[]> {
    const ops = await this.allOps(noteId);
    const seen = new Set<string>();
    const puts: Operation[] = [];
    for (const op of ops) {
      if (op.op !== "put") continue;
      if (seen.has(op.op_id)) continue;
      seen.add(op.op_id);
      puts.push(op);
    }
    puts.sort((a, b) => compareOperations(b, a));
    return puts.map((op) => ({
      op_id: op.op_id,
      timestamp: operationTs(op),
      title: op.title ?? "",
      body: op.body ?? "",
      tags: op.tags ?? [],
      device: op.device,
    }));
  }

  async allOpsRows(): Promise<BackupOpRow[]> {
    const rows = await this.db.getAll("ops");
    return rows.map((r) => ({ ...r }));
  }

  // MARK: outbox / processed events

  async pendingOutbox(): Promise<OutboxRow[]> {
    const rows = await this.db.getAllFromIndex("outbox", "by_published", 0);
    return rows.map(toOutboxRow).sort((a, b) => (a.seq ?? 0) - (b.seq ?? 0));
  }

  async outboxPendingCount(): Promise<number> {
    return this.db.countFromIndex("outbox", "by_published", 0);
  }

  async allOutboxRows(): Promise<OutboxRow[]> {
    const rows = await this.db.getAll("outbox");
    return rows.map(toOutboxRow).sort((a, b) => (a.seq ?? 0) - (b.seq ?? 0));
  }

  async markPublished(wrapEventId: string): Promise<void> {
    const tx = this.db.transaction("outbox", "readwrite");
    await withTx(tx, async () => {
      const key = await tx.store.index("by_wrap_event_id").getKey(wrapEventId);
      if (key !== undefined) {
        const row = await tx.store.get(key);
        if (row) {
          row.published = 1;
          await tx.store.put(row);
        }
      }
    });
  }

  async isProcessed(eventId: string): Promise<boolean> {
    return (await this.db.get("processed_events", eventId)) !== undefined;
  }

  async markProcessed(eventId: string, at: number): Promise<void> {
    await this.db.put("processed_events", { event_id: eventId, received_at: at });
  }

  async clearProcessedEvents(): Promise<void> {
    await this.db.clear("processed_events");
  }

  // MARK: mc2 sidecars

  private async insertSidecarIfNewTx(tx: Tx, sidecar: Sidecar, rumorId: string): Promise<boolean> {
    const meta = tx.objectStore("note_meta");
    const byRumor = await meta.index("by_rumor_id").get(rumorId);
    const existing = await meta.get([sidecar.id, sidecar.op_id]);
    if (byRumor || existing) return false;
    await meta.add({
      note_id: sidecar.id,
      op_id: sidecar.op_id,
      rumor_id: rumorId,
      content_hash: sidecar.content_hash,
      sidecar_json: sidecarToJSON(sidecar),
      generated_at: sidecar.generated_at,
      device: sidecar.device,
    });
    return true;
  }

  async applySidecar(sidecar: Sidecar, rumorId: string): Promise<boolean> {
    const tx = this.db.transaction("note_meta", "readwrite");
    return withTx(tx, async () => {
      return this.insertSidecarIfNewTx(tx, sidecar, rumorId);
    });
  }

  async commitIngestSidecar(params: {
    wrapEventId: string;
    sidecar: Sidecar;
    rumorId: string;
    nowMs: number;
  }): Promise<{ outcome: "applied" | "duplicate" }> {
    const tx = this.db.transaction(["note_meta", "processed_events"], "readwrite");
    return withTx(tx, async () => {
      const processed = tx.objectStore("processed_events");
      const already = await processed.get(params.wrapEventId);
      if (already) return { outcome: "duplicate" as const };
      const inserted = await this.insertSidecarIfNewTx(tx, params.sidecar, params.rumorId);
      await processed.put({ event_id: params.wrapEventId, received_at: params.nowMs });
      return { outcome: inserted ? ("applied" as const) : ("duplicate" as const) };
    });
  }

  async storeLocalSidecar(params: {
    sidecar: Sidecar;
    rumorId: string;
    wrapEventId: string;
    wrapJson: string;
    nowMs: number;
  }): Promise<void> {
    const tx = this.db.transaction(["note_meta", "outbox", "processed_events"], "readwrite");
    await withTx(tx, async () => {
      await this.insertSidecarIfNewTx(tx, params.sidecar, params.rumorId);
      await tx.objectStore("outbox").add({
        note_id: params.sidecar.id,
        op_id: params.sidecar.op_id,
        wrap_event_id: params.wrapEventId,
        wrap_json: params.wrapJson,
        published: 0,
        created_at: params.nowMs,
        kind: "sidecar",
      });
      await tx.objectStore("processed_events").put({ event_id: params.wrapEventId, received_at: params.nowMs });
    });
  }

  async sidecarForContent(noteId: string, contentHash: string): Promise<Sidecar | null> {
    const rows = await this.db.getAllFromIndex("note_meta", "by_note_content", [noteId, contentHash]);
    if (rows.length === 0) return null;
    let best: Sidecar | null = null;
    for (const row of rows) {
      const sc = parseSidecar(row.sidecar_json);
      if (!best || compareSidecars(sc, best) > 0) best = sc;
    }
    return best;
  }

  async displaySidecar(noteId: string): Promise<Sidecar | null> {
    const note = await this.getNote(noteId);
    if (!note || note.deleted) return null;
    const hash = contentHashForNote(note);
    return this.sidecarForContent(noteId, hash);
  }

  async allSidecars(noteId: string): Promise<Sidecar[]> {
    const rows = await this.db.getAll("note_meta", noteKeyRange(noteId));
    return rows.map((r) => parseSidecar(r.sidecar_json)).sort(compareSidecars);
  }

  async noteMetaCount(): Promise<number> {
    return this.db.count("note_meta");
  }

  async allNoteMetaRows(): Promise<NoteMetaRow[]> {
    const rows = await this.db.getAll("note_meta");
    return rows.map((r) => ({ ...r }));
  }

  async latestSidecarGeneratedAt(noteId: string, contentHash: string): Promise<number | null> {
    const rows = await this.db.getAllFromIndex("note_meta", "by_note_content", [noteId, contentHash]);
    if (rows.length === 0) return null;
    return Math.max(...rows.map((r) => r.generated_at));
  }

  // MARK: backup import / export helpers

  async settingsSubset(): Promise<Record<string, string>> {
    const keys = [
      "relays",
      "relay_entries",
      "relay_list_dirty",
      "relay_list_updated_at",
      "relay_list_pending_event",
      "relay_list_last_published_at",
      "relay_list_last_seen_at",
      "relay_list_last_seen_id",
      "relay_health",
      "relay_discovery_last_at",
      "media_servers",
      "media_list_dirty",
      "media_list_updated_at",
      "media_list_pending_event",
      "media_list_last_published_at",
      "media_list_last_seen_at",
      "media_list_last_seen_id",
      "media_list_last_synced_at",
      "meta_sharing_enabled",
      "mc2_rescan_v1",
    ];
    const out: Record<string, string> = {};
    for (const key of keys) {
      const value = await this.getSetting(key);
      if (value !== undefined) out[key] = value;
    }
    const rows = await this.db.getAll("settings");
    for (const row of rows) {
      if (row.key.startsWith("publish_meta:") || row.key.startsWith("publish_state:")) {
        out[row.key] = row.value;
      }
    }
    return out;
  }

  async saveLastSync(summary: SyncSummary): Promise<void> {
    await this.setSetting("last_sync", JSON.stringify(summary));
  }

  async loadLastSync(): Promise<SyncSummary | null> {
    const raw = await this.getSetting("last_sync");
    if (!raw) return null;
    try {
      return JSON.parse(raw) as SyncSummary;
    } catch {
      return null;
    }
  }

  async importBackupData(data: {
    settings: Record<string, string>;
    ops: BackupOpRow[];
    note_meta: NoteMetaRow[];
    outbox: OutboxRow[];
  }, nowMs: number): Promise<{ importedOps: number; importedMeta: number; importedOutbox: number }> {
    let importedOps = 0;
    let importedMeta = 0;
    let importedOutbox = 0;
    const tx = this.db.transaction(["ops", "notes", "note_meta", "outbox", "processed_events", "settings"], "readwrite");
    return withTx(tx, async () => {
    const opsStore = tx.objectStore("ops");
    const notesStore = tx.objectStore("notes");
    const metaStore = tx.objectStore("note_meta");
    const outboxStore = tx.objectStore("outbox");
    const processedStore = tx.objectStore("processed_events");
    const settingsStore = tx.objectStore("settings");

    for (const [key, value] of Object.entries(data.settings)) {
      if (key === "device_id") continue;
      await settingsStore.put({ key, value });
    }

    const touched = new Set<string>();
    for (const row of data.ops) {
      const op = parseOperation(row.op_json);
      const byRumor = await opsStore.index("by_rumor_id").get(row.rumor_id);
      const existing = await opsStore.get([op.id, op.op_id]);
      if (byRumor || existing) continue;
      await opsStore.add({
        note_id: op.id,
        op_id: op.op_id,
        rumor_id: row.rumor_id,
        op_json: row.op_json,
        ts: operationTs(op),
        rank: operationRank(op),
        device: op.device,
      });
      touched.add(op.id);
      importedOps += 1;
    }

    // Recompute projections for touched note ids from the complete op log.
    for (const noteId of touched) {
      const rows = await opsStore.getAll(noteKeyRange(noteId));
      const ops = rows.map((r) => parseOperation(r.op_json));
      if (ops.length === 0) continue;
      let winner = ops[0];
      for (let i = 1; i < ops.length; i++) {
        if (compareOperations(ops[i], winner) > 0) winner = ops[i];
      }
      const existing = await notesStore.get(noteId);
      const rec: NoteRecord =
        winner.op === "delete"
          ? {
              id: noteId,
              title: "",
              body: "",
              tags: [],
              created_at: winner.created_at ?? existing?.created_at ?? 0,
              updated_at: operationTs(winner),
              deleted: 1,
              win_ts: operationTs(winner),
              win_rank: operationRank(winner),
              win_device: winner.device,
              win_op_id: winner.op_id,
            }
          : {
              id: noteId,
              title: winner.title ?? "",
              body: winner.body ?? "",
              tags: winner.tags ?? [],
              created_at: winner.created_at ?? 0,
              updated_at: operationTs(winner),
              deleted: 0,
              win_ts: operationTs(winner),
              win_rank: operationRank(winner),
              win_device: winner.device,
              win_op_id: winner.op_id,
            };
      await notesStore.put(rec);
    }

    for (const row of data.note_meta) {
      const sidecar = parseSidecar(row.sidecar_json);
      const byRumor = await metaStore.index("by_rumor_id").get(row.rumor_id);
      const existing = await metaStore.get([sidecar.id, sidecar.op_id]);
      if (byRumor || existing) continue;
      await metaStore.add({
        note_id: sidecar.id,
        op_id: sidecar.op_id,
        rumor_id: row.rumor_id,
        content_hash: sidecar.content_hash,
        sidecar_json: sidecarToJSON(sidecar),
        generated_at: sidecar.generated_at,
        device: sidecar.device,
      });
      importedMeta += 1;
    }

    for (const row of data.outbox) {
      const existingKey = await outboxStore.index("by_wrap_event_id").getKey(row.wrap_event_id);
      if (existingKey !== undefined) continue;
      await outboxStore.add({
        note_id: row.note_id,
        op_id: row.op_id,
        wrap_event_id: row.wrap_event_id,
        wrap_json: row.wrap_json,
        published: row.published ? 1 : 0,
        created_at: row.created_at,
        kind: row.kind,
      });
      await processedStore.put({ event_id: row.wrap_event_id, received_at: nowMs });
      importedOutbox += 1;
    }

    return { importedOps, importedMeta, importedOutbox };
    });
  }

  async clearContentData(): Promise<void> {
    const tx = this.db.transaction(["notes", "ops", "outbox", "processed_events", "note_meta"], "readwrite");
    await withTx(tx, async () => {
      await Promise.all([
        tx.objectStore("notes").clear(),
        tx.objectStore("ops").clear(),
        tx.objectStore("outbox").clear(),
        tx.objectStore("processed_events").clear(),
        tx.objectStore("note_meta").clear(),
      ]);
    });
  }

  async clearAllStores(): Promise<void> {
    const tx = this.db.transaction(["notes", "ops", "outbox", "processed_events", "note_meta", "settings", "secrets"], "readwrite");
    await withTx(tx, async () => {
      await Promise.all([
        tx.objectStore("notes").clear(),
        tx.objectStore("ops").clear(),
        tx.objectStore("outbox").clear(),
        tx.objectStore("processed_events").clear(),
        tx.objectStore("note_meta").clear(),
        tx.objectStore("settings").clear(),
        tx.objectStore("secrets").clear(),
      ]);
    });
  }
}

export function contentHashForNote(note: Pick<Note, "title" | "body" | "tags">): string {
  return sidecarContentHash(note.title, note.body, note.tags);
}

export function parseLastSync(raw: string | undefined): SyncSummary | null {
  if (!raw) return null;
  try {
    return JSON.parse(raw) as SyncSummary;
  } catch {
    return null;
  }
}

export function parseRelayEntriesSetting(raw: string | undefined): RelayEntry[] | null {
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return null;
    return parsed as RelayEntry[];
  } catch {
    return null;
  }
}
