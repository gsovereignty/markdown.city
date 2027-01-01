import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { copyFileSync, mkdirSync, readFileSync, rmSync, existsSync } from "node:fs";
import { createServer, type IncomingMessage, type Server } from "node:http";
import { createServer as createNetServer, type AddressInfo } from "node:net";
import path from "node:path";
import { fileURLToPath } from "node:url";
import QRCode from "qrcode";
import { expect, type Page, type Locator } from "@playwright/test";
import { parseIdentityInput } from "../src/core/pairing";
import { createSidecarWrap } from "../src/core/giftwrap";
import { identityPublicKeyHex } from "../src/core/identity";
import { contentHash } from "../src/core/sidecar";
import type { Sidecar } from "../src/core/types";

const HERE = path.dirname(fileURLToPath(import.meta.url));
export const WEB_ROOT = path.resolve(HERE, "..");
export const REPO_ROOT = path.resolve(WEB_ROOT, "..");
export const DIST_DIR = path.join(WEB_ROOT, "dist");
const TMP_ROOT = path.join(WEB_ROOT, ".e2e-tmp");

const MIME: Record<string, string> = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".webmanifest": "application/manifest+json; charset=utf-8",
  ".png": "image/png",
  ".svg": "image/svg+xml",
  ".ico": "image/x-icon",
  ".txt": "text/plain; charset=utf-8",
};

export interface StaticServer {
  url: string;
  port: number;
  close: () => Promise<void>;
  // Test-only hook: append bytes to the served sw.js to simulate a new deployment.
  setSwSuffix: (suffix: string) => void;
}

export async function startStaticServer(): Promise<StaticServer> {
  if (!existsSync(path.join(DIST_DIR, "index.html"))) {
    throw new Error("web/dist is missing. Run npm run build:e2e before running Playwright tests.");
  }
  let swSuffix = "";
  const server: Server = createServer((req, res) => {
    try {
      const method = req.method ?? "GET";
      if (method !== "GET" && method !== "HEAD") {
        res.writeHead(405, { Allow: "GET, HEAD" });
        res.end();
        return;
      }
      const reqUrl = new URL(req.url ?? "/", "http://127.0.0.1");
      let pathname = decodeURIComponent(reqUrl.pathname);
      if (pathname === "/") pathname = "/index.html";
      const resolved = path.resolve(DIST_DIR, "." + pathname);
      if (!resolved.startsWith(DIST_DIR + path.sep) && resolved !== DIST_DIR) {
        res.writeHead(403);
        res.end();
        return;
      }
      if (!existsSync(resolved)) {
        res.writeHead(404);
        res.end("not found");
        return;
      }
      const ext = path.extname(resolved).toLowerCase();
      let data = readFileSync(resolved);
      if (pathname === "/sw.js" && swSuffix) {
        data = Buffer.concat([data, Buffer.from(swSuffix, "utf8")]);
      }
      res.writeHead(200, {
        "Content-Type": MIME[ext] ?? "application/octet-stream",
        "Content-Length": data.length,
        "Cache-Control": "no-store",
        "Service-Worker-Allowed": "/",
      });
      if (method === "HEAD") res.end();
      else res.end(data);
    } catch {
      res.writeHead(500);
      res.end("error");
    }
  });
  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => resolve());
  });
  const address = server.address() as AddressInfo;
  return {
    url: "http://127.0.0.1:" + address.port + "/",
    port: address.port,
    close: () =>
      new Promise<void>((resolve) => {
        server.close(() => resolve());
      }),
    setSwSuffix: (suffix: string) => {
      swSuffix = suffix;
    },
  };
}

export async function getFreePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const srv = createNetServer();
    srv.once("error", reject);
    srv.listen(0, "127.0.0.1", () => {
      const port = (srv.address() as AddressInfo).port;
      srv.close(() => resolve(port));
    });
  });
}

export interface CaptureRecord {
  dir: string;
  conn?: number;
  ts?: string;
  raw?: string;
  event?: unknown;
  [key: string]: unknown;
}

export interface LocalRelay {
  url: string;
  port: number;
  capturePath: string;
  stop: () => Promise<void>;
  readCapture: () => CaptureRecord[];
  readRawCapture: () => string;
}

