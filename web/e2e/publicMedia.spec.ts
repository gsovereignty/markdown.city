import { createHash } from "node:crypto";
import { createServer as createNetServer, type Socket } from "node:net";
import { nip19 } from "nostr-tools";
import { test, expect } from "./fixtures";
import {
  startRelay,
  createIdentity,
  configureRelay,
  createNote,
  openSettings,
  closeSettings,
  syncAndWait,
  readEditorSource,
  startBlossomServer,
  type LocalRelay,
} from "./helpers";
import { signEvent, signedEventJSON, verifyEvent } from "../src/core/event";
import { hexToBytes } from "../src/core/hex";
import { identityPublicKeyHex } from "../src/core/identity";
import { parseIdentityInput } from "../src/core/pairing";
import type { NostrEvent } from "../src/core/types";

const PNG_BYTES = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
  "base64",
);
const PNG_HASH = createHash("sha256").update(PNG_BYTES).digest("hex");
const FOREIGN_PRIV_HEX = "44".repeat(32);

function publicUrl(baseUrl: string, hash: string, relay: LocalRelay): string {
  return baseUrl + hash + "?relay=" + encodeURIComponent(relay.url);
}

function storedEvents(relay: LocalRelay): Array<Record<string, unknown>> {
  return relay
    .readCapture()
    .filter((record) => record.dir === "stored")
    .map((record) => record.event as Record<string, unknown>);
}

function storedDocuments(relay: LocalRelay): NostrEvent[] {
  return storedEvents(relay).filter((event) => event.kind === 30023) as unknown as NostrEvent[];
}

function storedKind(relay: LocalRelay, kind: number): NostrEvent[] {
  return storedEvents(relay).filter((event) => event.kind === kind) as unknown as NostrEvent[];
}

function sendEventToRelay(relayUrl: string, event: NostrEvent): Promise<void> {
  const payload = JSON.parse(signedEventJSON(event)) as Record<string, unknown>;
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(relayUrl);
    const timer = setTimeout(() => {
      try {
        ws.close();
      } catch {
        /* ignore */
      }
      reject(new Error("relay publish timeout"));
    }, 10000);
    ws.onopen = () => {
      ws.send(JSON.stringify(["EVENT", payload]));
    };
    ws.onmessage = (message) => {
      try {
        const parsed = JSON.parse(String(message.data));
        if (Array.isArray(parsed) && parsed[0] === "OK" && parsed[1] === event.id) {
          clearTimeout(timer);
          ws.close();
          if (parsed[2] === true) resolve();
          else reject(new Error("relay rejected event: " + String(parsed[3] ?? "")));
        }
      } catch {
        /* ignore */
      }
    };
    ws.onerror = () => {
      clearTimeout(timer);
      reject(new Error("websocket error publishing event"));
    };
  });
}

async function applyMediaServers(page: import("@playwright/test").Page, servers: string[]): Promise<void> {
  await openSettings(page);
  const section = page.locator('.settings-section[aria-label="Media servers (Blossom)"]');
  await expect(section).toBeVisible();
  for (const server of servers) {
    await section.locator("#media-server-url").fill(server);
    await section.getByRole("button", { name: "Add server", exact: true }).click();
    await expect(section.locator(".media-settings-item code", { hasText: server })).toBeVisible();
  }
  await section.getByRole("button", { name: "Save media servers", exact: true }).click();
  await expect(page.locator(".global-notice")).toContainText("Blossom servers saved", { timeout: 15000 });
  await closeSettings(page);
}

async function uploadImageToEditor(
  page: import("@playwright/test").Page,
  blossomUrl: string,
  filename: string = "pixel.png",
): Promise<string> {
  await page.locator('input[type="file"]').setInputFiles({
    name: filename,
    mimeType: "image/png",
    buffer: PNG_BYTES,
  });
  await expect(page.locator(".pane-messages")).toContainText("Image uploaded to " + blossomUrl, { timeout: 20000 });
  return blossomUrl + "/" + PNG_HASH + ".png";
}

