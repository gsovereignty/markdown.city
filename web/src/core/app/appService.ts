import { encryptBackup, decryptBackup, type BackupData } from "../backup";
import { errorMessage } from "../errors";
import { bytesToHex, randomUUID } from "../hex";
import { parseNostrEvent } from "../event";
import { identityFromPrivHex, identityPublicKeyHex, newIdentity, parseIdentityKey } from "../identity";
import { parseIdentityInput, encodePairingPayload } from "../pairing";
import { entriesFromURLs, entriesToSpecs, parseEntrySpec, relayEntriesText } from "../relay";
import { MarkdownCityStore } from "../store/store";
import { SyncEngine } from "../sync/syncEngine";
import { DEFAULT_RELAYS, type Note, type NoteVersion, type RelayEntry } from "../types";
import { encryptVault, decryptVault } from "../vault";
import { titleForSave } from "../model/title";
import { SAMPLE_NOTE_BODY, SAMPLE_NOTE_TAGS, SAMPLE_NOTE_TITLE } from "./sampleNote";
import type { AppSnapshot } from "./types";

export interface AppServiceOptions {
  now?: () => number;
  dbName?: string;
}

async function ensureBaseDefaults(store: MarkdownCityStore, nowMs: number): Promise<void> {
  if (!(await store.getSetting("device_id"))) {
    await store.setSetting("device_id", randomUUID());
  }
  if (!(await store.getSetting("relays"))) {
    const defaults = entriesFromURLs([...DEFAULT_RELAYS]);
    await store.setSetting("relays", JSON.stringify(defaults.map((e) => e.url)));
    await store.setSetting("relay_entries", JSON.stringify(entriesToSpecs(defaults)));
    if (!(await store.getSetting("relay_list_dirty"))) {
      await store.setSetting("relay_list_dirty", "1");
      await store.setSetting("relay_list_updated_at", String(nowMs));
      await store.setSetting("relay_list_pending_event", "");
    }
  }
  if (!(await store.getSetting("schema_version"))) {
    await store.setSetting("schema_version", "1");
  }
}

export class AppService {
  private store: MarkdownCityStore;
  private identityPriv: Uint8Array | null = null;
  private engine: SyncEngine | null = null;
  private locked = false;
  private vaultEnabled = false;
  private readonly now: () => number;
  private dbName: string;
  private seq = 0;
  private onChange: ((snapshot: AppSnapshot) => void) | null = null;
  private onBroadcast: ((message: { type: string }) => void) | null = null;

  constructor(store: MarkdownCityStore, options: AppServiceOptions = {}) {
    this.store = store;
    this.dbName = store.name;
    this.now = options.now ?? (() => Date.now());
  }

  static async create(options: AppServiceOptions = {}): Promise<AppService> {
    const store = await MarkdownCityStore.open(options.dbName);
    const service = new AppService(store, options);
    await service.init();
    return service;
  }

  setNotifier(onChange: (snapshot: AppSnapshot) => void, onBroadcast?: (message: { type: string }) => void): void {
    this.onChange = onChange;
    this.onBroadcast = onBroadcast ?? null;
  }

  private async init(): Promise<void> {
    await ensureBaseDefaults(this.store, this.now());
    const plainHex = await this.store.getSecret("identity_nsec");
    const vaultRaw = await this.store.getSecret("identity_vault");
    this.vaultEnabled = !!vaultRaw;
    if (plainHex) {
      try {
        const priv = parseIdentityKey(plainHex);
        this.identityPriv = priv;
        this.locked = false;
        this.engine = await SyncEngine.create(this.store, priv, { now: this.now });
      } catch {
        this.identityPriv = null;
        this.locked = false;
      }
    } else if (vaultRaw) {
      this.identityPriv = null;
      this.engine = null;
      this.locked = true;
    } else {
      this.identityPriv = null;
      this.engine = null;
      this.locked = false;
    }
  }

  getStore(): MarkdownCityStore {
    return this.store;
  }

