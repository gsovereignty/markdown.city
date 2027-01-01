import { nip19 } from "nostr-tools";
import { test, expect } from "./fixtures";
import { getFreePort, createIdentity, configureRelay, createNote, type LocalRelay } from "./helpers";
import { signEvent, signedEventJSON, verifyEvent } from "../src/core/event";
import { hexToBytes } from "../src/core/hex";
import { identityPublicKeyHex } from "../src/core/identity";
import { parseIdentityInput } from "../src/core/pairing";
import type { NostrEvent } from "../src/core/types";

const TEST_PRIV_HEX = "22".repeat(32);
const FOREIGN_PRIV_HEX = "33".repeat(32);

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

interface SeedDoc {
  d: string;
  title: string;
  summary?: string;
  body: string;
  tags?: string[];
  createdAt: number;
  publishedAt?: number;
  privHex?: string;
}

function buildDocEvent(options: SeedDoc): NostrEvent {
  const priv = hexToBytes(options.privHex ?? TEST_PRIV_HEX);
  if (!priv) throw new Error("invalid test private key");
  const tags: string[][] = [["d", options.d], ["title", options.title]];
  if (options.summary) tags.push(["summary", options.summary]);
  if (options.publishedAt !== undefined) tags.push(["published_at", String(options.publishedAt)]);
  for (const tag of options.tags ?? []) tags.push(["t", tag]);
  tags.push(["client", "markdown-city"]);
  return signEvent(
    { kind: 30023, pubkey: "", created_at: options.createdAt, tags, content: options.body },
    priv,
  );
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

function tagValue(event: NostrEvent, name: string): string | null {
  const found = event.tags.find((tag) => tag[0] === name);
  return found && found.length >= 2 ? found[1] : null;
}

test("public page renders without identity, worker, or IndexedDB, with safe links and inert images", async ({
  page,
  staticServer,
  relay,
}) => {
  const naddr = nip19.naddrEncode({ identifier: "index", pubkey: "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27", kind: 30023, relays: [] });
  const otherNaddr = nip19.naddrEncode({ identifier: "other", pubkey: "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27", kind: 30023, relays: [] });
  const body = [
    "# Public Welcome",
    "",
    "Hello from the relays.",
    "",
    "[external docs](https://example.com/docs)",
    "",
    "[other document](#/a/" + otherNaddr + ")",
    "",
    "[nostr document](nostr:" + naddr + ")",
    "",
    "![alt text](https://evil.example/tracker.png)",
    "",
    "<script>window.__publicXss = 1</script>",
    "",
  ].join("\n");
  const event = buildDocEvent({
    d: "index",
    title: "Public Welcome",
    summary: "A public test page.",
    tags: ["markdown", "nostr"],
    body,
    createdAt: 1766700000,
    publishedAt: 1766700000,
  });
  await sendEventToRelay(relay.url, event);

  await page.addInitScript(() => {
    const state = window as unknown as {
      __workerCount?: number;
      __idbOpenCount?: number;
      Worker?: unknown;
      indexedDB: IDBFactory;
    };
    state.__workerCount = 0;
    state.__idbOpenCount = 0;
    const OriginalWorker = window.Worker;
    state.Worker = function (...args: unknown[]) {
      state.__workerCount = (state.__workerCount ?? 0) + 1;
      return new (OriginalWorker as unknown as new (...a: unknown[]) => Worker)(...args);
    };
    try {
      (state.Worker as { prototype?: unknown }).prototype = OriginalWorker.prototype;
    } catch {
      /* ignore */
    }
    const originalOpen = indexedDB.open.bind(indexedDB);
    indexedDB.open = function (...args: unknown[]) {
      state.__idbOpenCount = (state.__idbOpenCount ?? 0) + 1;
      return (originalOpen as unknown as (...a: unknown[]) => IDBOpenDBRequest)(...args);
    } as typeof indexedDB.open;
  });

  const websockets: string[] = [];
  page.on("websocket", (ws) => websockets.push(ws.url()));

  await page.goto(publicUrl(staticServer.url, "#/a/" + naddr, relay));
  const documentView = page.locator(".public-document");
  await expect(documentView).toBeVisible({ timeout: 20000 });
  await expect(page.locator(".public-title")).toHaveText("Public Welcome");
  await expect(page.locator(".public-summary")).toHaveText("A public test page.");
  const npub = nip19.npubEncode("466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27");
  await expect(page.locator(".public-author")).toContainText("by an independent writer");
  await expect(page.locator(".public-byline")).not.toContainText("npub1");
  await expect(documentView.locator(".markdown-body h1")).toHaveText("Public Welcome");
  await expect(documentView.locator(".markdown-body")).toContainText("Hello from the relays.");
  const colophon = page.locator(".public-colophon");
  await expect(colophon).not.toHaveJSProperty("open", true);
  await expect(colophon.locator(".public-colophon-body")).toBeHidden();
  await colophon.locator(".public-colophon-summary").click();
  await expect(colophon).toHaveJSProperty("open", true);
  await expect(page.locator(".public-npub")).toHaveText(npub);
  await expect(page.locator(".public-provenance")).toContainText("Found on 1 of 1 relays");
  await expect(page).toHaveTitle("Public Welcome · Markdown City");
  const metaDescription = await page.locator('meta[name="description"]').getAttribute("content");
  expect(metaDescription).toBe("A public test page.");

  // External links open safely, hash links stay in the reader, nostr links become hash routes.
  const external = documentView.locator("a", { hasText: "external docs" });
  await expect(external).toHaveAttribute("href", "https://example.com/docs");
  await expect(external).toHaveAttribute("target", "_blank");
  await expect(external).toHaveAttribute("rel", "noopener noreferrer");
  const internal = documentView.locator("a", { hasText: "other document" });
  await expect(internal).toHaveAttribute("href", "#/a/" + otherNaddr);
  expect(await internal.getAttribute("target")).toBeNull();
  const nostrLink = documentView.locator("a", { hasText: "nostr document" });
  await expect(nostrLink).toHaveAttribute("href", "#/a/" + naddr);

  // Images stay inert and raw HTML/script never executes.
  await expect(documentView.locator("img")).toHaveCount(0);
  await expect(documentView.locator("script")).toHaveCount(0);
  await expect(documentView.locator(".md-image-inert")).toContainText("[Image: alt text");
  await expect(documentView.locator(".markdown-body")).toContainText("<script>window.__publicXss = 1</script>");
  expect(await page.evaluate(() => (window as unknown as { __publicXss?: unknown }).__publicXss)).toBeUndefined();

  // No identity, worker, IndexedDB, lock screen, or note list on the public route.
  const counters = await page.evaluate(() => {
    const state = window as unknown as { __workerCount?: number; __idbOpenCount?: number };
    return { workers: state.__workerCount ?? 0, idbOpens: state.__idbOpenCount ?? 0 };
  });
  expect(counters.workers).toBe(0);
  expect(counters.idbOpens).toBe(0);
  await expect(page.locator(".sidebar")).toHaveCount(0);
  await expect(page.locator(".public-screen")).toHaveAttribute("data-public-state", "success");
  const storage = await page.evaluate(() => ({ local: JSON.stringify(localStorage), session: JSON.stringify(sessionStorage) }));
  expect(storage.local).not.toContain("identity");
  expect(storage.session).not.toContain("identity");

  // Only the explicit relay override was contacted.
  expect(websockets.length).toBeGreaterThan(0);
  for (const url of websockets) expect(url.startsWith(relay.url)).toBe(true);

  // The privacy note stays visible below the article; the end card owns the route back to #/.
  await expect(page.locator(".public-footer")).toContainText("can see your IP address");
  await expect(page.locator(".public-footer")).toContainText("No identity is created and nothing is signed");
  await expect(page.locator(".public-footer").getByRole("link")).toHaveCount(0);
  const startWriting = page.locator(".public-endcard").getByRole("link", { name: "Start writing" });
  await expect(startWriting).toBeVisible();
  await expect(startWriting).toHaveAttribute("href", "#/");
});

test("a newer event replaces the page on Refresh and reload", async ({ page, staticServer, relay }) => {
  const first = buildDocEvent({
    d: "index",
    title: "Version One",
    body: "# Version One\n\nFirst body.\n",
    createdAt: 1766700000,
    publishedAt: 1766700000,
  });
  await sendEventToRelay(relay.url, first);
  const naddr = nip19.naddrEncode({ identifier: "index", pubkey: first.pubkey, kind: 30023, relays: [relay.url] });

  await page.goto(publicUrl(staticServer.url, "#/a/" + naddr, relay));
  await expect(page.locator(".public-title")).toHaveText("Version One", { timeout: 20000 });
  await expect(page.locator(".public-document .markdown-body")).toContainText("First body.");
  await page.locator(".public-colophon-summary").click();
  await expect(page.locator(".public-provenance")).toContainText("Found on 1 of 1 relays");

  const second = buildDocEvent({
    d: "index",
    title: "Version Two",
    body: "# Version Two\n\nSecond body.\n",
    createdAt: 1766700100,
    publishedAt: 1766700000,
  });
  await sendEventToRelay(relay.url, second);
  expect(storedDocuments(relay)).toHaveLength(2);

  await page.getByRole("button", { name: "Refresh document" }).click();
  await expect(page.locator(".public-title")).toHaveText("Version Two");
  await expect(page.locator(".public-document .markdown-body")).toContainText("Second body.");
  await expect(page.locator(".public-document .markdown-body")).not.toContainText("First body.");
  await expect(page.locator(".public-date", { hasText: "Published" })).toBeVisible();
  await expect(page.locator(".public-date", { hasText: "Updated" })).toBeVisible();

  await page.reload();
  await expect(page.locator(".public-title")).toHaveText("Version Two", { timeout: 20000 });
  await expect(page.locator(".public-document .markdown-body")).toContainText("Second body.");
});

test("unknown document, unreachable relay, invalid targets, and wrong kinds show failure states", async ({
  page,
  staticServer,
  relay,
}) => {
  const missingNaddr = nip19.naddrEncode({
    identifier: "missing-page",
    pubkey: "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27",
    kind: 30023,
    relays: [relay.url],
  });
  await page.goto(publicUrl(staticServer.url, "#/a/" + missingNaddr, relay));
  const missing = page.locator(".public-failure");
  await expect(missing).toHaveAttribute("data-failure-code", "not-found", { timeout: 20000 });
  await expect(missing).toContainText("We couldn't find this document");
  await expect(missing.locator(".public-failure-message")).toHaveText(
    "This link may be incomplete, or the writer may have removed the document.",
  );
  await expect(missing.locator(".public-failure-details")).not.toHaveJSProperty("open", true);
  await expect(missing.locator(".public-relay-list")).toBeHidden();
  await missing.locator(".public-failure-details summary").click();
  await expect(missing.locator(".public-relay-list")).toContainText(relay.url);
  await expect(missing.getByRole("button", { name: "Try again" })).toBeVisible();
  await expect(missing.getByRole("link", { name: "Go to Markdown City" })).toBeVisible();
  await expect(missing).not.toContainText("NIP-19");
  await expect(page.locator(".sidebar")).toHaveCount(0);
  await expect(page.locator(".public-footer")).toContainText("No identity is created and nothing is signed");

  // Relay override with an unreachable loopback port.
  const closedPort = await getFreePort();
  const existingNaddr = nip19.naddrEncode({
    identifier: "index",
    pubkey: "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27",
    kind: 30023,
    relays: [],
  });
  const downUrl = staticServer.url + "#/a/" + existingNaddr + "?relay=" + encodeURIComponent("ws://127.0.0.1:" + closedPort);
  await page.goto(downUrl);
  const down = page.locator(".public-failure");
  await expect(down).toHaveAttribute("data-failure-code", "all-relays-failed", { timeout: 25000 });
  await expect(down).toContainText("We couldn't reach the servers");
  await expect(down.locator(".public-failure-message")).toHaveText(
    "The servers that hold this document didn't respond. Check your connection and try again.",
  );
  await expect(down.getByRole("button", { name: "Try again" })).toBeVisible();
  await expect(down.getByRole("link", { name: "Go to Markdown City" })).toBeVisible();

  // Malformed NIP-19 address.
  await page.goto(publicUrl(staticServer.url, "#/a/not-a-document-address", relay));
  const invalid = page.locator(".public-failure");
  await expect(invalid).toHaveAttribute("data-failure-code", "invalid-target", { timeout: 15000 });
  await expect(invalid).toContainText("This link doesn't open a document");
  await expect(invalid.locator(".public-failure-message")).toHaveText(
    "Check that you copied the whole link, then try opening it again.",
  );
  await expect(invalid.getByRole("button", { name: "Try again" })).toHaveCount(0);
  await expect(invalid.getByRole("link", { name: "Go to Markdown City" })).toBeVisible();

  // A valid naddr for another kind is refused as not a Markdown document.
  const wrongKind = nip19.naddrEncode({ identifier: "note", pubkey: "466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27", kind: 1, relays: [relay.url] });
  await page.goto(publicUrl(staticServer.url, "#/a/" + wrongKind, relay));
  const wrong = page.locator(".public-failure");
  await expect(wrong).toHaveAttribute("data-failure-code", "invalid-target", { timeout: 15000 });
  await expect(wrong).toContainText("This link doesn't open a document");
  await expect(wrong.locator(".public-failure-message")).toHaveText(
    "This link points to a different kind of content, not a Markdown document.",
  );
});

test("generic naddr and nevent views render any author, and #/ boots the private app", async ({
  page,
  staticServer,
  relay,
}) => {
  const event = buildDocEvent({
    d: "about",
    title: "About the Author",
    body: "# About the Author\n\nWritten by a different key.\n",
    createdAt: 1766700000,
    privHex: FOREIGN_PRIV_HEX,
  });
  await sendEventToRelay(relay.url, event);
  const authorPubkey = event.pubkey;
  const authorNpub = nip19.npubEncode(authorPubkey);

  const naddr = nip19.naddrEncode({ identifier: "about", pubkey: authorPubkey, kind: 30023, relays: [relay.url] });
  await page.goto(publicUrl(staticServer.url, "#/a/" + naddr, relay));
  await expect(page.locator(".public-document")).toBeVisible({ timeout: 20000 });
  await expect(page.locator(".public-title")).toHaveText("About the Author");
  await expect(page.locator(".public-document .markdown-body")).toContainText("Written by a different key.");
  await expect(page.locator(".public-author")).toContainText("an independent writer");
  await page.locator(".public-colophon-summary").click();
  await expect(page.locator(".public-npub")).toHaveText(authorNpub);

  const nevent = nip19.neventEncode({ id: event.id!, author: authorPubkey, kind: 30023, relays: [relay.url] });
  await page.goto(publicUrl(staticServer.url, "#/e/" + nevent, relay));
  await expect(page.locator(".public-title")).toHaveText("About the Author", { timeout: 20000 });
  await expect(page.locator(".public-document .markdown-body")).toContainText("Written by a different key.");
  await expect(page.locator(".public-author")).toContainText("an independent writer");
  await page.locator(".public-colophon-summary").click();
  await expect(page.locator(".public-npub")).toHaveText(authorNpub);

  // Opening #/ afterwards boots the normal private app and creates an identity.
  await page.locator(".public-endcard").getByRole("link", { name: "Start writing" }).click();
  await expect(page.locator(".public-screen")).toHaveCount(0);
  await page.locator(".sidebar .brand").waitFor({ timeout: 20000 });
  await expect(page.locator(".sidebar .note-item", { hasText: "Welcome to Markdown City" })).toBeVisible({
    timeout: 20000,
  });
});

test("in-app publish signs with the app identity, is readable, and republishing keeps the address", async ({
  page,
  browser,
  staticServer,
  relay,
}) => {
  const { nsec } = await createIdentity(page, staticServer.url, { reveal: true });
  expect(nsec).toBeTruthy();
  const identity = parseIdentityInput(nsec!);
  const pubkey = identityPublicKeyHex(identity.privKey);
  const npub = nip19.npubEncode(pubkey);
  await configureRelay(page, relay.url);

  await createNote(page, "# Launch Notes\n\nHello **Nostr**.\n", "markdown, nostr");
  const noteId = await page.evaluate(() => {
    const match = /^#\/notes\/(.+)$/.exec(location.hash);
    return match ? decodeURIComponent(match[1]) : "";
  });
  expect(noteId).not.toBe("");

  // Unsaved edits block publishing and ask the user to save first.
  const firstBody = "# Launch Notes\n\nHello **Nostr**.\n\nSaved body.\n";
  await page.locator("#note-body").fill(firstBody);
  await page.getByRole("button", { name: "Publish note publicly" }).click();
  await expect(page.locator(".pane-messages .error")).toHaveText("Save your changes before publishing.");
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await page.getByRole("button", { name: "Save note" }).click();
  await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.", { timeout: 15000 });

  await page.getByRole("button", { name: "Publish note publicly" }).click();
  const confirmDialog = page.getByRole("dialog", { name: "Publish note publicly?" });
  await expect(confirmDialog).toBeVisible();
  await expect(confirmDialog).toContainText(npub);
  await expect(confirmDialog.locator(".publish-relay-list")).toContainText(relay.url);
  await expect(confirmDialog).toContainText("Deleting the note in Markdown City does not remove published copies.");
  await confirmDialog.getByRole("button", { name: "Publish", exact: true }).click();

  const successDialog = page.getByRole("dialog", { name: "Published publicly" });
  await expect(successDialog).toBeVisible({ timeout: 30000 });
  const result = successDialog.locator('.publish-result[data-publish-ok="true"]');
  await expect(result).toContainText("Published to 1 of 1 relay(s).");
  await expect(result.locator(".publish-relay-list")).toContainText(relay.url);
  const shareUrl = await successDialog.locator("#publish-share-url").inputValue();
  const naddr = ((await successDialog.locator(".publish-naddr").textContent()) ?? "").trim();
  const eventId = ((await successDialog.locator(".publish-event-id").textContent()) ?? "").trim();
  expect(naddr.startsWith("naddr1")).toBe(true);
  expect(eventId).toMatch(/^[0-9a-f]{64}$/);
  expect(shareUrl).toBe(new URL("#/a/" + naddr, staticServer.url).toString());
  expect(successDialog.getByRole("button", { name: "Copy link" })).toBeVisible();

  const decoded = nip19.decode(naddr);
  expect(decoded.type).toBe("naddr");
  if (decoded.type !== "naddr") return;
  expect(decoded.data.identifier).toBe(noteId);
  expect(decoded.data.pubkey).toBe(pubkey);
  expect(decoded.data.kind).toBe(30023);
  expect(decoded.data.relays).toEqual([relay.url]);

  const afterFirst = storedDocuments(relay);
  expect(afterFirst).toHaveLength(1);
  const firstEvent = afterFirst[0];
  expect(firstEvent.id).toBe(eventId);
  expect(firstEvent.pubkey).toBe(pubkey);
  expect(verifyEvent(firstEvent)).toBe(true);
  expect(firstEvent.content).toBe(firstBody);
  expect(firstEvent.tags).toContainEqual(["d", noteId]);
  expect(firstEvent.tags).toContainEqual(["title", "Launch Notes"]);
  expect(firstEvent.tags).toContainEqual(["t", "markdown"]);
  expect(firstEvent.tags).toContainEqual(["t", "nostr"]);
  expect(firstEvent.tags).toContainEqual(["client", "markdown-city"]);
  const publishedAt = tagValue(firstEvent, "published_at");
  expect(publishedAt).toMatch(/^\d+$/);

  // The share link opens in a clean browser profile without the app identity.
  const readerContext = await browser.newContext();
  const readerPage = await readerContext.newPage();
  await readerPage.goto(publicUrl(staticServer.url, "#/a/" + naddr, relay));
  await expect(readerPage.locator(".public-document")).toBeVisible({ timeout: 20000 });
  await expect(readerPage.locator(".public-title")).toHaveText("Launch Notes");
  await expect(readerPage.locator(".public-document .markdown-body")).toContainText("Hello");
  await readerPage.locator(".public-colophon-summary").click();
  await expect(readerPage.locator(".public-npub")).toHaveText(npub);
  await expect(readerPage.locator(".public-provenance")).toContainText("Found on 1 of 1 relays");
  await expect(readerPage.locator(".sidebar")).toHaveCount(0);
  await readerContext.close();

  // Republishing an edited note bumps created_at, keeps published_at and the same address.
  await successDialog.getByRole("button", { name: "Close", exact: true }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  const secondBody = "# Launch Notes\n\nSecond version.\n";
  await page.locator("#note-body").fill(secondBody);
  await page.getByRole("button", { name: "Save note" }).click();
  await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.", { timeout: 15000 });
  await page.getByRole("button", { name: "Publish note publicly" }).click();
  await page.getByRole("dialog", { name: "Publish note publicly?" }).getByRole("button", { name: "Publish", exact: true }).click();
  const secondSuccess = page.getByRole("dialog", { name: "Published publicly" });
  await expect(secondSuccess).toBeVisible({ timeout: 30000 });
  const secondEventId = ((await secondSuccess.locator(".publish-event-id").textContent()) ?? "").trim();
  const secondNaddr = ((await secondSuccess.locator(".publish-naddr").textContent()) ?? "").trim();
  expect(secondNaddr).toBe(naddr);
  expect(secondEventId).not.toBe(eventId);

  const afterSecond = storedDocuments(relay);
  expect(afterSecond).toHaveLength(2);
  const secondEvent = afterSecond.find((event) => event.id === secondEventId);
  expect(secondEvent).toBeTruthy();
  expect(verifyEvent(secondEvent!)).toBe(true);
  expect(secondEvent!.pubkey).toBe(pubkey);
  expect(secondEvent!.content).toBe(secondBody);
  expect(secondEvent!.created_at).toBeGreaterThan(firstEvent.created_at);
  expect(tagValue(secondEvent!, "published_at")).toBe(publishedAt);
  expect(tagValue(secondEvent!, "d")).toBe(noteId);
  expect(secondEvent!.tags).toContainEqual(["t", "markdown"]);
  expect(secondEvent!.tags).toContainEqual(["t", "nostr"]);
});

test("publish reports relay failure and offers close or retry", async ({ page, staticServer }) => {
  await createIdentity(page, staticServer.url);
  const closedPort = await getFreePort();
  const deadRelay = "ws://127.0.0.1:" + closedPort;
  await configureRelay(page, deadRelay);
  await createNote(page, "# Offline Note\n\nCannot reach a relay.\n", "testing");

  await page.getByRole("button", { name: "Publish note publicly" }).click();
  const confirmDialog = page.getByRole("dialog", { name: "Publish note publicly?" });
  await expect(confirmDialog.locator(".publish-relay-list")).toContainText(deadRelay);
  await confirmDialog.getByRole("button", { name: "Publish", exact: true }).click();

  const failureDialog = page.getByRole("dialog", { name: "Couldn't publish" });
  await expect(failureDialog).toBeVisible({ timeout: 30000 });
  const failure = failureDialog.locator('[data-publish-ok="false"]');
  // With no reachable relay the pre-publish lookup fails first and offers the same retry path.
  await expect(failure.locator(".error")).toContainText("Couldn't check whether this note was already published. Try again.");
  await expect(failure.locator(".publish-relay-list")).toContainText(deadRelay);
  await expect(failureDialog.getByRole("button", { name: "Try again", exact: true })).toBeVisible();
  await failureDialog.getByRole("button", { name: "Close", exact: true }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
});