async function createNoteWithImage(page: import("@playwright/test").Page, blossomUrl: string, body: string): Promise<string> {
  await createNote(page, body, "markdown, photo");
  const url = await uploadImageToEditor(page, blossomUrl);
  const source = await readEditorSource(page);
  expect(source).toContain("![" + "pixel" + "](" + url + ")");
  await page.getByRole("button", { name: "Save note" }).click();
  await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.", { timeout: 15000 });
  return url;
}

function tagValues(event: NostrEvent, name: string): string[][] {
  return event.tags.filter((tag) => tag[0] === name);
}

test("media server settings validate input, publish kind 10063 on Sync, and never publish an empty list", async ({
  page,
  staticServer,
  relay,
  blossom,
}) => {
  await createIdentity(page, staticServer.url);
  await configureRelay(page, relay.url);

  await openSettings(page);
  const section = page.locator('.settings-section[aria-label="Media servers (Blossom)"]');
  await expect(section).toBeVisible();
  await expect(section).toContainText("Markdown City has no default server");
  await expect(section.locator(".media-settings-sync")).toContainText("kind 10063 last synced: never");

  // Plain HTTP is rejected unless it is loopback in dev/E2E.
  await section.locator("#media-server-url").fill("http://blossom.example");
  await section.getByRole("button", { name: "Add server", exact: true }).click();
  await expect(section.getByRole("alert")).toContainText("Enter an HTTPS Blossom server origin");
  await expect(section.locator(".media-settings-item")).toHaveCount(0);

  await section.locator("#media-server-url").fill(blossom.url);
  await section.getByRole("button", { name: "Add server", exact: true }).click();
  await expect(section.locator(".media-settings-item code")).toHaveText(blossom.url);
  await section.getByRole("button", { name: "Save media servers", exact: true }).click();
  await expect(page.locator(".global-notice")).toContainText("Blossom servers saved", { timeout: 15000 });
  await expect(section.locator(".media-settings-sync")).toContainText("pending publish on next Sync");
  await closeSettings(page);

  await syncAndWait(page);
  const lists = storedKind(relay, 10063);
  expect(lists).toHaveLength(1);
  expect(verifyEvent(lists[0])).toBe(true);
  expect(lists[0].content).toBe("");
  expect(lists[0].tags).toEqual([["server", blossom.url]]);

  await openSettings(page);
  const reopened = page.locator('.settings-section[aria-label="Media servers (Blossom)"]');
  await expect(reopened.locator(".media-settings-sync")).not.toContainText("pending publish");
  await expect(reopened.locator(".media-settings-sync")).not.toContainText("never");

  // Clearing the list does not publish an empty kind-10063 event and does not re-import the old one.
  await reopened.getByRole("button", { name: "Remove " + blossom.url }).click();
  await expect(reopened.locator(".media-settings-empty")).toBeVisible();
  await reopened.getByRole("button", { name: "Save media servers", exact: true }).click();
  await expect(page.locator(".global-notice")).toContainText("Blossom servers saved", { timeout: 15000 });
  await expect(reopened.locator(".media-settings-sync")).not.toContainText("pending publish");
  await closeSettings(page);

  await syncAndWait(page);
  expect(storedKind(relay, 10063)).toHaveLength(1);
  await openSettings(page);
  const afterClear = page.locator('.settings-section[aria-label="Media servers (Blossom)"]');
  await expect(afterClear.locator(".media-settings-empty")).toBeVisible();
  await closeSettings(page);
});

