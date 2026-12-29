import { test, expect } from "./fixtures";
import { openWrap } from "../src/core/giftwrap";
import { parseNostrEvent } from "../src/core/event";
import { parseIdentityInput } from "../src/core/pairing";
import {
  configureRelay,
  createIdentity,
  createNote,
  deleteOpenNote,
  dumpIdb,
  editNote,
  ensureReadingMode,
  enterEditMode,
  expectEditorSource,
  getFreePort,
  signInWithQr,
  openNote,
  publishSidecarToRelay,
  startRelay,
  syncAndWait,
} from "./helpers";

function storedKinds(records: Array<Record<string, unknown>>): number[] {
  const kinds: number[] = [];
  for (const rec of records) {
    if (rec.dir === "stored" && rec.event && typeof rec.event === "object") {
      const ev = rec.event as { kind?: number };
      if (typeof ev.kind === "number") kinds.push(ev.kind);
    }
  }
  return kinds;
}

function decryptStoredWraps(records: Array<Record<string, unknown>>, nsec: string) {
  const priv = parseIdentityInput(nsec).privKey;
  const opened: Array<ReturnType<typeof openWrap>> = [];
  for (const rec of records) {
    if (rec.dir !== "stored" || !rec.event) continue;
    const ev = rec.event as { kind?: number };
    if (ev.kind !== 1059) continue;
    const parsed = parseNostrEvent(JSON.stringify(rec.event));
    expect(parsed).not.toBeNull();
    opened.push(openWrap(parsed!, priv));
  }
  return opened;
}

