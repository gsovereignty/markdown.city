import { randomBytes } from "./hex";
import {
  PBKDF2_DEFAULT_ITERATIONS,
  aesGcmDecrypt,
  aesGcmEncrypt,
  base64ToBytes,
  bytesToBase64,
  deriveAesKey,
} from "./cryptoUtils";
import { parseIdentityKey } from "./identity";
import type { NoteMetaRow, OutboxRow, RelayEntry } from "./types";

export const BACKUP_FORMAT = "markdown-city-web-backup";
export const BACKUP_VERSION = 1;
export const BACKUP_MIN_ITERATIONS = 1000;
export const BACKUP_MAX_ITERATIONS = 10_000_000;

export interface BackupOpRow {
  note_id: string;
  op_id: string;
  rumor_id: string;
  op_json: string;
  ts: number;
  rank: number;
  device: string;
}

export interface BackupData {
  format: "markdown-city-backup-data";
  version: 1;
  exportedAt: number;
  identity?: { nsec: string };
  settings: Record<string, string>;
  ops: BackupOpRow[];
  note_meta: NoteMetaRow[];
  outbox: OutboxRow[];
}

export interface BackupHeader {
  format: string;
  version: number;
  createdAt: number;
  includesIdentity: boolean;
  kdf: { name: string; iterations: number; salt: string };
  cipher: { name: string; nonce: string };
}

interface BackupEnvelope extends BackupHeader {
  ciphertext: string;
}

function headerAAD(header: BackupHeader): Uint8Array {
  const canonical =
    '{"format":' + JSON.stringify(header.format) +
    ',"version":' + header.version +
    ',"createdAt":' + header.createdAt +
    ',"includesIdentity":' + (header.includesIdentity ? "true" : "false") +
    ',"kdf":{"name":' + JSON.stringify(header.kdf.name) +
    ',"iterations":' + header.kdf.iterations +
    ',"salt":' + JSON.stringify(header.kdf.salt) +
    '},"cipher":{"name":' + JSON.stringify(header.cipher.name) +
    ',"nonce":' + JSON.stringify(header.cipher.nonce) + "}}";
  return new TextEncoder().encode(canonical);
}

export async function encryptBackup(data: BackupData, passphrase: string, iterations: number = PBKDF2_DEFAULT_ITERATIONS): Promise<string> {
  if (!passphrase || passphrase.length < 1) throw new Error("a backup passphrase is required");
  validateIterations(iterations);
  const salt = randomBytes(16);
  const nonce = randomBytes(12);
  const key = await deriveAesKey(passphrase, salt, iterations);
  const header: BackupHeader = {
    format: BACKUP_FORMAT,
    version: BACKUP_VERSION,
    createdAt: Date.now(),
    includesIdentity: !!data.identity,
    kdf: { name: "PBKDF2-SHA-256", iterations, salt: bytesToBase64(salt) },
    cipher: { name: "AES-GCM-256", nonce: bytesToBase64(nonce) },
  };
  const plaintext = new TextEncoder().encode(JSON.stringify(data));
  const ciphertext = await aesGcmEncrypt(key, nonce, plaintext, headerAAD(header));
  const envelope: BackupEnvelope = { ...header, ciphertext: bytesToBase64(ciphertext) };
  return JSON.stringify(envelope, null, 2) + "\n";
}

export async function decryptBackup(content: string, passphrase: string): Promise<BackupData> {
  let parsed: unknown;
  try {
    parsed = JSON.parse(content);
  } catch {
    throw new Error("Backup file is not valid JSON");
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("Backup file is invalid");
  const env = parsed as Record<string, unknown>;
  if (env.format !== BACKUP_FORMAT) throw new Error("Unrecognized backup format");
  if (env.version !== BACKUP_VERSION) throw new Error("Unsupported backup version");
  if (typeof env.createdAt !== "number" || !Number.isSafeInteger(env.createdAt)) throw new Error("Backup header is invalid");
  if (typeof env.includesIdentity !== "boolean") throw new Error("Backup header is invalid");
  const kdf = env.kdf as Record<string, unknown> | undefined;
  const cipher = env.cipher as Record<string, unknown> | undefined;
  if (!kdf || typeof kdf !== "object" || kdf.name !== "PBKDF2-SHA-256") throw new Error("Unsupported backup key derivation");
  if (typeof kdf.iterations !== "number" || !Number.isSafeInteger(kdf.iterations)) throw new Error("Backup KDF parameters are invalid");
  validateIterations(kdf.iterations);
  if (typeof kdf.salt !== "string") throw new Error("Backup salt is invalid");
  if (!cipher || typeof cipher !== "object" || cipher.name !== "AES-GCM-256") throw new Error("Unsupported backup cipher");
  if (typeof cipher.nonce !== "string") throw new Error("Backup nonce is invalid");
  if (typeof env.ciphertext !== "string") throw new Error("Backup ciphertext is missing");
  const salt = base64ToBytes(kdf.salt);
  const nonce = base64ToBytes(cipher.nonce);
  const ciphertext = base64ToBytes(env.ciphertext);
  if (!salt || salt.length !== 16) throw new Error("Backup salt is invalid");
  if (!nonce || nonce.length !== 12) throw new Error("Backup nonce is invalid");
  if (!ciphertext || ciphertext.length < 16) throw new Error("Backup ciphertext is invalid");
  const header: BackupHeader = {
    format: BACKUP_FORMAT,
    version: BACKUP_VERSION,
    createdAt: env.createdAt,
    includesIdentity: env.includesIdentity,
    kdf: { name: "PBKDF2-SHA-256", iterations: kdf.iterations, salt: kdf.salt },
    cipher: { name: "AES-GCM-256", nonce: cipher.nonce },
  };
  let key: CryptoKey;
  try {
    key = await deriveAesKey(passphrase, salt, kdf.iterations);
  } catch {
    throw new Error("Could not derive backup key");
  }
  let plain: Uint8Array;
  try {
    plain = await aesGcmDecrypt(key, nonce, ciphertext, headerAAD(header));
  } catch {
    throw new Error("Wrong passphrase or corrupted backup file");
  }
  let data: unknown;
  try {
    data = JSON.parse(new TextDecoder().decode(plain));
  } catch {
    throw new Error("Backup payload is not valid JSON");
  }
  return validateBackupPayload(data);
}

function validateIterations(value: number): void {
  if (!Number.isSafeInteger(value) || value < BACKUP_MIN_ITERATIONS || value > BACKUP_MAX_ITERATIONS) {
    throw new Error("Backup KDF iteration count is out of range");
  }
}

function isSafeInt(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value);
}