test("editor upload, metadata, Blossom mirroring, verified reader media and author profile", async ({
  page,
  browser,
  staticServer,
  relay,
  blossom,
}) => {
  const blossomB = await startBlossomServer();
  try {
    const { nsec } = await createIdentity(page, staticServer.url, { reveal: true });
    const identity = parseIdentityInput(nsec!);
    const authorPubkey = identityPublicKeyHex(identity.privKey);
    await configureRelay(page, relay.url);
    await applyMediaServers(page, [blossom.url, blossomB.url]);
    await syncAndWait(page);
    expect(storedKind(relay, 10063)).toHaveLength(1);

    // Seed an unverified kind-0 profile for the author so the reader shows the display name.
    const profile = signEvent(
      {
        kind: 0,
        pubkey: "",
        created_at: 1766700200,
        tags: [],
        content: JSON.stringify({ name: "photo-author", display_name: "Photo Author" }),
      },
      identity.privKey,
    );
    await sendEventToRelay(relay.url, profile);

    await createNote(page, "# Photo Note\n\nHello **photo**.\n", "markdown, photo");
    const noteId = await page.evaluate(() => {
      const match = /^#\/notes\/(.+)$/.exec(location.hash);
      return match ? decodeURIComponent(match[1]) : "";
    });
    const uploadedUrl = await uploadImageToEditor(page, blossom.url);
    const withInert = (await readEditorSource(page)).trimEnd() + "\n\n![tracker](https://evil.example/tracker.png)\n";
    await page.locator("#note-body").fill(withInert);
    await page.getByRole("button", { name: "Save note" }).click();
    await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.", { timeout: 15000 });

    await page.getByRole("button", { name: "Publish note publicly" }).click();
    const dialog = page.getByRole("dialog", { name: "Publish note publicly?" });
    await expect(dialog).toBeVisible();
    await expect(dialog.locator(".publish-media-preview")).toContainText("1 hash-addressed Blossom image(s) detected.");
    await expect(dialog.locator(".publish-media-list")).toContainText(blossom.url);
    await expect(dialog.locator(".publish-media-list")).toContainText(blossomB.url);
    await expect(dialog.locator(".publish-media-preview")).toContainText(
      "1 image reference(s) are not hash-addressed Blossom images.",
    );
    await dialog.locator("#publish-summary").fill("A photo story");
    await dialog.locator("#publish-cover").fill(uploadedUrl);
    await dialog.locator("#publish-language").fill("en");
    await expect(dialog.locator(".publish-media-preview")).toContainText("1 hash-addressed Blossom image(s) detected.");
    await dialog.getByRole("button", { name: "Publish", exact: true }).click();

    const successDialog = page.getByRole("dialog", { name: "Published publicly" });
    await expect(successDialog).toBeVisible({ timeout: 30000 });
    const result = successDialog.locator('.publish-result[data-publish-ok="true"]');
    await expect(result).toContainText("Published to 1 of 1 relay(s).");
    await expect(result.locator(".publish-media-ok")).toHaveCount(2);
    await expect(result.locator(".publish-media-ok", { hasText: blossomB.url })).toContainText(PNG_HASH.slice(0, 12));
    const eventId = ((await successDialog.locator(".publish-event-id").textContent()) ?? "").trim();
    expect(eventId).toMatch(/^[0-9a-f]{64}$/);

    const docs = storedDocuments(relay);
    expect(docs).toHaveLength(1);
    const event = docs[0];
    expect(event.id).toBe(eventId);
    expect(event.content).toContain("![pixel](" + uploadedUrl + ")");
    expect(event.content).toContain("![tracker](https://evil.example/tracker.png)");
    expect(tagValues(event, "summary")).toEqual([["summary", "A photo story"]]);
    expect(tagValues(event, "image")).toEqual([["image", uploadedUrl]]);
    expect(tagValues(event, "L")).toEqual([["L", "ISO-639-1"]]);
    expect(tagValues(event, "l")).toEqual([["l", "en", "ISO-639-1"]]);
    expect(tagValues(event, "t")).toContainEqual(["t", "markdown"]);
    expect(tagValues(event, "t")).toContainEqual(["t", "photo"]);
    expect(tagValues(event, "d")).toEqual([["d", noteId]]);

    // The second server mirrored the blob from the source URL with signed auth.
    expect(blossomB.blobs().has(PNG_HASH)).toBe(true);
    const mirrorRequest = blossomB.requests.find((r) => r.method === "POST" && r.path === "/" + PNG_HASH);
    expect(mirrorRequest).toBeTruthy();
    expect(mirrorRequest!.authorization ?? "").toMatch(/^Nostr /);

    // Fresh reader shows verified Blossom image and cover; non-Blossom image stays inert.
    const naddr = ((await successDialog.locator(".publish-naddr").textContent()) ?? "").trim();
    await successDialog.getByRole("button", { name: "Close", exact: true }).click();
    await expect(page.getByRole("dialog")).toHaveCount(0);

    const readerContext = await browser.newContext();
    const readerPage = await readerContext.newPage();
    const requestedUrls: string[] = [];
    readerPage.on("request", (req) => requestedUrls.push(req.url()));
    await readerPage.goto(publicUrl(staticServer.url, "#/a/" + naddr, relay));
    await expect(readerPage.locator(".public-document")).toBeVisible({ timeout: 25000 });
    await expect(readerPage.locator(".public-title")).toHaveText("Photo Note");
    await expect(readerPage.locator(".public-summary")).toHaveText("A photo story");
    await expect(readerPage.locator(".public-tags")).toContainText("#markdown");
    await expect(readerPage.locator(".public-display-name")).toHaveText("Photo Author");
    await expect(readerPage.locator(".public-byline")).not.toContainText("npub1");
    await expect(readerPage.locator(".public-name-badge")).toHaveCount(0);
    await expect(readerPage.locator(".public-verified-mark")).toHaveCount(0);

    const cover = readerPage.locator(".public-cover[data-blossom-state=\"loaded\"]");
    await expect(cover).toBeVisible({ timeout: 20000 });
    await expect(cover.locator("img[data-blossom-image=\"true\"]")).toHaveAttribute("src", /^blob:/);
    await expect(cover.locator(".blossom-image-source")).toContainText("Blossom: " + uploadedUrl);
    const bodyImage = readerPage.locator(".public-document .markdown-body .blossom-image-wrap[data-blossom-state=\"loaded\"]");
    await expect(bodyImage).toHaveCount(1, { timeout: 20000 });
    await expect(bodyImage.locator("img[data-blossom-image=\"true\"]")).toHaveAttribute("src", /^blob:/);
    await expect(readerPage.locator(".md-image-inert")).toContainText("tracker");
    expect(requestedUrls.some((url) => url.startsWith("https://evil.example"))).toBe(false);

    // About this document: profile state, language, public key, and interop tools.
    await readerPage.locator(".public-colophon-summary").click();
    await expect(readerPage.locator(".public-profile-status")).toContainText("self-declared");
    await expect(readerPage.locator(".public-profile-status")).toContainText("not verified");
    await expect(readerPage.locator(".public-language")).toContainText("en");
    await expect(readerPage.locator(".public-npub")).toHaveText(nip19.npubEncode(authorPubkey));
    await readerPage.getByRole("button", { name: "Show raw event JSON" }).click();
    const raw = readerPage.locator(".public-raw-event[data-raw-event=\"true\"]");
    await expect(raw).toBeVisible();
    await expect(raw).toContainText(eventId);
    await expect(raw).toContainText('"kind":30023');
    await expect(readerPage.locator(".public-nostr-uri")).toContainText("nostr:naddr1");
    await readerContext.close();

    // If the primary server goes down, a fresh reader discovers the author's kind-10063 list
    // and loads the verified blob from the second server.
    blossom.setFailures({ fetch: true });
    const fallbackContext = await browser.newContext();
    const fallbackPage = await fallbackContext.newPage();
    await fallbackPage.goto(publicUrl(staticServer.url, "#/a/" + naddr, relay));
    await expect(fallbackPage.locator(".public-document")).toBeVisible({ timeout: 25000 });
    const fallbackCover = fallbackPage.locator(".public-cover[data-blossom-state=\"loaded\"]");
    await expect(fallbackCover).toBeVisible({ timeout: 25000 });
    await expect(fallbackCover.locator(".blossom-image-source")).toContainText(
      "Blossom: " + blossomB.url + "/" + PNG_HASH + ".png",
    );
    await expect(fallbackCover.locator("img[data-blossom-image=\"true\"]")).toHaveAttribute("src", /^blob:/);
    expect(blossom.requests.some((r) => r.method === "GET" && r.path.startsWith("/" + PNG_HASH))).toBe(true);
    await fallbackContext.close();
  } finally {
    await blossomB.stop();
  }
});