let relayPrepared = false;

function prepareRelayScript(): string {
  const dir = path.join(TMP_ROOT, "relay");
  const target = path.join(dir, "relay.js");
  if (!relayPrepared) {
    mkdirSync(dir, { recursive: true });
    copyFileSync(path.join(REPO_ROOT, "relay", "relay.js"), target);
    relayPrepared = true;
  }
  return target;
}

export async function startRelay(options: { port?: number; delayMs?: number } = {}): Promise<LocalRelay> {
  const relayScript = prepareRelayScript();
  const port = options.port ?? (await getFreePort());
  mkdirSync(TMP_ROOT, { recursive: true });
  const capturePath = path.join(TMP_ROOT, "capture-" + port + "-" + Date.now() + "-" + Math.random().toString(36).slice(2) + ".jsonl");
  const relayArgs = [relayScript, "--port", String(port), "--capture", capturePath];
  if (options.delayMs && options.delayMs > 0) relayArgs.push("--eose-delay-ms", String(options.delayMs));
  const child = spawn(process.execPath, relayArgs, { cwd: WEB_ROOT, stdio: ["ignore", "pipe", "pipe"] });
  await new Promise<void>((resolve, reject) => {
    let out = "";
    let err = "";
    const timer = setTimeout(() => {
      reject(new Error("relay start timeout: " + out + " " + err));
    }, 15000);
    const onData = (chunk: Buffer) => {
      out += chunk.toString();
      if (out.includes("relay listening on ws://127.0.0.1:" + port)) {
        clearTimeout(timer);
        resolve();
      }
    };
    child.stdout.on("data", onData);
    child.stderr.on("data", (chunk: Buffer) => {
      err += chunk.toString();
    });
    child.once("exit", (code) => {
      clearTimeout(timer);
      reject(new Error("relay exited early code " + code + " " + out + " " + err));
    });
  });
  let stopped = false;
  return {
    url: "ws://127.0.0.1:" + port,
    port,
    capturePath,
    stop: async () => {
      if (stopped) return;
      stopped = true;
      if (child.exitCode !== null) return;
      await new Promise<void>((resolve) => {
        const timer = setTimeout(() => {
          try {
            child.kill("SIGKILL");
          } catch {
            /* ignore */
          }
          resolve();
        }, 3000);
        child.once("exit", () => {
          clearTimeout(timer);
          resolve();
        });
        try {
          child.kill("SIGTERM");
        } catch {
          clearTimeout(timer);
          resolve();
        }
      });
    },
    readCapture: () => {
      if (!existsSync(capturePath)) return [];
      const text = readFileSync(capturePath, "utf8");
      const out: CaptureRecord[] = [];
      for (const line of text.split("\n")) {
        if (!line.trim()) continue;
        try {
          out.push(JSON.parse(line) as CaptureRecord);
        } catch {
          /* ignore partial line */
        }
      }
      return out;
    },
    readRawCapture: () => (existsSync(capturePath) ? readFileSync(capturePath, "utf8") : ""),
  };
}

export interface BlossomRequestRecord {
  method: string;
  path: string;
  authorization: string | null;
}

export interface LocalBlossomBlob {
  bytes: Uint8Array;
  mime: string;
}

export interface LocalBlossomFailures {
  upload?: boolean;
  mirror?: boolean;
  fetch?: boolean;
}

export interface LocalBlossom {
  url: string;
  port: number;
  requests: BlossomRequestRecord[];
  blobs: () => Map<string, LocalBlossomBlob>;
  setFailures: (failures: LocalBlossomFailures) => void;
  setDelayMs: (ms: number) => void;
  stop: () => Promise<void>;
}

const BLOSSOM_MIME_BY_EXT: Record<string, string> = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
  ".gif": "image/gif",
  ".avif": "image/avif",
};

