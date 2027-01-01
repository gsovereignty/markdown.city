import type { Note, RelayEntry, Sidecar, SyncSummary } from "../types";

export interface AppSnapshot {
  ready: boolean;
  seq: number;
  hasIdentity: boolean;
  locked: boolean;
  vaultEnabled: boolean;
  npub: string;
  pubkeyHex: string;
  notes: Note[];
  metaByNote: Record<string, Sidecar | null>;
  pendingCount: number;
  pendingPreviousIdentityCount: number;
  keepableNoteCount: number;
  relayText: string;
  relayEntries: RelayEntry[];
  mediaServers: string[];
  mediaListDirty: boolean;
  mediaLastSyncedAt: number | null;
  lastSync: SyncSummary | null;
  metaSharingEnabled: boolean;
}

export function emptySnapshot(): AppSnapshot {
  return {
    ready: false,
    seq: 0,
    hasIdentity: false,
    locked: false,
    vaultEnabled: false,
    npub: "",
    pubkeyHex: "",
    notes: [],
    metaByNote: {},
    pendingCount: 0,
    pendingPreviousIdentityCount: 0,
    keepableNoteCount: 0,
    relayText: "",
    relayEntries: [],
    mediaServers: [],
    mediaListDirty: false,
    mediaLastSyncedAt: null,
    lastSync: null,
    metaSharingEnabled: false,
  };
}