  /**
   * Called once by the Worker at startup and after clearing local data.
   * Creates a fresh identity only when this browser has no saved identity,
   * then seeds the sample note once per browser.
   */
  async bootstrap(): Promise<void> {
    const plainHex = await this.store.getSecret("identity_nsec");
    const vaultRaw = await this.store.getSecret("identity_vault");
    let generated = false;
    if (!plainHex && !vaultRaw && !this.identityPriv && !this.locked) {
      const priv = newIdentity();
      await this.storeIdentitySecret(priv);
      await this.attachIdentity(priv);
      generated = true;
    }
    await this.ensureSampleNote(generated);
  }

  private async resolveSampleNoteId(): Promise<string | null> {
    const saved = await this.store.getSetting("sample_note_id");
    if (saved) return saved;
    const expectedTitle = titleForSave(SAMPLE_NOTE_BODY, SAMPLE_NOTE_TITLE);
    const notes = await this.store.listNotes();
    const match = notes.find(
      (note) =>
        note.title === expectedTitle &&
        note.body === SAMPLE_NOTE_BODY &&
        note.tags.length === SAMPLE_NOTE_TAGS.length &&
        SAMPLE_NOTE_TAGS.every((tag) => note.tags.includes(tag)),
    );
    if (match) {
      await this.store.setSetting("sample_note_id", match.id);
      return match.id;
    }
    return null;
  }

  private async ensureSampleNote(generated: boolean): Promise<void> {
    if (!this.engine || this.locked) return;
    const seeded = await this.store.getSetting("sample_note_seeded");
    if (seeded) {
      if (!(await this.store.getSetting("sample_note_id"))) await this.resolveSampleNoteId();
      return;
    }
    const existingNotes = generated ? 0 : await this.store.noteCount();
    if (generated || existingNotes === 0) {
      const note = await this.engine.createNote(
        titleForSave(SAMPLE_NOTE_BODY, SAMPLE_NOTE_TITLE),
        SAMPLE_NOTE_BODY,
        [...SAMPLE_NOTE_TAGS],
      );
      await this.store.setSetting("sample_note_id", note.id);
    }
    await this.store.setSetting("sample_note_seeded", "1");
  }

  private requireEngine(): SyncEngine {
    if (this.locked) throw new Error("Identity is locked. Unlock it with your passphrase first.");
    if (!this.engine || !this.identityPriv) throw new Error("No identity available. Create or import an identity first.");
    return this.engine;
  }

  private requireIdentity(): Uint8Array {
    if (this.locked) throw new Error("Identity is locked. Unlock it with your passphrase first.");
    if (!this.identityPriv) throw new Error("No identity available. Create or import an identity first.");
    return this.identityPriv;
  }

  private async storeIdentitySecret(priv: Uint8Array, passphrase?: string): Promise<void> {
    if (passphrase && passphrase.length > 0) {
      const vault = await encryptVault(bytesToHex(priv), passphrase);
      await this.store.setSecret("identity_vault", vault);
      await this.store.deleteSecret("identity_nsec");
      this.vaultEnabled = true;
    } else {
      await this.store.setSecret("identity_nsec", bytesToHex(priv));
      await this.store.deleteSecret("identity_vault");
      this.vaultEnabled = false;
    }
    this.locked = false;
  }

  private async attachIdentity(priv: Uint8Array): Promise<void> {
    this.identityPriv = priv;
    this.engine = await SyncEngine.create(this.store, priv, { now: this.now });
  }

  private async notify(broadcast: boolean = true): Promise<AppSnapshot> {
    const snapshot = await this.buildSnapshot();
    if (broadcast) this.onBroadcast?.({ type: "changed" });
    this.onChange?.(snapshot);
    return snapshot;
  }

  async emitSnapshot(): Promise<void> {
    const snapshot = await this.buildSnapshot();
    this.onChange?.(snapshot);
  }

  // MARK: identity

  async createIdentity(passphrase?: string): Promise<AppSnapshot> {
    const existing = (await this.store.getSecret("identity_nsec")) || (await this.store.getSecret("identity_vault"));
    if (existing || this.identityPriv) throw new Error("An identity already exists on this device. Use Import identity to replace it.");
    const priv = newIdentity();
    await this.storeIdentitySecret(priv, passphrase);
    await this.attachIdentity(priv);
    return this.notify();
  }