function detectBlossomMime(bytes: Uint8Array): string | null {
  if (bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) return "image/png";
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "image/jpeg";
  if (bytes.length >= 6 && bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46) return "image/gif";
  if (bytes.length >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46 && bytes[8] === 0x57 && bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50) {
    return "image/webp";
  }
  if (bytes.length >= 12 && bytes[4] === 0x66 && bytes[5] === 0x74 && bytes[6] === 0x79 && bytes[7] === 0x70) {
    const brand = String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]);
    if (brand === "avif" || brand === "avis") return "image/avif";
  }
  return null;
}

function blossomExt(mime: string): string {
  switch (mime) {
    case "image/jpeg":
      return ".jpg";
    case "image/webp":
      return ".webp";
    case "image/gif":
      return ".gif";
    case "image/avif":
      return ".avif";
    default:
      return ".png";
  }
}

function readRequestBody(req: IncomingMessage, maxBytes: number): Promise<Uint8Array> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let total = 0;
    req.on("data", (chunk: Buffer) => {
      total += chunk.length;
      if (total > maxBytes) {
        reject(new Error("body too large"));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => resolve(new Uint8Array(Buffer.concat(chunks))));
    req.on("error", reject);
  });
}

/**
 * Loopback HTTP Blossom mock for E2E: BUD-13 PUT /<sha>, legacy PUT /upload, POST /<sha>
 * mirroring, and GET/HEAD blob fetches with CORS and controllable failure/delay modes.
 */
