import { compareUtf8, randomOpId, randomUUID, sha256Utf8 } from "./hex";
import { escapeJsonString, jsonStringArray } from "./json";
import type { Operation } from "./types";

export const NOTE_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
export const OP_ID_RE = /^[0-9a-f]{16,64}$/;

export function isValidNoteId(id: string): boolean {
  return NOTE_ID_RE.test(id);
}

export function isValidOpId(id: string): boolean {
  return OP_ID_RE.test(id);
}

export function operationTs(op: Operation): number {
  return op.op === "put" ? (op.updated_at ?? 0) : (op.deleted_at ?? 0);
}

export function operationRank(op: Operation): number {
  return op.op === "delete" ? 1 : 0;
}

export function compareOperations(a: Operation, b: Operation): number {
  const at = operationTs(a);
  const bt = operationTs(b);
  if (at !== bt) return at < bt ? -1 : 1;
  const ar = operationRank(a);
  const br = operationRank(b);
  if (ar !== br) return ar < br ? -1 : 1;
  const ad = compareUtf8(a.device, b.device);
  if (ad !== 0) return ad;
  return compareUtf8(a.op_id, b.op_id);
}

export function operationToJSON(op: Operation): string {
  if (op.op === "put") {
    return (
      '{"v":' + op.v +
      ',"op":"put"' +
      ',"id":' + escapeJsonString(op.id) +
      ',"title":' + escapeJsonString(op.title ?? "") +
      ',"body":' + escapeJsonString(op.body ?? "") +
      ',"tags":' + jsonStringArray(op.tags ?? []) +
      ',"created_at":' + (op.created_at ?? 0) +
      ',"updated_at":' + (op.updated_at ?? 0) +
      ',"device":' + escapeJsonString(op.device) +
      ',"op_id":' + escapeJsonString(op.op_id) +
      "}"
    );
  }
  return (
    '{"v":' + op.v +
    ',"op":"delete"' +
    ',"id":' + escapeJsonString(op.id) +
    ',"deleted_at":' + (op.deleted_at ?? 0) +
    ',"device":' + escapeJsonString(op.device) +
    ',"op_id":' + escapeJsonString(op.op_id) +
    "}"
  );
}

function asSafeInt(value: unknown): number | null {
  if (typeof value !== "number" || !Number.isSafeInteger(value)) return null;
  return value;
}

function charLength(value: string): number {
  return Array.from(value).length;
}

export function parseOperation(json: string): Operation {
  let obj: unknown;
  try {
    obj = JSON.parse(json);
  } catch {
    throw new Error("invalid operation: not a JSON object");
  }
  if (!obj || typeof obj !== "object" || Array.isArray(obj)) throw new Error("invalid operation: not a JSON object");
  const dict = obj as Record<string, unknown>;
  const v = asSafeInt(dict.v);
  if (v !== 1) throw new Error("invalid operation: bad v");
  const op = dict.op;
  if (op !== "put" && op !== "delete") throw new Error("invalid operation: bad op");
  const id = dict.id;
  if (typeof id !== "string" || !isValidNoteId(id)) throw new Error("invalid operation: bad id");
  const device = dict.device;
  if (typeof device !== "string" || charLength(device) < 1 || charLength(device) > 64) throw new Error("invalid operation: bad device");
  const opId = dict.op_id;
  if (typeof opId !== "string" || !isValidOpId(opId)) throw new Error("invalid operation: bad op_id");
  if (op === "put") {
    if (typeof dict.title !== "string" || typeof dict.body !== "string") throw new Error("invalid operation: missing title/body");
    if (!Array.isArray(dict.tags)) throw new Error("invalid operation: missing tags");
    const tags: string[] = [];
    for (const t of dict.tags) {
      if (typeof t !== "string") throw new Error("invalid operation: bad tag");
      tags.push(t);
    }
    const createdAt = asSafeInt(dict.created_at);
    const updatedAt = asSafeInt(dict.updated_at);
    if (createdAt === null || updatedAt === null || createdAt <= 0 || updatedAt <= 0) throw new Error("invalid operation: bad timestamps");
    return { v: 1, op: "put", id, title: dict.title, body: dict.body, tags, created_at: createdAt, updated_at: updatedAt, device, op_id: opId };
  }
  const deletedAt = asSafeInt(dict.deleted_at);
  if (deletedAt === null || deletedAt <= 0) throw new Error("invalid operation: bad deleted_at");
  return { v: 1, op: "delete", id, deleted_at: deletedAt, device, op_id: opId };
}

export function makePutOperation(params: {
  id: string;
  title: string;
  body: string;
  tags: string[];
  createdAt: number;
  updatedAt: number;
  device: string;
  opId?: string;
}): Operation {
  return {
    v: 1,
    op: "put",
    id: params.id,
    title: params.title,
    body: params.body,
    tags: params.tags,
    created_at: params.createdAt,
    updated_at: params.updatedAt,
    device: params.device,
    op_id: params.opId ?? randomOpId(),
  };
}

export function makeDeleteOperation(params: { id: string; deletedAt: number; device: string; opId?: string }): Operation {
  return {
    v: 1,
    op: "delete",
    id: params.id,
    deleted_at: params.deletedAt,
    device: params.device,
    op_id: params.opId ?? randomOpId(),
  };
}

export function newNoteId(): string {
  return randomUUID();
}

export function newDeviceId(): string {
  return randomUUID();
}

export function operationContentHashForTest(title: string, body: string, tags: string[]): string {
  return sha256Utf8("[" + escapeJsonString(title) + "," + escapeJsonString(body) + "," + jsonStringArray(tags) + "]");
}