function validateBackupPayload(data: unknown): BackupData {
  if (!data || typeof data !== "object" || Array.isArray(data)) throw new Error("Backup payload is invalid");
  const d = data as Record<string, unknown>;
  if (d.format !== "markdown-city-backup-data") throw new Error("Backup payload format is invalid");
  if (d.version !== 1) throw new Error("Backup payload version is unsupported");
  if (!isSafeInt(d.exportedAt)) throw new Error("Backup payload timestamp is invalid");
  if (d.identity !== undefined) {
    if (!d.identity || typeof d.identity !== "object" || Array.isArray(d.identity)) throw new Error("Backup identity is invalid");
    const nsec = (d.identity as Record<string, unknown>).nsec;
    if (typeof nsec !== "string") throw new Error("Backup identity is invalid");
    parseIdentityKey(nsec);
  }
  const settings: Record<string, string> = {};
  if (!d.settings || typeof d.settings !== "object" || Array.isArray(d.settings)) throw new Error("Backup settings are invalid");
  for (const [k, v] of Object.entries(d.settings as Record<string, unknown>)) {
    if (typeof v !== "string") throw new Error("Backup settings are invalid");
    settings[k] = v;
  }
  if (!Array.isArray(d.ops)) throw new Error("Backup ops are invalid");
  const ops: BackupOpRow[] = [];
  for (const raw of d.ops) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw new Error("Backup ops are invalid");
    const o = raw as Record<string, unknown>;
    if (typeof o.note_id !== "string" || typeof o.op_id !== "string" || typeof o.rumor_id !== "string" || typeof o.op_json !== "string" || typeof o.device !== "string") {
      throw new Error("Backup ops are invalid");
    }
    if (!isSafeInt(o.ts) || !isSafeInt(o.rank)) throw new Error("Backup ops are invalid");
    ops.push({ note_id: o.note_id, op_id: o.op_id, rumor_id: o.rumor_id, op_json: o.op_json, ts: o.ts, rank: o.rank, device: o.device });
  }
  if (!Array.isArray(d.note_meta)) throw new Error("Backup note metadata is invalid");
  const noteMeta: NoteMetaRow[] = [];
  for (const raw of d.note_meta) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw new Error("Backup note metadata is invalid");
    const m = raw as Record<string, unknown>;
    if (
      typeof m.note_id !== "string" || typeof m.op_id !== "string" || typeof m.rumor_id !== "string" ||
      typeof m.content_hash !== "string" || typeof m.sidecar_json !== "string" || typeof m.device !== "string" || !isSafeInt(m.generated_at)
    ) {
      throw new Error("Backup note metadata is invalid");
    }
    noteMeta.push({
      note_id: m.note_id, op_id: m.op_id, rumor_id: m.rumor_id, content_hash: m.content_hash,
      sidecar_json: m.sidecar_json, generated_at: m.generated_at, device: m.device,
    });
  }
  if (!Array.isArray(d.outbox)) throw new Error("Backup outbox is invalid");
  const outbox: OutboxRow[] = [];
  for (const raw of d.outbox) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw new Error("Backup outbox is invalid");
    const o = raw as Record<string, unknown>;
    if (
      typeof o.note_id !== "string" || typeof o.op_id !== "string" || typeof o.wrap_event_id !== "string" ||
      typeof o.wrap_json !== "string" || typeof o.published !== "boolean" || !isSafeInt(o.created_at) ||
      (o.kind !== "note" && o.kind !== "sidecar")
    ) {
      throw new Error("Backup outbox is invalid");
    }
    outbox.push({
      note_id: o.note_id, op_id: o.op_id, wrap_event_id: o.wrap_event_id, wrap_json: o.wrap_json,
      published: o.published, created_at: o.created_at, kind: o.kind,
    });
  }
  const out: BackupData = { format: "markdown-city-backup-data", version: 1, exportedAt: d.exportedAt, settings, ops, note_meta: noteMeta, outbox };
  if (d.identity) out.identity = { nsec: (d.identity as { nsec: string }).nsec };
  return out;
}

export type BackupSettingsSnapshot = Record<string, string>;
export type BackupRelayEntry = RelayEntry;