export async function startBlossomServer(): Promise<LocalBlossom> {
  const blobs = new Map<string, LocalBlossomBlob>();
  const requests: BlossomRequestRecord[] = [];
  let failures: LocalBlossomFailures = {};
  let delayMs = 0;
  const port = await getFreePort();
  const base = "http://127.0.0.1:" + port;

  const cors = (res: import("node:http").ServerResponse) => {
    res.setHeader("Access-Control-Allow-Origin", "*");
    res.setHeader("Access-Control-Allow-Methods", "GET, HEAD, PUT, POST, OPTIONS");
    res.setHeader("Access-Control-Allow-Headers", "Authorization, Content-Type, Accept");
    res.setHeader("Access-Control-Expose-Headers", "Content-Type, Content-Length, X-Reason");
    res.setHeader("Cache-Control", "no-store");
  };
  const writeJson = (res: import("node:http").ServerResponse, status: number, body: unknown) => {
    const text = JSON.stringify(body);
    res.writeHead(status, { "Content-Type": "application/json", "Content-Length": String(Buffer.byteLength(text)) });
    res.end(text);
  };
  const sleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

  const server: Server = createServer((req, res) => {
    void (async () => {
      try {
        cors(res);
        const method = (req.method ?? "GET").toUpperCase();
        const reqUrl = new URL(req.url ?? "/", base);
        const pathname = decodeURIComponent(reqUrl.pathname);
        requests.push({ method, path: pathname, authorization: req.headers.authorization ?? null });
        if (method === "OPTIONS") {
          res.writeHead(204);
          res.end();
          return;
        }
        const blobMatch = /^\/([0-9a-f]{64})(\.[a-z0-9]{1,8})?$/i.exec(pathname);
        if (method === "PUT") {
          if (failures.upload) {
            res.writeHead(503, { "X-Reason": "upload disabled" });
            res.end("upload disabled");
            return;
          }
          if (delayMs > 0) await sleep(delayMs);
          let body: Uint8Array;
          try {
            body = await readRequestBody(req, 21 * 1024 * 1024);
          } catch {
            res.writeHead(413, { "X-Reason": "too large" });
            res.end("too large");
            return;
          }
          const hash = createHash("sha256").update(body).digest("hex");
          if (pathname !== "/upload") {
            if (!blobMatch || blobMatch[1].toLowerCase() !== hash) {
              res.writeHead(400, { "X-Reason": "hash mismatch" });
              res.end("hash mismatch");
              return;
            }
          }
          const detected = detectBlossomMime(body);
          if (!detected) {
            res.writeHead(415, { "X-Reason": "unsupported media type" });
            res.end("unsupported media type");
            return;
          }
          blobs.set(hash, { bytes: body, mime: detected });
          writeJson(res, 200, {
            url: base + "/" + hash + blossomExt(detected),
            sha256: hash,
            size: body.length,
            type: detected,
            uploaded: Math.floor(Date.now() / 1000),
          });
          return;
        }
        if (method === "POST") {
          if (failures.mirror) {
            res.writeHead(502, { "X-Reason": "mirror disabled" });
            res.end("mirror disabled");
            return;
          }
          if (delayMs > 0) await sleep(delayMs);
          if (!blobMatch) {
            res.writeHead(404);
            res.end("not found");
            return;
          }
          const wanted = blobMatch[1].toLowerCase();
          let text = "";
          try {
            text = new TextDecoder().decode(await readRequestBody(req, 64 * 1024));
          } catch {
            res.writeHead(413);
            res.end();
            return;
          }
          const sources = text
            .split("\n")
            .map((line) => line.trim())
            .filter((line) => line.length > 0)
            .slice(0, 8);
          let stored: LocalBlossomBlob | null = blobs.get(wanted) ?? null;
          for (const source of sources) {
            if (stored) break;
            try {
              const response = await fetch(source);
              if (!response.ok) continue;
              const bytes = new Uint8Array(await response.arrayBuffer());
              const hash = createHash("sha256").update(bytes).digest("hex");
              if (hash !== wanted) continue;
              const mime = detectBlossomMime(bytes);
              if (!mime) continue;
              stored = { bytes, mime };
              blobs.set(wanted, stored);
            } catch {
              /* try next source */
            }
          }
          if (!stored) {
            res.writeHead(502, { "X-Reason": "no source available" });
            res.end("no source available");
            return;
          }
          writeJson(res, 200, {
            url: base + "/" + wanted + blossomExt(stored.mime),
            sha256: wanted,
            size: stored.bytes.length,
            type: stored.mime,
            uploaded: Math.floor(Date.now() / 1000),
          });
          return;
        }
        if (method === "GET" || method === "HEAD") {
          if (failures.fetch) {
            res.writeHead(503, { "X-Reason": "fetch disabled" });
            res.end("fetch disabled");
            return;
          }
          if (!blobMatch) {
            if (pathname === "/" || pathname === "/index.html") {
              writeJson(res, 200, { status: "ok", blossom: true });
              return;
            }
            res.writeHead(404);
            res.end("not found");
            return;
          }
          const wanted = blobMatch[1].toLowerCase();
          const blob = blobs.get(wanted);
          if (!blob) {
            res.writeHead(404, { "X-Reason": "not found" });
            res.end("not found");
            return;
          }
          res.writeHead(200, {
            "Content-Type": blob.mime,
            "Content-Length": String(blob.bytes.length),
          });
          if (method === "HEAD") res.end();
          else res.end(Buffer.from(blob.bytes));
          return;
        }
        res.writeHead(405, { Allow: "GET, HEAD, PUT, POST, OPTIONS" });
        res.end("method not allowed");
      } catch {
        try {
          res.writeHead(500);
          res.end("error");
        } catch {
          /* response already sent */
        }
      }
    })();
  });

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, "127.0.0.1", () => resolve());
  });

  return {
    url: base,
    port,
    requests,
    blobs: () => blobs,
    setFailures: (next: LocalBlossomFailures) => {
      failures = { ...next };
    },
    setDelayMs: (ms: number) => {
      delayMs = Math.max(0, Math.trunc(ms));
    },
    stop: () =>
      new Promise<void>((resolve) => {
        server.close(() => resolve());
      }),
  };
}



export function cleanupTempDir(): void {
  try {
    rmSync(TMP_ROOT, { recursive: true, force: true });
  } catch {
    /* ignore */
  }
}

// MARK: UI helpers

export async function createIdentity(page: Page, baseUrl: string, options: { reveal?: boolean } = {}): Promise<{ nsec?: string }> {
  await page.goto(baseUrl);
  await page.locator(".sidebar .brand").waitFor({ timeout: 15000 });
  await expect(page.locator(".sidebar .note-item", { hasText: "Welcome to Markdown City" })).toBeVisible({ timeout: 15000 });
  let nsec: string | undefined;
  if (options.reveal) {
    await openSettings(page);
    const identitySection = page.locator('.settings-section[aria-label="Identity"]');
    await identitySection.getByRole("button", { name: "Reveal", exact: true }).click();
    const el = identitySection.getByTestId("settings-secret");
    await el.waitFor();
    nsec = ((await el.textContent()) ?? "").trim();
    await identitySection.getByRole("button", { name: "Hide", exact: true }).click();
    await closeSettings(page);
  }
  return { nsec };
}