test("published-vs-local state, unchanged publish, metadata validation, diff, and load published version", async ({
  page,
  staticServer,
  relay,
}) => {
  await createIdentity(page, staticServer.url);
  await configureRelay(page, relay.url);
  const originalBody = "# Diff Note\n\nLine one.\nLine two.\n";
  await createNote(page, originalBody, "alpha");

  await page.getByRole("button", { name: "Publish note publicly" }).click();
  let dialog = page.getByRole("dialog", { name: "Publish note publicly?" });
  await expect(dialog.locator(".publish-state")).toHaveCount(0);
  await dialog.locator("#publish-summary").fill("First summary");
  await dialog.getByRole("button", { name: "Publish", exact: true }).click();
  await expect(page.getByRole("dialog", { name: "Published publicly" })).toBeVisible({ timeout: 30000 });
  await page.getByRole("dialog", { name: "Published publicly" }).getByRole("button", { name: "Close", exact: true }).click();
  expect(storedDocuments(relay)).toHaveLength(1);

  // Reopening the dialog shows the published snapshot and no local changes.
  await page.getByRole("button", { name: "Publish note publicly" }).click();
  dialog = page.getByRole("dialog", { name: "Publish note publicly?" });
  await expect(dialog.locator(".publish-state")).toBeVisible();
  await expect(dialog.locator(".publish-state-unchanged")).toHaveText(
    "Published version matches this saved note — no local changes.",
  );
  await expect(dialog.locator(".publish-view-public")).toHaveAttribute("href", /^#\/a\/naddr1/);
  await expect(dialog.locator("#publish-summary")).toHaveValue("First summary");

  // Invalid cover address disables publishing with an explanatory error.
  await dialog.locator("#publish-cover").fill("http://evil.example/cover.png");
  await expect(dialog.getByRole("alert")).toContainText("Cover image must be a secure HTTPS image address.");
  await expect(dialog.getByRole("button", { name: "Publish", exact: true })).toBeDisabled();
  await dialog.locator("#publish-cover").fill("");
  await expect(dialog.getByRole("button", { name: "Publish", exact: true })).toBeEnabled();

  // Publishing unchanged content reports the existing event and sends nothing new.
  await dialog.getByRole("button", { name: "Publish", exact: true }).click();
  const unchanged = page.getByRole("dialog", { name: "Already published" });
  await expect(unchanged).toBeVisible({ timeout: 30000 });
  await expect(unchanged.locator(".publish-result[data-publish-unchanged=\"true\"]")).toContainText(
    "Already published — no changes.",
  );
  expect(storedDocuments(relay)).toHaveLength(1);
  await unchanged.getByRole("button", { name: "Close", exact: true }).click();

  // Edit the body locally: the dialog shows unpublished changes, metadata changes, and a line diff.
  const editedBody = "# Diff Note\n\nLine one.\nLine three.\n";
  await page.locator("#note-body").fill(editedBody);
  await page.getByRole("button", { name: "Save note" }).click();
  await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.", { timeout: 15000 });
  await page.getByRole("button", { name: "Publish note publicly" }).click();
  dialog = page.getByRole("dialog", { name: "Publish note publicly?" });
  await expect(dialog.locator(".publish-state-unchanged")).toHaveCount(0);
  await expect(dialog.locator(".publish-local-changes")).toContainText("Unpublished local changes: body.");
  await dialog.locator("#publish-summary").fill("Second summary");
  await expect(dialog.locator(".publish-local-changes")).toContainText("Unpublished local changes: body, summary.");
  await expect(dialog.locator(".publish-diff-details summary")).toContainText("+1 / -1");
  await dialog.locator(".publish-diff-details summary").click();
  await expect(dialog.locator(".publish-diff-added")).toContainText("Line three.");
  await expect(dialog.locator(".publish-diff-removed")).toContainText("Line two.");

  // Loading the published version restores the old body/tags into the editable draft and closes the dialog.
  await dialog.getByRole("button", { name: "Load published version into editor" }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(page.locator("#note-body")).toBeVisible();
  expect(await readEditorSource(page)).toBe(originalBody);
  await expect(page.locator(".pane-messages")).toContainText(
    "Loaded the published version into the draft — save to keep it.",
  );
  await expect(page.locator(".dirty-indicator")).toBeVisible();
});

test("relay gap retry resends the exact event only to failed relays and updates relay hints", async ({
  page,
  staticServer,
  relay,
  blossom,
}) => {
  // Hold a port with a socket-destroying TCP listener so the failed relay is deterministic and
  // cannot be grabbed by another parallel test until we release it for the revived relay.
  const deadServer = createNetServer((socket: Socket) => socket.destroy());
  await new Promise<void>((resolve, reject) => {
    deadServer.once("error", reject);
    deadServer.listen(0, "127.0.0.1", () => resolve());
  });
  const deadPort = (deadServer.address() as import("node:net").AddressInfo).port;
  const deadRelay = "ws://127.0.0.1:" + deadPort;
  let revived: LocalRelay | null = null;
  try {
    await createIdentity(page, staticServer.url);
    await openSettings(page);
    await page.locator("#relay-text").fill(relay.url + "\n" + deadRelay);
    await page.getByRole("button", { name: "Save relays" }).click();
    await expect(page.locator(".global-notice")).toContainText("Relays saved", { timeout: 15000 });
    await closeSettings(page);
    await applyMediaServers(page, [blossom.url]);

    await createNoteWithImage(page, blossom.url, "# Gap Retry\n\nFirst body.\n");
    await page.getByRole("button", { name: "Publish note publicly" }).click();
    await page.getByRole("dialog", { name: "Publish note publicly?" }).getByRole("button", { name: "Publish", exact: true }).click();

    const successDialog = page.getByRole("dialog", { name: "Published publicly" });
    await expect(successDialog).toBeVisible({ timeout: 30000 });
    const result = successDialog.locator('.publish-result[data-publish-ok="true"]');
    const relayList = result.locator("ul.publish-relay-list:not(.publish-media-list)");
    await expect(relayList.locator(".publish-relay-ok")).toHaveCount(1);
    await expect(relayList.locator(".publish-relay-fail")).toHaveCount(1);
    await expect(relayList.locator(".publish-relay-fail")).toContainText(deadRelay);
    await expect(result.locator(".publish-media-ok")).toHaveCount(1);
    await expect(result).toContainText("Some relays missed this document.");
    const firstEventId = ((await successDialog.locator(".publish-event-id").textContent()) ?? "").trim();
    const firstNaddr = ((await successDialog.locator(".publish-naddr").textContent()) ?? "").trim();
    const decodedFirst = nip19.decode(firstNaddr);
    expect(decodedFirst.type).toBe("naddr");
    if (decodedFirst.type !== "naddr") return;
    expect(decodedFirst.data.relays).toEqual([relay.url]);
    expect(storedDocuments(relay)).toHaveLength(1);
    expect(storedDocuments(relay)[0].id).toBe(firstEventId);

    // Bring the failed relay up and retry only the failed destination.
    await new Promise<void>((resolve) => deadServer.close(() => resolve()));
    revived = await startRelay({ port: deadPort });
    await successDialog.getByRole("button", { name: "Retry failed relays", exact: true }).click();
    await expect(relayList.locator(".publish-relay-fail")).toHaveCount(0, { timeout: 30000 });
    await expect(relayList.locator(".publish-relay-ok")).toHaveCount(2);
    expect(((await successDialog.locator(".publish-event-id").textContent()) ?? "").trim()).toBe(firstEventId);
    const retriedNaddr = ((await successDialog.locator(".publish-naddr").textContent()) ?? "").trim();
    const decodedRetried = nip19.decode(retriedNaddr);
    expect(decodedRetried.type).toBe("naddr");
    if (decodedRetried.type !== "naddr") return;
    expect(decodedRetried.data.relays).toEqual([relay.url, revived.url]);

    const revivedDocs = storedDocuments(revived);
    expect(revivedDocs).toHaveLength(1);
    expect(revivedDocs[0].id).toBe(firstEventId);
    expect(revivedDocs[0].created_at).toBe(storedDocuments(relay)[0].created_at);
    expect(verifyEvent(revivedDocs[0])).toBe(true);
    // The already-acknowledged relay did not receive a duplicate.
    expect(storedDocuments(relay)).toHaveLength(1);
  } finally {
    try {
      deadServer.close();
    } catch {
      /* already closed */
    }
    if (revived) await revived.stop();
  }
});

test("live progress, media gap retry mirrors only failed destinations without changing the event", async ({
  page,
  staticServer,
  relay,
  blossom,
}) => {
  const blossomB = await startBlossomServer();
  try {
    await createIdentity(page, staticServer.url);
    await configureRelay(page, relay.url);
    await applyMediaServers(page, [blossom.url, blossomB.url]);

    await createNoteWithImage(page, blossom.url, "# Media Retry\n\nBody one.\n");
    blossomB.setDelayMs(1500);
    await page.getByRole("button", { name: "Publish note publicly" }).click();
    const confirm = page.getByRole("dialog", { name: "Publish note publicly?" });
    await confirm.getByRole("button", { name: "Publish", exact: true }).click();

    // While the delayed mirror is running, the busy dialog shows live per-destination progress.
    const live = page.locator(".publish-live-list");
    await expect(live).toBeVisible({ timeout: 15000 });
    await expect(live).toContainText(blossomB.url);
    await expect(live.locator('.publish-live-media[data-progress-status="pending"]')).toHaveCount(1);

    const successDialog = page.getByRole("dialog", { name: "Published publicly" });
    await expect(successDialog).toBeVisible({ timeout: 30000 });
    const result = successDialog.locator('.publish-result[data-publish-ok="true"]');
    await expect(result.locator(".publish-media-ok")).toHaveCount(2);
    await expect(result.locator(".publish-media-fail")).toHaveCount(0);
    expect(blossomB.blobs().has(PNG_HASH)).toBe(true);
    await successDialog.getByRole("button", { name: "Close", exact: true }).click();

    // Make the second server fail mirroring and uploads, edit and publish again; the gap is reported retryably.
    blossomB.setDelayMs(0);
    blossomB.setFailures({ mirror: true, upload: true });
    const current = await readEditorSource(page);
    await page.locator("#note-body").fill(current + "\nBody two.\n");
    await page.getByRole("button", { name: "Save note" }).click();
    await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.", { timeout: 15000 });
    await page.getByRole("button", { name: "Publish note publicly" }).click();
    await page.getByRole("dialog", { name: "Publish note publicly?" }).getByRole("button", { name: "Publish", exact: true }).click();

    const secondDialog = page.getByRole("dialog", { name: "Published publicly" });
    await expect(secondDialog).toBeVisible({ timeout: 30000 });
    const secondResult = secondDialog.locator('.publish-result[data-publish-ok="true"]');
    await expect(secondResult.locator(".publish-media-ok")).toHaveCount(1);
    await expect(secondResult.locator(".publish-media-fail")).toHaveCount(1);
    await expect(secondResult.locator(".publish-media-fail")).toContainText(blossomB.url);
    await expect(secondResult).toContainText("Some Blossom servers missed these images.");
    const secondEventId = ((await secondDialog.locator(".publish-event-id").textContent()) ?? "").trim();
    const secondNaddr = ((await secondDialog.locator(".publish-naddr").textContent()) ?? "").trim();
    expect(storedDocuments(relay)).toHaveLength(2);

    blossomB.setFailures({});
    await secondDialog.getByRole("button", { name: "Retry failed media", exact: true }).click();
    await expect(secondResult.locator(".publish-media-fail")).toHaveCount(0, { timeout: 30000 });
    await expect(secondResult.locator(".publish-media-ok")).toHaveCount(2);
    expect(((await secondDialog.locator(".publish-event-id").textContent()) ?? "").trim()).toBe(secondEventId);
    expect(((await secondDialog.locator(".publish-naddr").textContent()) ?? "").trim()).toBe(secondNaddr);
    expect(storedDocuments(relay)).toHaveLength(2);
    expect(blossomB.blobs().has(PNG_HASH)).toBe(true);
  } finally {
    await blossomB.stop();
  }
});

test("unknown document offers NIP-89 handler links from relays and filters insecure templates", async ({
  page,
  staticServer,
  relay,
}) => {
  const handlerPriv = hexToBytes(FOREIGN_PRIV_HEX);
  if (!handlerPriv) throw new Error("invalid handler key");
  const handlerEvent = signEvent(
    {
      kind: 31990,
      pubkey: "",
      created_at: 1766700300,
      tags: [
        ["d", "reader-app"],
        ["k", "30023"],
      ],
      content: JSON.stringify({
        name: "Nostr Reader",
        about: "Read public articles",
        web: "https://reader.example/open/<bech32>",
      }),
    },
    handlerPriv,
  );
  const insecureHandler = signEvent(
    {
      kind: 31990,
      pubkey: "",
      created_at: 1766700301,
      tags: [
        ["d", "bad-app"],
        ["k", "30023"],
      ],
      content: JSON.stringify({ name: "Bad App", web: "http://insecure.example/open/<bech32>" }),
    },
    handlerPriv,
  );
  const recommenderPriv = hexToBytes("55".repeat(32));
  if (!recommenderPriv) throw new Error("invalid recommender key");
  const recommendation = signEvent(
    {
      kind: 31989,
      pubkey: "",
      created_at: 1766700400,
      tags: [
        ["d", "30023"],
        ["a", "31990:" + handlerEvent.pubkey + ":reader-app"],
        ["a", "31990:" + insecureHandler.pubkey + ":bad-app"],
      ],
      content: "",
    },
    recommenderPriv,
  );
  await sendEventToRelay(relay.url, handlerEvent);
  await sendEventToRelay(relay.url, insecureHandler);
  await sendEventToRelay(relay.url, recommendation);

  const missingNaddr = nip19.naddrEncode({
    identifier: "missing-handler-page",
    pubkey: "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27",
    kind: 30023,
    relays: [relay.url],
  });
  await page.goto(publicUrl(staticServer.url, "#/a/" + missingNaddr, relay));
  const failure = page.locator(".public-failure");
  await expect(failure).toHaveAttribute("data-failure-code", "not-found", { timeout: 20000 });
  const handlers = failure.locator(".public-nip89");
  await expect(handlers).toBeVisible({ timeout: 20000 });
  const link = handlers.getByRole("link", { name: "Open in Nostr Reader" });
  await expect(link).toBeVisible();
  await expect(link).toHaveAttribute("href", "https://reader.example/open/" + missingNaddr);
  await expect(link).toHaveAttribute("target", "_blank");
  await expect(link).toHaveAttribute("rel", "noopener noreferrer");
  await expect(handlers.locator(".public-nip89-recommended")).toHaveText("recommended");
  await expect(handlers.getByRole("heading", { name: "Open in a Nostr app" })).toBeVisible();
  await expect(handlers).toContainText("These apps are suggested by Nostr users. Markdown City doesn't run them.");
  await expect(handlers.getByRole("link", { name: "Open in Bad App" })).toHaveCount(0);
  await expect(handlers.getByRole("link")).toHaveCount(1);
});
