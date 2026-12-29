import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { MarkdownCityStore } from "../src/core/store/store";
import { makeDeleteOperation, makePutOperation, operationToJSON, parseOperation } from "../src/core/op";
import type { Operation } from "../src/core/types";

interface PutOverrides {
  id?: string;
  title?: string;
  body?: string;
  tags?: string[];
  createdAt?: number;
  updatedAt?: number;
  device?: string;
  opId?: string;
}
interface DelOverrides {
  id?: string;
  deletedAt?: number;
  device?: string;
  opId?: string;
}

let counter = 0;
function dbName(): string {
  counter += 1;
  return "mc-store-test-" + counter + "-" + Math.random().toString(16).slice(2);
}

const NOTE = "0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10";

function put(overrides: PutOverrides = {}): Operation {
  return makePutOperation({
    id: NOTE,
    title: "T",
    body: "B",
    tags: ["t"],
    createdAt: 1000,
    updatedAt: 2000,
    device: "device-a",
    opId: "00000000000000000000000000000001",
    ...overrides,
  });
}

function del(overrides: DelOverrides = {}): Operation {
  return makeDeleteOperation({ id: NOTE, deletedAt: 3000, device: "device-b", opId: "00000000000000000000000000000002", ...overrides });
}

describe("IndexedDB store", () => {
  it("LWW total order tiebreaks and out-of-order convergence", async () => {
    const a = await MarkdownCityStore.open(dbName());
    const b = await MarkdownCityStore.open(dbName());
    const ops: [Operation, string][] = [
      [put({ updatedAt: 5000, device: "device-a", opId: "00000000000000000000000000000001" }), "r1"],
      [put({ updatedAt: 5000, device: "device-b", opId: "00000000000000000000000000000002", title: "B" }), "r2"],
      [del({ deletedAt: 5000, device: "device-a", opId: "0000000000000000000000000000000d" }), "r3"],
      [put({ updatedAt: 4999, device: "device-z", opId: "ffffffffffffffffffffffffffffffff" }), "r4"],
    ];
    for (const [op, r] of ops) await a.applyOperation(op, r);
    for (const [op, r] of [...ops].reverse()) await b.applyOperation(op, r);
    const na = await a.getNote(NOTE);
    const nb = await b.getNote(NOTE);
    expect(na).toEqual(nb);
    expect(na?.deleted).toBe(true);
    expect(na?.win_rank).toBe(1);
    expect(await a.opCount()).toBe(4);
    // duplicate op / duplicate rumor are no-ops
    expect((await a.applyOperation(ops[0][0], "r-new-id")).inserted).toBe(false);
    expect((await a.applyOperation(put({ opId: "00000000000000000000000000000009", updatedAt: 9000 }), "r1")).inserted).toBe(false);
    expect(await a.opCount()).toBe(4);
    await a.close();
    await b.close();
  });

  it("permanent tombstones and resurrection", async () => {
    const s = await MarkdownCityStore.open(dbName());
    await s.applyOperation(put({ updatedAt: 2000 }), "r1");
    expect((await s.getNote(NOTE))?.deleted).toBe(false);
    await s.applyOperation(del({ deletedAt: 3000 }), "r2");
    expect((await s.getNote(NOTE))?.deleted).toBe(true);
    expect(await s.listNotes()).toEqual([]);
    await s.applyOperation(put({ updatedAt: 2500, opId: "00000000000000000000000000000003" }), "r3");
    expect((await s.getNote(NOTE))?.deleted).toBe(true);
    await s.applyOperation(put({ updatedAt: 4000, opId: "00000000000000000000000000000004", title: "Back" }), "r4");
    const n = await s.getNote(NOTE);
    expect(n?.deleted).toBe(false);
    expect(n?.title).toBe("Back");
    expect(await s.opCount()).toBe(4);
    const versions = await s.historyVersions(NOTE);
    expect(versions.map((v) => v.timestamp)).toEqual([4000, 2500, 2000]);
    await s.close();
  });

  it("atomic local save, outbox transitions, processed dedupe and rollback", async () => {
    const s = await MarkdownCityStore.open(dbName());
    const op = put();
    const wrapId = "f".repeat(64);
    await s.storeLocalOperation({ op, rumorId: "rumor-1", wrapEventId: wrapId, wrapJson: "{}", nowMs: 123 });
    expect(await s.outboxPendingCount()).toBe(1);
    expect(await s.isProcessed(wrapId)).toBe(true);
    const pending = await s.pendingOutbox();
    expect(pending[0].note_id).toBe(NOTE);
    expect(pending[0].kind).toBe("note");
    await s.markPublished(wrapId);
    expect(await s.outboxPendingCount()).toBe(0);
    // rollback: same wrap_event_id unique conflict must abort the whole transaction
    const op2 = put({ id: "11111111-2222-4333-8444-555555555555", opId: "00000000000000000000000000000007" });
    const beforeOps = await s.opCount();
    const beforeOutbox = (await s.allOutboxRows()).length;
    await expect(s.storeLocalOperation({ op: op2, rumorId: "rumor-2", wrapEventId: wrapId, wrapJson: "{}", nowMs: 456 })).rejects.toBeTruthy();
    expect(await s.opCount()).toBe(beforeOps);
    expect((await s.allOutboxRows()).length).toBe(beforeOutbox);
    expect(await s.getNote(op2.id)).toBeNull();
    await s.close();
  });

  it("commitIngestOperation dedupes by processed event, rumor id and op id", async () => {
    const s = await MarkdownCityStore.open(dbName());
    const op = put();
    const r1 = await s.commitIngestOperation({ wrapEventId: "w1", op, rumorId: "r1", nowMs: 1 });
    expect(r1.outcome).toBe("applied");
    const r2 = await s.commitIngestOperation({ wrapEventId: "w1", op, rumorId: "r1", nowMs: 2 });
    expect(r2.outcome).toBe("duplicate");
    const r3 = await s.commitIngestOperation({ wrapEventId: "w2", op, rumorId: "r1", nowMs: 3 });
    expect(r3.outcome).toBe("duplicate");
    expect(await s.isProcessed("w2")).toBe(true);
    // resurrection reporting: put beats tombstone
    await s.commitIngestOperation({ wrapEventId: "w3", op: del({ deletedAt: 3000 }), rumorId: "r3", nowMs: 4 });
    const r4 = await s.commitIngestOperation({ wrapEventId: "w4", op: put({ updatedAt: 5000, opId: "00000000000000000000000000000005" }), rumorId: "r4", nowMs: 5 });
    expect(r4.outcome).toBe("applied");
    expect(r4.resurrected).toBe(true);
    await s.close();
  });

  it("mc2 sidecars: winner selection, stale metadata, restore matching", async () => {
    const s = await MarkdownCityStore.open(dbName());
    await s.applyOperation(put({ title: "Groceries", body: "# List\n\n- milk", tags: ["todo"], updatedAt: 2000 }), "r1");
    const { contentHash } = await import("../src/core/sidecar");
    const hash = contentHash("Groceries", "# List\n\n- milk", ["todo"]);
    const mk = (opId: string, generatedAt: number, summary: string, device = "dev-a") => ({
      v: 2, op: "meta", id: NOTE, content_hash: hash, summary, keywords: ["k"], model: "m", generated_at: generatedAt, device, op_id: opId,
    });
    expect(await s.applySidecar(mk("00000000000000000000000000000001", 100, "old") as any, "sr1")).toBe(true);
    expect(await s.applySidecar(mk("00000000000000000000000000000001", 100, "old") as any, "sr1")).toBe(false);
    expect(await s.applySidecar(mk("00000000000000000000000000000002", 100, "newer", "dev-b") as any, "sr2")).toBe(true);
    expect((await s.displaySidecar(NOTE))?.summary).toBe("newer");
    expect((await s.allSidecars(NOTE)).length).toBe(2);
    // stale after body change
    await s.applyOperation(put({ title: "Groceries", body: "# List\n\n- eggs", tags: ["todo"], updatedAt: 2500, opId: "00000000000000000000000000000009" }), "r2");
    expect(await s.displaySidecar(NOTE)).toBeNull();
    expect((await s.allSidecars(NOTE)).length).toBe(2);
    // returns to earlier exact revision -> old sidecar displayable again
    await s.applyOperation(put({ title: "Groceries", body: "# List\n\n- milk", tags: ["todo"], updatedAt: 3000, opId: "0000000000000000000000000000000a" }), "r3");
    expect((await s.displaySidecar(NOTE))?.summary).toBe("newer");
    await s.close();
  });

  it("commitIngestSidecar leaves mc1 state untouched", async () => {
    const s = await MarkdownCityStore.open(dbName());
    await s.applyOperation(put({ updatedAt: 2000 }), "r1");
    const { contentHash } = await import("../src/core/sidecar");
    const hash = contentHash("T", "B", ["t"]);
    const sc: any = { v: 2, op: "meta", id: NOTE, content_hash: hash, summary: "S", keywords: [], model: "m", generated_at: 5, device: "d", op_id: "00000000000000000000000000000003" };
    expect((await s.commitIngestSidecar({ wrapEventId: "sw1", sidecar: sc, rumorId: "srumor", nowMs: 1 })).outcome).toBe("applied");
    expect((await s.commitIngestSidecar({ wrapEventId: "sw1", sidecar: sc, rumorId: "srumor", nowMs: 2 })).outcome).toBe("duplicate");
    expect(await s.opCount()).toBe(1);
    expect((await s.getNote(NOTE))?.body).toBe("B");
    expect(await s.noteMetaCount()).toBe(1);
    await s.close();
  });
});