// Test-only synthetic camera: serves a QR code as a canvas MediaStream and simulates the
// native BarcodeDetector failing, so the bundled jsQR fallback path is exercised.
export async function installSyntheticQrCamera(page: Page, payload: string): Promise<void> {
  const qrDataUrl = await QRCode.toDataURL(payload, { errorCorrectionLevel: "M", margin: 2, width: 512 });
  await page.addInitScript(
    ({ qr }: { qr: string }) => {
      class FailingBarcodeDetector {
        static async getSupportedFormats() {
          return ["qr_code"];
        }
        async detect() {
          throw new Error("native detector failed");
        }
      }
      Object.defineProperty(window, "BarcodeDetector", { configurable: true, value: FailingBarcodeDetector });
      const img = new Image();
      img.src = qr;
      const canvas = document.createElement("canvas");
      canvas.width = 512;
      canvas.height = 512;
      const ctx = canvas.getContext("2d")!;
      const loaded = new Promise<void>((resolve, reject) => {
        if (img.complete) resolve();
        else {
          img.onload = () => resolve();
          img.onerror = () => reject(new Error("QR image failed to load"));
        }
        window.setTimeout(() => reject(new Error("QR image load timeout")), 5000);
      });
      Object.defineProperty(navigator, "mediaDevices", {
        configurable: true,
        value: {
          getUserMedia: async () => {
            await loaded;
            let tick = 0;
            const paint = () => {
              tick += 1;
              ctx.fillStyle = "#ffffff";
              ctx.fillRect(0, 0, 512, 512);
              ctx.drawImage(img, 1, 1, 510, 510);
              ctx.fillStyle = tick % 2 ? "#ffffff" : "#fefefe";
              ctx.fillRect(0, 0, 1, 1);
            };
            paint();
            const stream = canvas.captureStream(8);
            window.setInterval(paint, 150);
            return stream;
          },
        },
      });
    },
    { qr: qrDataUrl },
  );
}

export async function signInWithQr(page: Page, baseUrl: string, raw: string): Promise<void> {
  await installSyntheticQrCamera(page, raw);
  await page.goto(baseUrl);
  await page.locator(".sidebar .brand").waitFor({ timeout: 15000 });
  await page.locator(".sidebar").getByRole("button", { name: "Sign in", exact: true }).click();
  const signInDialog = page.getByRole("dialog", { name: "Sign in" });
  await signInDialog.waitFor({ state: "visible", timeout: 15000 });
  await signInDialog.getByRole("button", { name: "Start camera" }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0, { timeout: 20000 });
}


// Read the raw Markdown source out of the contenteditable live-styled editor.
export async function readEditorSource(page: Page, selector: string = "#note-body"): Promise<string> {
  return page.locator(selector).evaluate((node) => {
    const root = node as HTMLElement;
    const serialize = (child: Node): string => {
      if (child.nodeType === Node.TEXT_NODE) return (child as Text).data;
      if (child.nodeType === Node.ELEMENT_NODE && (child as Element).tagName === "BR") return "\n";
      let out = "";
      for (const c of Array.from(child.childNodes)) out += serialize(c);
      return out;
    };
    const hasText = (n: Node): boolean => {
      if (n.nodeType === Node.TEXT_NODE) return (n as Text).data.length > 0;
      return Array.from(n.childNodes).some(hasText);
    };
    const serializeLine = (el: HTMLElement): string => {
      if (!hasText(el)) return "";
      const kids = Array.from(el.childNodes);
      if (kids.length === 1 && kids[0].nodeName === "BR") return "";
      return kids.map(serialize).join("");
    };
    const children = Array.from(root.childNodes);
    const lines = children.filter((c) => c.nodeName === "DIV");
    let result: string;
    if (children.length > 0 && lines.length === children.length) {
      result = lines.map((l) => serializeLine(l as HTMLElement)).join("\n");
    } else {
      result = children.map(serialize).join("");
    }
    return result.replace(/\u00a0/g, " ");
  });
}

