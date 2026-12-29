import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { AppService } from "../src/core/app/appService";
import { parseNostrEvent } from "../src/core/event";
import { identityFromPrivHex } from "../src/core/identity";

let counter = 0;
function dbName(): string {
  counter += 1;
  return "mc-import-test-" + counter + "-" + Math.random().toString(16).slice(2);
}

describe("identity import content handling", () => {
  it("silently drops a browser that only has the example note", async () => {
    const service = await AppService.create({ dbName: dbName() });
    await service.bootstrap();
    const before = await service.buildSnapshot();
    expect(before.notes).toHaveLength(1);
    expect(before.notes[0].body).toContain("Welcome to Markdown City");
    expect(before.keepableNoteCount).toBe(0);

    const target = identityFromPrivHex("44".repeat(32));
    const after = await service.importIdentity(target.nsec);
    expect(after.notes).toHaveLength(0);
    expect(after.pendingCount).toBe(0);
    expect(after.keepableNoteCount).toBe(0);
    expect(await service.getSecretIdentity()).toBe(target.nsec);
    await service.getStore().close();
  });

  it("requires a keep/drop decision for user notes and re-wraps kept notes as new notes", async () => {
    const service = await AppService.create({ dbName: dbName() });
    await service.bootstrap();
    const created = await service.createNote();
    const saved = await service.saveNote(created.id, "# Keep Me\n\nkeep canary body", ["keep-tag"]);
    const snapshotBefore = await service.buildSnapshot();
    expect(snapshotBefore.notes).toHaveLength(2);
    expect(snapshotBefore.keepableNoteCount).toBe(1);

    const target = identityFromPrivHex("55".repeat(32));
    await expect(service.importIdentity(target.nsec)).rejects.toThrow("Choose whether to keep or drop local notes");
    const stillThere = await service.buildSnapshot();
    expect(stillThere.notes).toHaveLength(2);
    expect(await service.getSecretIdentity()).not.toBe(target.nsec);

    const kept = await service.importIdentity(target.nsec, undefined, true);
    expect(kept.notes).toHaveLength(1);
    const note = kept.notes[0];
    expect(note.id).not.toBe(saved.id);
    expect(note.title).toBe("Keep Me");
    expect(note.body).toBe("# Keep Me\n\nkeep canary body");
    expect(note.tags).toEqual(["keep-tag"]);
    expect(await service.getSecretIdentity()).toBe(target.nsec);
    expect(kept.keepableNoteCount).toBe(1);

    const outbox = await service.getStore().pendingOutbox();
    expect(outbox).toHaveLength(1);
    expect(outbox[0].note_id).toBe(note.id);
    const wrap = parseNostrEvent(outbox[0].wrap_json);
    expect(wrap?.tags.some((tag) => tag[0] === "p" && tag[1] === target.pubHex)).toBe(true);
    expect(await service.getStore().opCount()).toBe(1);

    const target2 = identityFromPrivHex("66".repeat(32));
    const dropped = await service.importIdentity(target2.nsec, undefined, false);
    expect(dropped.notes).toHaveLength(0);
    expect(dropped.pendingCount).toBe(0);
    expect(dropped.keepableNoteCount).toBe(0);
    expect(await service.getStore().opCount()).toBe(0);
    expect(await service.getStore().pendingOutbox()).toHaveLength(0);
    expect(await service.getSecretIdentity()).toBe(target2.nsec);
    await service.getStore().close();
  });

  it("silently drops an edited example note instead of prompting", async () => {
    const service = await AppService.create({ dbName: dbName() });
    await service.bootstrap();
    const before = await service.buildSnapshot();
    const sample = before.notes[0];
    await service.saveNote(sample.id, "# Welcome to Markdown City\n\nEdited example", ["sample"]);
    const edited = await service.buildSnapshot();
    expect(edited.notes).toHaveLength(1);
    expect(edited.keepableNoteCount).toBe(0);

    const target = identityFromPrivHex("77".repeat(32));
    const after = await service.importIdentity(target.nsec);
    expect(after.notes).toHaveLength(0);
    expect(after.pendingCount).toBe(0);
    expect(await service.getSecretIdentity()).toBe(target.nsec);
    await service.getStore().close();
  });
});