  async importIdentity(raw: string, passphrase?: string, keepLocalNotes?: boolean): Promise<AppSnapshot> {
    const parsed = parseIdentityInput(raw);
    const sampleNoteId = await this.resolveSampleNoteId();
    const liveNotes = await this.store.listNotes();
    const keepable = liveNotes.filter((note) => note.id !== sampleNoteId);
    if (keepable.length > 0 && keepLocalNotes === undefined) {
      throw new Error("Choose whether to keep or drop local notes before signing in.");
    }
    const shouldKeep = keepLocalNotes === true && keepable.length > 0;
    const notesToKeep = shouldKeep
      ? keepable.map((note) => ({ title: note.title, body: note.body, tags: [...note.tags] }))
      : [];
    await this.storeIdentitySecret(parsed.privKey, passphrase);
    await this.attachIdentity(parsed.privKey);
    if (parsed.relays && parsed.relays.length > 0) {
      await this.engine!.setRelayEntries(parsed.relays, true, false);
    }
    await this.store.clearContentData();
    await this.store.deleteSetting("sample_note_id");
    await this.store.deleteSetting("last_sync");
    for (const note of notesToKeep) {
      await this.engine!.createNote(note.title, note.body, note.tags);
    }
    return this.notify();
  }

  async getSecretIdentity(): Promise<string> {
    const priv = this.requireIdentity();
    return npubOrNsec(priv).nsec;
  }

  async getPairingPayload(): Promise<string> {
    const engine = this.requireEngine();
    return encodePairingPayload(engine.relayEntries, npubOrNsec(this.identityPriv!).nsec);
  }

  async unlock(passphrase: string): Promise<AppSnapshot> {
    const vaultRaw = await this.store.getSecret("identity_vault");
    if (!vaultRaw) throw new Error("No passphrase-protected identity is stored.");
    const secretHex = await decryptVault(vaultRaw, passphrase);
    const priv = parseIdentityKey(secretHex);
    await this.attachIdentity(priv);
    this.locked = false;
    await this.ensureSampleNote(false);
    return this.notify(false);
  }

  async lock(): Promise<AppSnapshot> {
    if (!this.vaultEnabled) throw new Error("Passphrase lock is not enabled.");
    this.identityPriv = null;
    this.engine = null;
    this.locked = true;
    return this.notify(false);
  }

  async enableVault(passphrase: string): Promise<AppSnapshot> {
    const priv = this.requireIdentity();
    if (this.vaultEnabled) throw new Error("Passphrase lock is already enabled.");
    if (!passphrase) throw new Error("A passphrase is required.");
    const vault = await encryptVault(bytesToHex(priv), passphrase);
    await this.store.setSecret("identity_vault", vault);
    await this.store.deleteSecret("identity_nsec");
    this.vaultEnabled = true;
    return this.notify(false);
  }

  async disableVault(passphrase: string): Promise<AppSnapshot> {
    const vaultRaw = await this.store.getSecret("identity_vault");
    if (!vaultRaw) throw new Error("Passphrase lock is not enabled.");
    const secretHex = await decryptVault(vaultRaw, passphrase);
    const priv = parseIdentityKey(secretHex);
    await this.store.setSecret("identity_nsec", bytesToHex(priv));
    await this.store.deleteSecret("identity_vault");
    this.vaultEnabled = false;
    this.locked = false;
    if (!this.engine || !this.identityPriv) await this.attachIdentity(priv);
    return this.notify(false);
  }

  // MARK: notes

  async createNote(): Promise<Note> {
    const engine = this.requireEngine();
    const note = await engine.createNote("Untitled", "", []);
    await this.notify();
    return note;
  }

  async saveNote(id: string, body: string, tags: string[]): Promise<Note> {
    const engine = this.requireEngine();
    const existing = await this.store.getNote(id);
    if (!existing || existing.deleted) throw new Error("This note was deleted on another device.");
    const title = titleForSave(body, existing.title);
    const note = await engine.updateNote(id, title, body, tags);
    await this.notify();
    return note;
  }