export async function expectEditorSource(page: Page, expected: string, selector: string = "#note-body"): Promise<void> {
  await expect.poll(() => readEditorSource(page, selector)).toBe(expected);
}

export function newNoteButton(page: Page): Locator {
  return page.locator(".sidebar .sidebar-top").getByRole("button", { name: "New note", exact: true });
}

export async function createNote(page: Page, body: string, tags: string = ""): Promise<void> {
  const before = await page.evaluate(() => location.hash);
  await newNoteButton(page).click();
  await page.waitForFunction(
    (prev) => location.hash.startsWith("#/notes/") && location.hash !== prev,
    before,
    { timeout: 15000 },
  );
  const editor = page.locator("#note-body");
  await editor.waitFor({ state: "visible", timeout: 15000 });
  await expect.poll(() => readEditorSource(page), { timeout: 10000 }).toBe("");
  await editor.fill(body);
  if (tags) await page.locator("#note-tags").fill(tags);
  await page.getByRole("button", { name: "Save note" }).click();
  await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.", { timeout: 15000 });
}

export async function openNote(page: Page, titleText: string): Promise<void> {
  const item = page.locator(".sidebar .note-item", { hasText: titleText }).first();
  await item.click();
  await expect(page.locator(".note-heading")).toContainText(titleText, { timeout: 15000 });
}

export async function ensureReadingMode(page: Page): Promise<void> {
  const btn = page.getByRole("button", { name: "Reading mode" });
  if ((await btn.count()) > 0) {
    await btn.click();
  }
  await page.locator(".reader").waitFor({ state: "visible", timeout: 10000 });
}

export async function enterEditMode(page: Page): Promise<void> {
  const edit = page.getByRole("button", { name: "Edit note" });
  if ((await edit.count()) > 0) {
    await edit.click();
  }
  await page.locator("#note-body").waitFor({ state: "visible" });
}

export async function editNote(page: Page, body: string, tags?: string): Promise<void> {
  await enterEditMode(page);
  await page.locator("#note-body").fill(body);
  if (tags !== undefined) await page.locator("#note-tags").fill(tags);
  await page.getByRole("button", { name: "Save note" }).click();
  await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.", { timeout: 15000 });
}

export async function openSettings(page: Page): Promise<void> {
  await page.locator(".sidebar").getByRole("button", { name: "Settings", exact: true }).click();
  await page.locator(".settings-screen").waitFor({ state: "visible", timeout: 15000 });
}

export async function closeSettings(page: Page): Promise<void> {
  await page.getByRole("button", { name: "Back from settings" }).click();
  await expect(page.locator(".settings-screen")).toHaveCount(0);
}

export async function configureRelay(page: Page, relayUrl: string): Promise<void> {
  await openSettings(page);
  await page.locator("#relay-text").fill(relayUrl);
  await page.getByRole("button", { name: "Save relays" }).click();
  await expect(page.locator(".global-notice")).toContainText("Relays saved", { timeout: 15000 });
  await closeSettings(page);
}

export async function syncAndWait(page: Page, timeout: number = 45000): Promise<void> {
  await page.evaluate(() => {
    const w = window as unknown as {
      __mcSyncSeenBusy?: boolean;
      __mcSyncDone?: boolean;
      __mcSyncObserver?: MutationObserver;
    };
    w.__mcSyncSeenBusy = false;
    w.__mcSyncDone = false;
    const btn = document.querySelector(".sidebar .sync-controls button") as HTMLButtonElement | null;
    if (!btn) return;
    if (btn.getAttribute("aria-busy") === "true") w.__mcSyncSeenBusy = true;
    w.__mcSyncObserver?.disconnect();
    const obs = new MutationObserver(() => {
      if (btn.getAttribute("aria-busy") === "true") w.__mcSyncSeenBusy = true;
      if (w.__mcSyncSeenBusy && btn.getAttribute("aria-busy") === "false" && !btn.disabled) {
        w.__mcSyncDone = true;
      }
    });
    obs.observe(btn, { attributes: true, attributeFilter: ["aria-busy", "disabled"] });
    w.__mcSyncObserver = obs;
  });
  await page.locator(".sidebar .sync-controls button").first().click();
  await page.waitForFunction(
    () => (window as unknown as { __mcSyncDone?: boolean }).__mcSyncDone === true,
    undefined,
    { timeout },
  );
}

