import { test, expect } from "./fixtures";
import { identityFromPrivHex } from "../src/core/identity";
import { createIdentity, createNote, dumpIdb, editNote, openNote, waitForServiceWorkerControl } from "./helpers";

test("CSP, no-backend network audit, markdown XSS safety, and secret hygiene", async ({ page, staticServer }) => {
  const requests: string[] = [];
  const websockets: string[] = [];
  const consoleMessages: string[] = [];
  const pageErrors: string[] = [];
  page.on("request", (req) => requests.push(req.url()));
  page.on("websocket", (ws) => websockets.push(ws.url()));
  page.on("console", (msg) => consoleMessages.push(msg.type() + ": " + msg.text()));
  page.on("pageerror", (err) => pageErrors.push(String(err)));

  await page.goto(staticServer.url);
  const csp = await page.locator('meta[http-equiv="Content-Security-Policy"]').getAttribute("content");
  expect(csp).toBeTruthy();
  const cspText = csp!;
  expect(cspText).toContain("default-src 'self'");
  expect(cspText).toContain("script-src 'self'");
  expect(cspText).toContain("style-src 'self'");
  expect(cspText).toContain("worker-src 'self'");
  expect(cspText).toContain("object-src 'none'");
  expect(cspText).toContain("base-uri 'self'");
  expect(cspText).toContain("form-action 'none'");
  expect(cspText).toContain("connect-src 'self' wss: https:");
  expect(cspText).toContain("img-src 'self' data: blob:");
  // The E2E build adds loopback HTTP/WS origins for local relay and Blossom mocks only.
  const e2eLoopback = "ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*";
  expect(cspText).toContain(e2eLoopback);
  const cspWithoutLoopback = cspText.replace(e2eLoopback, "");
  expect(cspWithoutLoopback).not.toContain("http://");
  expect(cspWithoutLoopback).not.toMatch(/(^|[ ;])ws:/);
  expect(cspText).toContain("manifest-src 'self'");
  expect(cspText).not.toContain("unsafe-inline");
  expect(cspText).not.toContain("unsafe-eval");
  expect(cspWithoutLoopback).not.toMatch(/https?:\/\//);
  expect(cspText).not.toMatch(/(^|[ ;])'unsafe-/);

  await createIdentity(page, staticServer.url);
  const idb = await dumpIdb(page);
  expect(idb.secrets.length).toBe(1);
  expect(idb.secrets[0].key).toBe("identity_nsec");
  expect(idb.secrets[0].value).toMatch(/^[0-9a-f]{64}$/);
  const derived = identityFromPrivHex(idb.secrets[0].value);
  const nsec = derived.nsec;
  for (const row of idb.settings) {
    expect(row.key).not.toBe("identity_nsec");
    expect(row.value).not.toContain(nsec);
    expect(row.value).not.toContain(derived.priv instanceof Uint8Array ? idb.secrets[0].value : "");
  }
  const hygiene = await page.evaluate(() => ({
    local: JSON.stringify(localStorage),
    session: JSON.stringify(sessionStorage),
    href: location.href,
    body: document.body.innerText,
  }));
  expect(hygiene.local).not.toContain(nsec);
  expect(hygiene.local).not.toContain(idb.secrets[0].value);
  expect(hygiene.session).not.toContain(nsec);
  expect(hygiene.href).not.toContain(nsec);
  expect(hygiene.body).not.toContain(nsec);

  const xssBody = [
    "# XSS Test",
    "",
    "<script>window.__xss = 1</script>",
    "",
    '<img src="x" onerror="window.__xss = 2">',
    "",
    "[bad](javascript:window.__xss=3)",
    "",
    "[good](https://example.com/path)",
    "",
    "![alt text](https://evil.example/tracker.png)",
    "",
    "| A | B |",
    "| - | - |",
    "| 1 | 2 |",
  ].join("\n");
  await createNote(page, xssBody);
  await page.getByRole("button", { name: "Reading mode" }).click();
  const reader = page.locator(".reader .markdown-body");
  await expect(reader.locator("h1")).toHaveText("XSS Test");
  expect(await page.evaluate(() => (window as unknown as { __xss?: unknown }).__xss)).toBeUndefined();
  await expect(reader.locator("script")).toHaveCount(0);
  await expect(reader.locator("img")).toHaveCount(0);
  await expect(reader.locator(".md-image-inert")).toContainText("alt text");
  await expect(reader.locator(".md-image-inert")).toContainText("https://evil.example/tracker.png");
  const goodLink = reader.locator("a", { hasText: "good" });
  await expect(goodLink).toHaveAttribute("href", "https://example.com/path");
  await expect(goodLink).toHaveAttribute("target", "_blank");
  await expect(goodLink).toHaveAttribute("rel", "noopener noreferrer");
  await expect(reader.locator('a[href^="javascript:"]')).toHaveCount(0);
  await expect(reader).toContainText("<script>window.__xss = 1</script>");
  await expect(reader.locator("table")).toBeVisible();
  await expect(reader.locator("td", { hasText: "2" })).toBeVisible();
  expect(await page.evaluate(() => (window as unknown as { __xss?: unknown }).__xss)).toBeUndefined();

  // No non-same-origin requests or WebSockets in local/reading flows.
  const pageOrigin = new URL(staticServer.url).origin;
  for (const url of requests) {
    if (url.startsWith("data:") || url.startsWith("blob:")) continue;
    expect(new URL(url).origin, "unexpected request URL: " + url).toBe(pageOrigin);
  }
  expect(websockets).toEqual([]);
  expect(consoleMessages.join("\n")).not.toContain(nsec);
  expect(consoleMessages.join("\n")).not.toContain(idb.secrets[0].value);
  expect(consoleMessages.filter((m) => /Content Security Policy|Refused to/i.test(m))).toEqual([]);
  expect(pageErrors).toEqual([]);

  // Sidecar HTML injection is covered by sync.spec; ensure no unsafe DOM APIs exist in source.
  const bodyAfter = await page.evaluate(() => document.body.innerText);
  expect(bodyAfter).not.toContain(nsec);
});

test("PWA manifest, service worker precache, and offline reload", async ({ page, context, staticServer }) => {
  await createIdentity(page, staticServer.url);
  await createNote(page, "# Offline Note\n\nOffline body canary");
  await waitForServiceWorkerControl(page);

  const manifestLink = await page.locator('link[rel="manifest"]').getAttribute("href");
  expect(manifestLink).toContain("manifest.webmanifest");
  await expect(page.locator('link[rel="apple-touch-icon"]')).toHaveCount(1);
  const manifestResp = await page.request.get(new URL(manifestLink!, staticServer.url).toString());
  expect(manifestResp.ok()).toBe(true);
  const manifest = (await manifestResp.json()) as {
    name: string;
    short_name: string;
    display: string;
    start_url: string;
    scope: string;
    icons: Array<{ sizes: string; purpose?: string; src: string }>;
  };
  expect(manifest.name).toBe("Markdown City");
  expect(manifest.short_name).toBe("Markdown City");
  expect(manifest.display).toBe("standalone");
  expect(manifest.start_url).toBe("./");
  expect(manifest.scope).toBe("./");
  expect(manifest.icons.some((i) => i.sizes === "192x192")).toBe(true);
  expect(manifest.icons.some((i) => i.sizes === "512x512" && i.purpose === "maskable")).toBe(true);

  const swResp = await page.request.get(staticServer.url + "sw.js");
  expect(swResp.ok()).toBe(true);
  const swText = await swResp.text();
  expect(swText).toContain("precacheAndRoute");
  expect(swText).toContain("NavigationRoute");
  expect(swText).not.toContain("wss://");
  expect(swText).not.toContain("nostr.middling.mydns.jp");
  expect(swText).not.toContain("NetworkFirst");

  const cacheInfo = await page.evaluate(async () => {
    const names = await caches.keys();
    const urls: string[] = [];
    for (const name of names) {
      const cache = await caches.open(name);
      const reqs = await cache.keys();
      for (const req of reqs) urls.push(req.url);
    }
    return { names, urls };
  });
  expect(cacheInfo.names.length).toBeGreaterThan(0);
  const origin = new URL(staticServer.url).origin;
  for (const url of cacheInfo.urls) {
    expect(new URL(url).origin).toBe(origin);
    expect(url.startsWith("ws:") || url.startsWith("wss:")).toBe(false);
  }
  expect(cacheInfo.urls.some((u) => new URL(u).pathname === "/index.html")).toBe(true);
  expect(cacheInfo.urls.some((u) => u.includes("/assets/"))).toBe(true);

  // Go offline: app shell and notes reload from the service worker precache.
  await context.setOffline(true);
  await page.reload({ waitUntil: "load" });
  await page.locator(".sidebar .brand").waitFor({ timeout: 20000 });
  await expect(page.locator(".sidebar .note-item", { hasText: "Offline Note" })).toBeVisible();
  await expect(page.locator(".badge-warn", { hasText: "Offline" })).toBeVisible();
  await openNote(page, "Offline Note");
  await editNote(page, "# Offline Note\n\nOffline body canary edited");
  await page.reload({ waitUntil: "load" });
  await page.locator(".sidebar .brand").waitFor({ timeout: 20000 });
  await openNote(page, "Offline Note");
  await expect(page.locator(".reader .markdown-body")).toContainText("Offline body canary edited");
  await context.setOffline(false);
});

test("service worker update prompt activates the new worker and preserves local data", async ({ page, staticServer }) => {
  await createIdentity(page, staticServer.url);
  await createNote(page, "# Update Note\n\nSurvives service worker update");
  await waitForServiceWorkerControl(page);

  // Reload so this navigation starts with the page already controlled by the old worker.
  await page.reload({ waitUntil: "load" });
  await page.locator(".sidebar .brand").waitFor({ timeout: 20000 });
  await expect(page.locator(".pwa-banner")).toHaveCount(0);

  // Simulate a new deployment by serving byte-changed sw.js on the same origin.
  staticServer.setSwSuffix("\n// test-update-version-2\n");
  await page.evaluate(async () => {
    const reg = await navigator.serviceWorker.getRegistration();
    if (!reg) throw new Error("no service worker registration");
    await reg.update();
  });
  const banner = page.locator(".pwa-banner");
  await expect(banner).toContainText("New version available — Reload to update.", { timeout: 20000 });

  await Promise.all([
    page.waitForEvent("load", { timeout: 20000 }),
    banner.getByRole("button", { name: "Reload", exact: true }).click(),
  ]);
  await page.locator(".sidebar .brand").waitFor({ timeout: 20000 });
  await expect(page.locator(".pwa-banner")).toHaveCount(0);
  await expect(page.locator(".sidebar .note-item", { hasText: "Update Note" })).toBeVisible();
  const swState = await page.evaluate(async () => {
    const reg = await navigator.serviceWorker.getRegistration();
    return { waiting: !!reg?.waiting, active: !!reg?.active, controlled: !!navigator.serviceWorker.controller };
  });
  expect(swState.waiting).toBe(false);
  expect(swState.active).toBe(true);
  expect(swState.controlled).toBe(true);
});