  async saveDraftAsNew(body: string, tags: string[]): Promise<Note> {
    const engine = this.requireEngine();
    const title = titleForSave(body, "Untitled");
    const note = await engine.createNote(title, body, tags);
    await this.notify();
    return note;
  }

  async deleteNote(id: string): Promise<boolean> {
    const engine = this.requireEngine();
    const deleted = await engine.deleteNote(id);
    await this.notify();
    return deleted;
  }

  async getHistory(noteId: string): Promise<NoteVersion[]> {
    return this.store.historyVersions(noteId);
  }

  async restoreHistory(noteId: string, title: string, body: string, tags: string[]): Promise<Note> {
    const engine = this.requireEngine();
    const existing = await this.store.getNote(noteId);
    if (!existing || existing.deleted) throw new Error("This note was deleted on another device.");
    const note = await engine.updateNote(noteId, title, body, tags);
    await this.notify();
    return note;
  }

  async publishSidecar(noteId: string, summary: string, keywords: string[], model: string): Promise<void> {
    const engine = this.requireEngine();
    await engine.publishSidecar(noteId, summary, keywords, model);
    await this.notify();
  }

  async setMetaSharing(enabled: boolean): Promise<AppSnapshot> {
    const engine = this.requireEngine();
    await engine.setMetaSharing(enabled);
    return this.notify();
  }

  // MARK: relays / sync

  async setRelayText(text: string, secureOnly: boolean = false): Promise<AppSnapshot> {
    const engine = this.requireEngine();
    await engine.setRelayText(text, secureOnly);
    return this.notify();
  }

  async resetRelays(secureOnly: boolean = false): Promise<AppSnapshot> {
    const engine = this.requireEngine();
    await engine.resetRelays(secureOnly);
    return this.notify();
  }

  async syncNow(): Promise<unknown> {
    const engine = this.requireEngine();
    const run = async () => engine.sync();
    const locks = (globalThis.navigator as any)?.locks;
    let summary: any;
    if (locks && typeof locks.request === "function") {
      summary = await locks.request("markdown-city:sync", { mode: "exclusive" }, run);
    } else {
      summary = await run();
    }
    await this.notify();
    return summary;
  }

  async rescanRelayHistory(): Promise<unknown> {
    const engine = this.requireEngine();
    await engine.rescanHistory();
    return this.syncNow();
  }

  // MARK: backup

  async exportBackup(passphrase: string, includeIdentity: boolean): Promise<{ fileName: string; content: string }> {
    if (!passphrase) throw new Error("A backup passphrase is required.");
    let identity: { nsec: string } | undefined;
    if (includeIdentity) {
      const priv = this.requireIdentity();
      identity = { nsec: npubOrNsec(priv).nsec };
    }
    const nowMs = this.now();
    const outbox = (await this.store.allOutboxRows()).filter((r) => !r.published);
    const data: BackupData = {
      format: "markdown-city-backup-data",
      version: 1,
      exportedAt: nowMs,
      settings: await this.store.settingsSubset(),
      ops: await this.store.allOpsRows(),
      note_meta: await this.store.allNoteMetaRows(),
      outbox,
    };
    if (identity) data.identity = identity;
    const content = await encryptBackup(data, passphrase);
    const stamp = new Date(nowMs).toISOString().replace(/[:.]/g, "-");
    return { fileName: "markdown-city-backup-" + stamp + ".json", content };
  }

  async importBackup(content: string, passphrase: string, restoreIdentity: boolean): Promise<{
    importedOps: number;
    importedMeta: number;
    importedOutbox: number;
    backupHadIdentity: boolean;
    identityRestored: boolean;
    identityReplaced: boolean;
  }> {
    const hadIdentityBefore = !!this.identityPriv || this.vaultEnabled;
    const data = await decryptBackup(content, passphrase);
    let identityRestored = false;
    if (restoreIdentity && data.identity) {
      if (this.vaultEnabled) {
        throw new Error("Passphrase lock is enabled. Disable it before restoring an identity from a backup.");
      }
      const priv = parseIdentityKey(data.identity.nsec);
      await this.store.setSecret("identity_nsec", bytesToHex(priv));
      await this.store.deleteSecret("identity_vault");
      this.identityPriv = priv;
      this.vaultEnabled = false;
      this.locked = false;
      identityRestored = true;
    }
    const counts = await this.store.importBackupData(
      { settings: data.settings, ops: data.ops, note_meta: data.note_meta, outbox: data.outbox },
      this.now(),
    );
    if (this.identityPriv) {
      this.engine = await SyncEngine.create(this.store, this.identityPriv, { now: this.now });
    } else {
      await ensureBaseDefaults(this.store, this.now());
    }
    await this.notify();
    return {
      ...counts,
      backupHadIdentity: !!data.identity,
      identityRestored,
      identityReplaced: identityRestored && hadIdentityBefore,
    };
  }