export async function deleteOpenNote(page: Page): Promise<void> {
  await page.locator(".note-pane").getByRole("button", { name: "Delete", exact: true }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Delete note", exact: true }).click();
  await expect(page.locator(".global-notice")).toContainText("Note deleted", { timeout: 15000 });
}

export interface IdbDump {
  settings: Array<{ key: string; value: string }>;
  secrets: Array<{ key: string; value: string }>;
  notes: Array<Record<string, unknown>>;
  meta: Array<Record<string, unknown>>;
  outbox: Array<Record<string, unknown>>;
  ops: Array<Record<string, unknown>>;
}

export async function dumpIdb(page: Page): Promise<IdbDump> {
  return page.evaluate(async () => {
    const db = await new Promise<IDBDatabase>((resolve, reject) => {
      const req = indexedDB.open("markdown-city");
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    });
    const readAll = (name: string) =>
      new Promise<Array<Record<string, unknown>>>((resolve, reject) => {
        const tx = db.transaction(name, "readonly");
        const req = tx.objectStore(name).getAll();
        req.onsuccess = () => resolve(req.result as Array<Record<string, unknown>>);
        req.onerror = () => reject(req.error);
      });
    const settings = (await readAll("settings")) as unknown as Array<{ key: string; value: string }>;
    const secrets = (await readAll("secrets")) as unknown as Array<{ key: string; value: string }>;
    const notes = await readAll("notes");
    const meta = await readAll("note_meta");
    const outbox = await readAll("outbox");
    const ops = await readAll("ops");
    db.close();
    return { settings, secrets, notes, meta, outbox, ops };
  });
}

export async function publishSidecarToRelay(
  relayUrl: string,
  identityNsec: string,
  noteId: string,
  title: string,
  body: string,
  tags: string[],
  summary: string,
  keywords: string[],
  model: string = "native-test-model",
): Promise<void> {
  const imported = parseIdentityInput(identityNsec);
  const pubHex = identityPublicKeyHex(imported.privKey);
  const sidecar: Sidecar = {
    v: 2,
    op: "meta",
    id: noteId,
    content_hash: contentHash(title, body, tags),
    summary,
    keywords,
    model,
    generated_at: Date.now(),
    device: "native-test-device",
    op_id: "a1b2c3d4e5f60718",
  };
  const wrap = createSidecarWrap(sidecar, imported.privKey, pubHex, Date.now());
  await new Promise<void>((resolve, reject) => {
    const ws = new WebSocket(relayUrl);
    const timer = setTimeout(() => {
      try {
        ws.close();
      } catch {
        /* ignore */
      }
      reject(new Error("publish sidecar timeout"));
    }, 10000);
    ws.onopen = () => {
      ws.send(JSON.stringify(["EVENT", wrap]));
    };
    ws.onmessage = (event) => {
      try {
        const msg = JSON.parse(String(event.data));
        if (Array.isArray(msg) && msg[0] === "OK" && msg[1] === wrap.id) {
          clearTimeout(timer);
          ws.close();
          if (msg[2] === true) resolve();
          else reject(new Error("relay rejected sidecar wrap: " + String(msg[3])));
        }
      } catch {
        /* ignore */
      }
    };
    ws.onerror = () => {
      clearTimeout(timer);
      reject(new Error("websocket error publishing sidecar"));
    };
  });
}

export async function waitForServiceWorkerControl(page: Page, timeout: number = 20000): Promise<void> {
  await page.waitForFunction(
    async () => {
      if (!("serviceWorker" in navigator)) return false;
      const reg = await navigator.serviceWorker.ready;
      return !!reg.active && !!navigator.serviceWorker.controller;
    },
    undefined,
    { timeout },
  );
}
