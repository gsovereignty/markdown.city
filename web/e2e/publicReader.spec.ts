import { nip19 } from "nostr-tools";
import { test, expect } from "./fixtures";
import { signEvent, signedEventJSON } from "../src/core/event";
import { hexToBytes } from "../src/core/hex";
import type { NostrEvent } from "../src/core/types";
import type { LocalRelay } from "./helpers";

const TEST_PRIV_HEX = "22".repeat(32);

function publicUrl(baseUrl: string, hash: string, relay: LocalRelay): string {
  return baseUrl + hash + "?relay=" + encodeURIComponent(relay.url);
}

interface SeedDoc {
  d: string;
  title: string;
  summary?: string;
  body: string;
  tags?: string[];
  createdAt: number;
  publishedAt?: number;
}

function buildDocEvent(options: SeedDoc): NostrEvent {
  const priv = hexToBytes(TEST_PRIV_HEX);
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

async function seedEssay(relay: LocalRelay, overrides: Partial<SeedDoc> = {}): Promise<{ event: NostrEvent; naddr: string }> {
  const event = buildDocEvent({
    d: "reading-room",
    title: "A Calm Reading Room",
    summary: "An essay about reading in public.",
    body: "# A Calm Reading Room\n\nFirst paragraph of the essay.\n\nSecond paragraph.\n",
    tags: ["essay", "reading"],
    createdAt: 1766700000,
    publishedAt: 1766700000,
    ...overrides,
  });
  await sendEventToRelay(relay.url, event);
  const naddr = nip19.naddrEncode({ identifier: overrides.d ?? "reading-room", pubkey: event.pubkey, kind: 30023, relays: [relay.url] });
  return { event, naddr };
}

test("reading room first screen, colophon, info dialog, theme toggle, and share feedback", async ({
  page,
  staticServer,
  relay,
}) => {
  const { event, naddr } = await seedEssay(relay);
  const requests: string[] = [];
  page.on("request", (req) => requests.push(req.url()));
  await page.addInitScript(() => {
    const state = window as unknown as { __copied?: string };
    Object.defineProperty(navigator, "clipboard", {
      configurable: true,
      value: {
        writeText: async (text: string) => {
          state.__copied = text;
        },
      },
    });
    Object.defineProperty(navigator, "share", { configurable: true, value: undefined });
  });

  await page.goto(publicUrl(staticServer.url, "#/a/" + naddr, relay));
  await expect(page.locator(".public-document")).toBeVisible({ timeout: 20000 });

  // First screen: editorial title plate, human byline, date, reading time, Share.
  await expect(page.locator(".public-eyebrow")).toHaveText("Published openly on Markdown City");
  await expect(page.locator(".public-title")).toHaveText("A Calm Reading Room");
  await expect(page.locator(".public-summary")).toHaveText("An essay about reading in public.");
  await expect(page.locator(".public-author")).toContainText("by an independent writer");
  await expect(page.locator(".public-author-mark")).toBeVisible();
  await expect(page.locator(".public-meta .public-date", { hasText: "Published" })).toBeVisible();
  await expect(page.locator(".public-reading-time")).toHaveText(/^\d+ min read$/);
  const shareButton = page.locator(".public-share-button");
  await expect(shareButton).toBeVisible();
  await expect(shareButton).toHaveText("Share");
  await expect(shareButton).toHaveAccessibleName("Share this document");
  await expect(page.locator(".public-byline")).not.toContainText("npub1");
  await expect(page.locator(".public-doc-header")).not.toContainText(/npub1|NIP-05|naddr|relay/i);

  // Brand is an imprint, not a link; masthead holds only the info and theme controls.
  await expect(page.locator(".public-brand")).toContainText("Markdown City");
  await expect(page.locator(".public-brand")).toHaveJSProperty("tagName", "SPAN");
  await expect(page.locator(".public-header").getByRole("link")).toHaveCount(0);
  await expect(page.locator(".public-info-button")).toHaveText("What is this?");
  await expect(page.locator(".public-theme-toggle")).toBeVisible();
  await expect(page.locator(".public-footer")).toContainText("No identity is created and nothing is signed");

  // Colophon is collapsed by default.
  const colophon = page.locator(".public-colophon");
  await expect(colophon).not.toHaveJSProperty("open", true);
  await expect(colophon.locator(".public-colophon-body")).toBeHidden();
  await expect(page.locator(".public-npub")).toBeHidden();

  // Theme toggle persists only through the existing theme key.
  const html = page.locator("html");
  const initialTheme = (await html.getAttribute("data-theme")) ?? "";
  expect(["light", "dark"]).toContain(initialTheme);
  const nextTheme = initialTheme === "dark" ? "light" : "dark";
  const toggle = page.locator(".public-theme-toggle");
  await expect(toggle).toHaveAccessibleName(nextTheme === "dark" ? "Switch to dark theme" : "Switch to light theme");
  await expect(toggle).toHaveText(nextTheme === "dark" ? "Dark" : "Light");
  await toggle.click();
  await expect(html).toHaveAttribute("data-theme", nextTheme);
  expect(await page.evaluate(() => localStorage.getItem("markdown-city-theme"))).toBe(nextTheme);
  expect(await page.evaluate(() => Object.keys(localStorage))).toEqual(["markdown-city-theme"]);
  await expect(toggle).toHaveAccessibleName(nextTheme === "dark" ? "Switch to light theme" : "Switch to dark theme");
  await expect(toggle).toHaveText(nextTheme === "dark" ? "Light" : "Dark");
  await toggle.click();
  await expect(html).toHaveAttribute("data-theme", initialTheme);

  // "What is this?" dialog opens, restores focus on Escape, and keeps Start writing on #/.
  const infoButton = page.locator(".public-info-button");
  await infoButton.click();
  const dialog = page.getByRole("dialog", { name: "What is Markdown City?" });
  await expect(dialog).toBeVisible();
  await expect(dialog).toContainText(
    "Markdown City is a calm place to write and publish Markdown documents. This page is a public document someone chose to share.",
  );
  await expect(dialog).toContainText(
    "Anyone can read a public document without an account. You can share the link, save a Markdown copy, or check who published it under “About this document.”",
  );
  await expect(dialog).toContainText(
    "Public documents are shared on an open network called Nostr, so they aren’t tied to a single website.",
  );
  const dialogStart = dialog.getByRole("link", { name: "Start writing" });
  await expect(dialogStart).toHaveAttribute("href", "#/");
  await page.keyboard.press("Escape");
  await expect(dialog).toHaveCount(0);
  await expect(infoButton).toBeFocused();

  // End card opens the same dialog and closes back to the document.
  const endcard = page.locator(".public-endcard");
  await expect(endcard).toContainText("Published with Markdown City");
  await expect(endcard).toContainText("A calm place to write in Markdown and publish openly. Your words stay yours.");
  await expect(endcard.getByRole("link", { name: "Start writing" })).toHaveAttribute("href", "#/");
  const endcardInfo = endcard.getByRole("button", { name: "What is Markdown City?" });
  await endcardInfo.click();
  await expect(dialog).toBeVisible();
  await dialog.getByRole("button", { name: "Back to the document" }).click();
  await expect(dialog).toHaveCount(0);
  await expect(endcardInfo).toBeFocused();

  // Colophon discloses every verification and export tool, including Refresh document.
  const summary = colophon.locator(".public-colophon-summary");
  await expect(summary).toHaveText("About this document");
  await summary.click();
  await expect(colophon).toHaveJSProperty("open", true);
  await expect(colophon.locator(".public-profile-status")).toHaveText("No public profile was found for this author.");
  const naddrText = await colophon.locator(".public-naddr").textContent();
  expect(naddrText).toBe(naddr);
  for (const name of [
    "Copy naddr",
    "Copy nostr URI",
    "Copy share link",
    "Copy Markdown",
    "Download .md",
    "Copy raw event JSON",
    "Download event JSON",
    "Show raw event JSON",
    "Refresh document",
  ]) {
    await expect(colophon.getByRole("button", { name, exact: true })).toBeVisible();
  }
  await expect(colophon.locator(".public-provenance")).toContainText("Found on 1 of 1 relays");
  await colophon.getByRole("button", { name: "Show raw event JSON", exact: true }).click();
  const raw = colophon.locator(".public-raw-event[data-raw-event=\"true\"]");
  await expect(raw).toBeVisible();
  await expect(raw).toContainText(event.id!);
  await colophon.getByRole("button", { name: "Hide raw event JSON", exact: true }).click();
  await expect(raw).toHaveCount(0);

  // Keyboard toggles the native details: Enter closes, Space reopens.
  await summary.focus();
  await page.keyboard.press("Enter");
  await expect(colophon).toHaveJSProperty("open", false);
  await summary.focus();
  await page.keyboard.press("Space");
  await expect(colophon).toHaveJSProperty("open", true);

  // Share falls back to copying the #/a/<naddr> link and announces it in the toast.
  await shareButton.click();
  const copiedShare = await page.evaluate(() => (window as unknown as { __copied?: string }).__copied ?? "");
  expect(copiedShare.startsWith(staticServer.url)).toBe(true);
  const shareHash = copiedShare.slice(copiedShare.indexOf("#/a/"));
  expect(shareHash.startsWith("#/a/")).toBe(true);
  const decodedShare = nip19.decode(shareHash.slice("#/a/".length));
  expect(decodedShare.type).toBe("naddr");
  if (decodedShare.type === "naddr") {
    expect(decodedShare.data.identifier).toBe("reading-room");
    expect(decodedShare.data.relays).toEqual([relay.url]);
  }
  const toast = page.locator(".public-copy-status");
  await expect(toast).toHaveText("Link copied to clipboard.");
  await expect(toast).toHaveAttribute("role", "status");
  await expect(toast).toHaveCount(0, { timeout: 6000 });

  // Copy Markdown updates the same toast.
  await colophon.getByRole("button", { name: "Copy Markdown", exact: true }).click();
  await expect(toast).toHaveText("Markdown copied to clipboard.");
  expect(await page.evaluate(() => (window as unknown as { __copied?: string }).__copied)).toBe(
    "# A Calm Reading Room\n\nFirst paragraph of the essay.\n\nSecond paragraph.\n",
  );

  // No external network origins beyond the local fixture server, blob URLs, or data URLs.
  const external = requests.filter(
    (url) => !url.startsWith(staticServer.url) && !url.startsWith("blob:") && !url.startsWith("data:"),
  );
  expect(external).toEqual([]);
});

test("mobile 390px keeps the reading layout, byline, and colophon inside the viewport", async ({
  page,
  staticServer,
  relay,
}) => {
  await page.setViewportSize({ width: 390, height: 844 });
  const { naddr } = await seedEssay(relay, {
    title: "A Portrait of Reading on a Small Screen",
    summary: undefined,
    tags: [],
    body: "# A Portrait\n\nFirst paragraph visible on mobile.\n\n" + "word ".repeat(220) + "\n",
    publishedAt: undefined,
  });
  await page.goto(publicUrl(staticServer.url, "#/a/" + naddr, relay));
  await expect(page.locator(".public-document")).toBeVisible({ timeout: 20000 });
  await expect(page.locator(".public-title")).toBeVisible();
  await expect(page.locator(".public-author")).toContainText("an independent writer");
  await expect(page.locator(".public-share-button")).toBeVisible();
  await expect(page.locator(".public-document .markdown-body p").first()).toBeVisible();
  await expect(page.locator(".public-byline")).not.toContainText("npub1");
  await expect(page.locator(".public-summary")).toHaveCount(0);

  // Masthead controls remain 44px touch targets.
  for (const selector of [".public-info-button", ".public-theme-toggle"]) {
    const box = await page.locator(selector).boundingBox();
    expect(box, selector + " should be laid out").not.toBeNull();
    expect(box!.height).toBeGreaterThanOrEqual(44);
  }

  const noOverflow = async () => {
    const dimensions = await page.evaluate(() => ({
      scroll: document.documentElement.scrollWidth,
      inner: window.innerWidth,
    }));
    expect(dimensions.scroll).toBeLessThanOrEqual(dimensions.inner);
  };
  await noOverflow();

  // The collapsed colophon holds long identifiers and stays inside the viewport when open.
  const colophon = page.locator(".public-colophon");
  await expect(colophon).not.toHaveJSProperty("open", true);
  await colophon.locator(".public-colophon-summary").click();
  await expect(colophon.locator(".public-naddr")).toBeVisible();
  await expect(colophon.locator(".public-npub")).toBeVisible();
  await noOverflow();

  // A failure state keeps the privacy note and both action paths.
  await page.goto(publicUrl(staticServer.url, "#/a/not-a-document-address", relay));
  const failure = page.locator(".public-failure");
  await expect(failure).toHaveAttribute("data-failure-code", "invalid-target", { timeout: 15000 });
  await expect(failure.getByRole("link", { name: "Go to Markdown City" })).toHaveAttribute("href", "#/");
  await expect(failure.locator(".public-failure-details summary")).toHaveText("Technical details");
  await expect(page.locator(".public-footer")).toContainText("can see your IP address");
  await noOverflow();
});

test("stored e-ink preference renders static and monotone until the theme toggle commits dark", async ({
  page,
  staticServer,
  relay,
}) => {
  const { naddr } = await seedEssay(relay);
  await page.addInitScript(() => {
    localStorage.setItem("markdown-city-theme", "eink");
  });
  await page.goto(publicUrl(staticServer.url, "#/a/" + naddr, relay));
  await expect(page.locator(".public-document")).toBeVisible({ timeout: 20000 });
  const html = page.locator("html");
  await expect(html).toHaveAttribute("data-theme", "eink");
  await expect(page.locator(".public-progress")).toBeHidden();
  const toggle = page.locator(".public-theme-toggle");
  await expect(toggle).toHaveText("Dark");
  await expect(toggle).toHaveAccessibleName("Switch to dark theme");
  await toggle.click();
  await expect(html).toHaveAttribute("data-theme", "dark");
  expect(await page.evaluate(() => localStorage.getItem("markdown-city-theme"))).toBe("dark");
});