  async clearLocalData(): Promise<AppSnapshot> {
    this.engine = null;
    this.identityPriv = null;
    this.locked = false;
    this.vaultEnabled = false;
    const name = this.dbName;
    await this.store.close();
    await MarkdownCityStore.deleteDatabase(name);
    this.store = await MarkdownCityStore.open(name);
    await ensureBaseDefaults(this.store, this.now());
    await this.bootstrap();
    this.onBroadcast?.({ type: "cleared" });
    const snapshot = await this.buildSnapshot();
    this.onChange?.(snapshot);
    return snapshot;
  }

  // MARK: snapshot

  async buildSnapshot(): Promise<AppSnapshot> {
    const engine = this.engine;
    const priv = this.identityPriv;
    const pubkeyHex = priv ? identityPublicKeyHex(priv) : "";
    const npub = priv ? npubOrNsec(priv).npub : "";
    const notes: Note[] = this.locked ? [] : await this.store.listNotes();
    const metaByNote: AppSnapshot["metaByNote"] = {};
    if (!this.locked) {
      for (const note of notes) {
        try {
          metaByNote[note.id] = await this.store.displaySidecar(note.id);
        } catch {
          metaByNote[note.id] = null;
        }
      }
    }
    const pending = await this.store.pendingOutbox();
    let pendingPrevious = 0;
    if (pubkeyHex) {
      for (const row of pending) {
        try {
          const wrap = parseNostrEvent(row.wrap_json);
          const p = wrap?.tags.find((t) => t.length >= 2 && t[0] === "p")?.[1];
          if (p && p !== pubkeyHex) pendingPrevious += 1;
        } catch {
          /* ignore malformed outbox row for label count */
        }
      }
    }
    let relayEntries: RelayEntry[];
    if (engine) {
      relayEntries = engine.relayEntries;
    } else {
      relayEntries = [];
      const raw = await this.store.getSetting("relay_entries");
      if (raw) {
        try {
          const arr = JSON.parse(raw);
          if (Array.isArray(arr)) {
            for (const spec of arr) {
              if (typeof spec !== "string") continue;
              try {
                relayEntries.push(parseEntrySpec(spec));
              } catch {
                /* ignore invalid legacy */
              }
            }
          }
        } catch {
          /* ignore */
        }
      }
      if (relayEntries.length === 0) relayEntries = entriesFromURLs([...DEFAULT_RELAYS]);
    }
    const lastSync = await this.store.loadLastSync();
    const metaSharingEnabled = (await this.store.getSetting("meta_sharing_enabled")) === "1";
    const sampleNoteId = (await this.store.getSetting("sample_note_id")) || null;
    const keepableNoteCount = sampleNoteId ? notes.filter((note) => note.id !== sampleNoteId).length : notes.length;
    this.seq += 1;
    return {
      ready: true,
      seq: this.seq,
      hasIdentity: !!priv || this.locked,
      locked: this.locked,
      vaultEnabled: this.vaultEnabled,
      npub,
      pubkeyHex,
      notes,
      metaByNote,
      pendingCount: pending.length,
      pendingPreviousIdentityCount: pendingPrevious,
      keepableNoteCount,
      relayText: relayEntriesText(relayEntries),
      relayEntries,
      lastSync,
      metaSharingEnabled,
    };
  }
}

function npubOrNsec(priv: Uint8Array): { npub: string; nsec: string } {
  return identityFromPrivHex(bytesToHex(priv));
}
