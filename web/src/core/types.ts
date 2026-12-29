export interface NostrEvent {
  kind: number;
  pubkey: string;
  created_at: number;
  tags: string[][];
  content: string;
  id?: string;
  sig?: string;
}

export interface Operation {
  v: number;
  op: "put" | "delete";
  id: string;
  title?: string;
  body?: string;
  tags?: string[];
  created_at?: number;
  updated_at?: number;
  deleted_at?: number;
  device: string;
  op_id: string;
}

export interface Sidecar {
  v: number;
  op: string;
  id: string;
  content_hash: string;
  summary: string;
  keywords: string[];
  model: string;
  generated_at: number;
  device: string;
  op_id: string;
}

export interface Note {
  id: string;
  title: string;
  body: string;
  tags: string[];
  created_at: number;
  updated_at: number;
  deleted: boolean;
  win_ts: number;
  win_rank: number;
  win_device: string;
  win_op_id: string;
}

export interface NoteVersion {
  op_id: string;
  timestamp: number;
  title: string;
  body: string;
  tags: string[];
  device: string;
}

export interface OutboxRow {
  seq?: number;
  note_id: string;
  op_id: string;
  wrap_event_id: string;
  wrap_json: string;
  published: boolean;
  created_at: number;
  kind: "note" | "sidecar";
}

export interface ProcessedEventRow {
  event_id: string;
  received_at: number;
}

export interface NoteMetaRow {
  note_id: string;
  op_id: string;
  rumor_id: string;
  content_hash: string;
  sidecar_json: string;
  generated_at: number;
  device: string;
}

export interface RelayEntry {
  url: string;
  read: boolean;
  write: boolean;
}

export interface RelayReplacement {
  old: string;
  new: string;
}

export interface RelayHealth {
  url: string;
  consecutiveFailures: number;
  firstFailureAt?: number | null;
  lastFailureAt?: number | null;
  lastSuccessAt?: number | null;
}

export interface RelayStatus {
  relay: string;
  publishAttempts: number;
  publishSuccesses: number;
  publishErrors: string[];
  fetchOk: boolean;
  fetchedEvents: number;
  fetchError?: string | null;
}

export interface SyncSummary {
  startedAt: number;
  finishedAt: number;
  published: number;
  pendingRemaining: number;
  fetchedEvents: number;
  appliedOps: number;
  resurrectedTitles: string[];
  duplicates: number;
  invalid: number;
  appliedMeta: number;
  relays: RelayStatus[];
  replacedRelays?: RelayReplacement[] | null;
}

export type IngestOutcome =
  | { kind: "applied"; noteId: string; op: "put" | "delete"; resurrected: boolean }
  | { kind: "appliedMeta"; noteId: string; opId: string }
  | { kind: "duplicate" }
  | { kind: "unsupported"; version?: string }
  | { kind: "invalid"; reason: string };

export interface SettingRow {
  key: string;
  value: string;
}

export interface SecretRow {
  key: string;
  value: string;
}

export const DEFAULT_RELAYS = [
  "wss://nostr.middling.mydns.jp",
  "wss://relay.ditto.pub",
  "wss://relay.coinos.io",
  "wss://nostr.data.haus",
  "wss://relay.satlantis.io",
  "wss://relay.ru.ac.th",
  "wss://relay.carlismo.mx",
  "wss://nostr.hifish.org",
  "wss://relay.grunq.com",
  "wss://relay.notoshi.win",
] as const;