test("two isolated browser contexts converge through local relay with capture leak checks, remote-change banner, and mc2 sidecar display", async ({
  browser,
  staticServer,
  relay,
}) => {
  const contextA = await browser.newContext();
  const contextB = await browser.newContext();
  const pageA = await contextA.newPage();
  const pageB = await contextB.newPage();
  const dialogsB: string[] = [];
  pageB.on("dialog", (dialog) => {
    dialogsB.push(dialog.message());
    void dialog.dismiss();
  });
  try {
    const { nsec } = await createIdentity(pageA, staticServer.url, { reveal: true });
    expect(nsec).toMatch(/^nsec1/);
    await configureRelay(pageA, relay.url);

    const bodyA = "# Sync Note\n\nfrom A canary-body-A-7f3a";
    await createNote(pageA, bodyA, "canary-tag-A");
    await syncAndWait(pageA);
    await expect(pageA.locator(".sidebar")).toContainText("Pending 0");
    await expect(pageA.locator(".sync-summary")).toContainText("Synced:");

    const dbA = await dumpIdb(pageA);
    const noteRowA = dbA.notes.find((n) => typeof n.body === "string" && n.body.includes("Sync Note"));
    expect(noteRowA).toBeTruthy();
    const noteId = String(noteRowA!.id);
    expect(noteId).toMatch(/^[0-9a-f-]{36}$/);

    // Relay capture: ciphertext only, no note plaintext canaries.
    const capture1 = relay.readRawCapture();
    for (const canary of ["Sync Note", "from A", "canary-body-A-7f3a", "canary-tag-A", noteId, nsec!, "Welcome to Markdown City"]) {
      expect(capture1).not.toContain(canary);
    }
    const records1 = relay.readCapture();
    const kinds1 = storedKinds(records1);
    expect(kinds1).toContain(1059);
    expect(kinds1).toContain(10002);
    for (const kind of kinds1) expect([1059, 10002]).toContain(kind);
    const opened1 = decryptStoredWraps(records1, nsec!);
    const opBodies = opened1
      .filter((o): o is Extract<ReturnType<typeof openWrap>, { kind: "operation" }> => o.kind === "operation")
      .map((o) => o.op.body ?? "");
    expect(opBodies).toContain(bodyA);

    // Second context imports the same nsec against the local relay; sign-in starts syncing
    // immediately, so A's note arrives without pressing Sync.
    await pageB.goto(staticServer.url);
    await pageB.locator(".sidebar .brand").waitFor({ timeout: 15000 });
    await configureRelay(pageB, relay.url);
    await signInWithQr(pageB, staticServer.url, nsec!);
    await expect(pageB.locator(".sidebar .sync-summary")).toContainText("Synced:", { timeout: 30000 });
    await expect(pageB.locator(".sidebar .note-item", { hasText: "Sync Note" })).toBeVisible({ timeout: 15000 });
    await openNote(pageB, "Sync Note");
    await expect(pageB.locator(".reader .markdown-body")).toContainText("from A canary-body-A-7f3a");
    await expect(pageB.locator(".reader .markdown-body")).toContainText("canary-body-A-7f3a");

    // B edits, A syncs and sees the edit.
    await editNote(pageB, "# Sync Note\n\nedited on B canary-body-B-91ac", "canary-tag-B");
    await syncAndWait(pageB);
    await syncAndWait(pageA);
    await expect(pageA.locator(".sidebar .note-item", { hasText: "Sync Note" })).toBeVisible();
    // Open the note in reader mode on A to verify the synced body.
    await pageA.getByRole("button", { name: "Reading mode" }).click();
    await expect(pageA.locator(".reader .markdown-body")).toContainText("edited on B canary-body-B-91ac");

    // Unsaved draft on A receives a remote change: banner preserves draft.
    await pageA.getByRole("button", { name: "Edit note" }).click();
    await pageA.locator("#note-body").fill("# Sync Note\n\nA dirty prompt");
    await editNote(pageB, "# Sync Note\n\nB newer remote");
    await syncAndWait(pageB);
    await syncAndWait(pageA);
    await expect(pageA.locator(".banner.warn")).toContainText("changed on another device");
    await expectEditorSource(pageA, "# Sync Note\n\nA dirty prompt");
    await pageA.locator(".banner.warn").getByRole("button", { name: "Save draft" }).click();
    await expect(pageA.locator(".note-pane")).toContainText("Saved locally — queued for sync.");
    await syncAndWait(pageA);
    await syncAndWait(pageB);
    await openNote(pageB, "Sync Note");
    await ensureReadingMode(pageB);
    await expect(pageB.locator(".reader .markdown-body")).toContainText("A dirty prompt");

    // Native-style mc2 sidecar published to the relay is ingested and displayed as plain text.
    const summary = 'AI summary with <img src=x onerror=alert(1)> and <b>bold</b> canary-summary-55';
    const noteRow = (await dumpIdb(pageB)).notes.find((n) => n.id === noteId) as {
      title: string;
      body: string;
      tags: string[];
    };
    expect(noteRow.body).toBe("# Sync Note\n\nA dirty prompt");
    await publishSidecarToRelay(
      relay.url,
      nsec!,
      noteId,
      noteRow.title,
      noteRow.body,
      noteRow.tags,
      summary,
      ["alpha", "beta"],
      "native-test-model",
    );
    await syncAndWait(pageB);
    await openNote(pageB, "Sync Note");
    await ensureReadingMode(pageB);
    const sidecar = pageB.locator(".sidecar-card");
    await expect(sidecar).toBeVisible({ timeout: 15000 });
    await expect(sidecar).toContainText("machine-generated");
    await expect(sidecar).toContainText("AI summary with <img src=x onerror=alert(1)> and <b>bold</b>");
    await expect(sidecar).toContainText("alpha, beta");
    await expect(sidecar.locator("img")).toHaveCount(0);
    await expect(sidecar.locator("b")).toHaveCount(0);
    await pageB.waitForTimeout(50);
    expect(dialogsB).toEqual([]);
    const capture2 = relay.readRawCapture();
    expect(capture2).not.toContain("canary-summary-55");
    expect(capture2).not.toContain("native-test-model");
    expect(capture2).not.toContain("AI summary with");

    // Remote delete while A has a dirty draft: banner offers Save as new note.
    await enterEditMode(pageA);
    await pageA.locator("#note-body").fill("# Sync Note\n\nDeleted on B draft");
    await openNote(pageB, "Sync Note");
    await deleteOpenNote(pageB);
    await syncAndWait(pageB);
    await syncAndWait(pageA);
    await expect(pageA.locator(".banner.danger")).toContainText("deleted on another device");
    await pageA.locator(".banner.danger").getByRole("button", { name: "Save as new note" }).click();
    await expect(pageA.locator(".global-notice")).toContainText("Saved as a new note — queued for sync.");
    await expectEditorSource(pageA, "# Sync Note\n\nDeleted on B draft");
    await syncAndWait(pageA);
    await expect(pageA.locator(".sidebar .note-item", { hasText: "Deleted on B draft" })).toBeVisible();
    await expect(pageA.locator(".sidebar")).not.toContainText("A dirty prompt");
    await syncAndWait(pageB);
    await expect(pageB.locator(".sidebar .note-item", { hasText: "Deleted on B draft" })).toBeVisible();
    await expect(pageB.locator(".sidebar")).not.toContainText("A dirty prompt");
  } finally {
    await contextA.close();
    await contextB.close();
  }
});

test("pending wraps stay queued when relay is unreachable and republish unchanged after it recovers", async ({
  page,
  staticServer,
}) => {
  const port = await getFreePort();
  const relayUrl = "ws://127.0.0.1:" + port;
  await createIdentity(page, staticServer.url);
  await configureRelay(page, relayUrl);
  await createNote(page, "# Pending Note\n\npending canary body");
  const pendingBefore = await dumpIdb(page);
  expect(pendingBefore.notes.length).toBe(2);

  await syncAndWait(page, 60000);
  await expect(page.locator(".sidebar .sync-summary")).toContainText("Sync failed: no relay reachable", { timeout: 15000 });
  await expect(page.locator(".sidebar")).toContainText("Pending 3");
  await expect(page.locator(".sidebar .note-item", { hasText: "Pending Note" })).toBeVisible();

  const relay = await startRelay({ port });
  try {
    await syncAndWait(page, 60000);
    await expect(page.locator(".sidebar")).toContainText("Pending 0");
    await expect(page.locator(".sidebar .sync-summary")).toContainText("published 3", { timeout: 15000 });
    const records = relay.readCapture();
    const kinds = storedKinds(records);
    expect(kinds.filter((k) => k === 1059).length).toBe(3);
    expect(kinds).toContain(10002);
    const raw = relay.readRawCapture();
    for (const canary of ["Pending Note", "pending canary body", "Welcome to Markdown City"]) {
      expect(raw).not.toContain(canary);
    }
  } finally {
    await relay.stop();
  }
});
