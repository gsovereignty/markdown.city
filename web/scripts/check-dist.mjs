#!/usr/bin/env node
// Production static-build audit for Markdown City Web.
// Verifies that web/dist contains only static files, ships the strict CSP,
// has no inline code or remote asset references, and stays within size budgets.
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { extname, join, relative, resolve } from "node:path";
import { gzipSync } from "node:zlib";

const WEB_ROOT = resolve(import.meta.dirname, "..");
const DIST = resolve(process.argv[2] ?? join(WEB_ROOT, "dist"));
const SRC = join(WEB_ROOT, "src");

const EXPECTED_CSP = [
  "default-src 'self'",
  "script-src 'self'",
  "style-src 'self'",
  "img-src 'self' data: blob:",
  "font-src 'self'",
  "connect-src 'self' wss: https:",
  "worker-src 'self'",
  "manifest-src 'self'",
  "media-src 'self' blob:",
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'none'",
].join("; ");

const ALLOWED_EXTENSIONS = new Set([".html", ".js", ".css", ".webmanifest", ".png", ".svg", ".ico", ".txt", ".woff2"]);
const MAX_TOTAL_DIST_BYTES = 3 * 1024 * 1024;
const MAX_TOTAL_JS_RAW_BYTES = 1100 * 1024;
const MAX_TOTAL_JS_GZIP_BYTES = 320 * 1024;
const MAX_SINGLE_JS_RAW_BYTES = 500 * 1024;

const errors = [];
const notes = [];
const fail = (msg) => errors.push(msg);

function walk(dir) {
  const out = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) out.push(...walk(full));
    else out.push(full);
  }
  return out;
}

function pngSize(buf) {
  if (buf.length < 24 || buf.readUInt32BE(0) !== 0x89504e47 || buf.toString("ascii", 12, 16) !== "IHDR") return null;
  return { width: buf.readUInt32BE(16), height: buf.readUInt32BE(20) };
}

function stripHtmlComments(html) {
  return html.replace(/<!--[\s\S]*?-->/g, "");
}

if (!existsSync(DIST)) {
  console.error("check-dist: dist directory not found: " + DIST);
  process.exit(1);
}

const files = walk(DIST).sort();
let totalBytes = 0;
let totalJsRaw = 0;
let totalJsGzip = 0;
const jsFiles = [];

for (const file of files) {
  const rel = relative(DIST, file).split("\\").join("/");
  const ext = extname(file).toLowerCase();
  const size = statSync(file).size;
  totalBytes += size;
  if (!ALLOWED_EXTENSIONS.has(ext)) fail(`disallowed file in static build: ${rel}`);
  if (rel.endsWith(".map") || /sourceMappingURL/.test(rel)) fail(`source map shipped: ${rel}`);
  if (/(^|\/)(server|api|functions?)(\/|\.)/i.test(rel)) fail(`possible server artifact in build: ${rel}`);
  if (ext === ".js" || ext === ".mjs" || ext === ".cjs") {
    const buf = readFileSync(file);
    const gz = gzipSync(buf, { level: 9 }).length;
    totalJsRaw += buf.length;
    totalJsGzip += gz;
    jsFiles.push({ rel, size: buf.length, gzip: gz });
    if (buf.length > MAX_SINGLE_JS_RAW_BYTES) {
      fail(`JS chunk exceeds single-chunk budget: ${rel} is ${buf.length} bytes (max ${MAX_SINGLE_JS_RAW_BYTES})`);
    }
  }
}

if (totalBytes > MAX_TOTAL_DIST_BYTES) {
  fail(`dist total size ${totalBytes} bytes exceeds budget ${MAX_TOTAL_DIST_BYTES}`);
}
if (totalJsRaw > MAX_TOTAL_JS_RAW_BYTES) {
  fail(`total JS raw size ${totalJsRaw} bytes exceeds budget ${MAX_TOTAL_JS_RAW_BYTES}`);
}
if (totalJsGzip > MAX_TOTAL_JS_GZIP_BYTES) {
  fail(`total JS gzip size ${totalJsGzip} bytes exceeds budget ${MAX_TOTAL_JS_GZIP_BYTES}`);
}

// --- index.html: strict CSP, no inline code, relative subpath-safe references ---
const indexPath = join(DIST, "index.html");
if (!existsSync(indexPath)) {
  fail("dist/index.html missing");
} else {
  const html = readFileSync(indexPath, "utf8");
  const stripped = stripHtmlComments(html);
  const cspMatches = [...stripped.matchAll(/<meta\s+http-equiv=["']Content-Security-Policy["']\s+content=["']([^"']+)["']\s*\/?>/gi)];
  if (cspMatches.length !== 1) {
    fail(`index.html must have exactly one CSP meta tag (found ${cspMatches.length})`);
  } else {
    const csp = cspMatches[0][1]
      .replace(/&#39;|&apos;/g, "'")
      .replace(/&quot;/g, '"')
      .replace(/&amp;/g, "&");
    if (csp !== EXPECTED_CSP) fail(`production CSP meta mismatch: ${csp}`);
    if (/unsafe-inline|unsafe-eval|unsafe-hashes/i.test(csp)) fail("CSP allows unsafe directives");
    if (/(^|[ ;])'unsafe-/.test(csp)) fail("CSP allows 'unsafe-*' directives");
    if (/https?:\/\//.test(csp)) fail("CSP lists a third-party origin");
    if (/(^|[ ;])ws:/.test(csp) || csp.includes("ws://")) fail("production CSP allows plaintext ws://");
    if (csp.includes("frame-ancestors")) fail("frame-ancestors is ignored in meta CSP; set it as a response header instead");
    for (const required of ["default-src 'self'", "script-src 'self'", "style-src 'self'", "connect-src 'self' wss: https:", "object-src 'none'", "base-uri 'self'", "form-action 'none'"]) {
      if (!csp.includes(required)) fail(`CSP missing required directive: ${required}`);
    }
  }
  if (/<script(?![^>]*\bsrc=)[^>]*>/i.test(stripped)) fail("index.html contains an inline or src-less <script>");
  for (const m of stripped.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)) {
    if (m[1].trim().length > 0) fail("index.html contains inline script content");
  }
  if (/<style\b/i.test(stripped)) fail("index.html contains an inline <style> element");
  if (/\son[a-z]+\s*=/i.test(stripped)) fail("index.html contains an inline event handler attribute");
  if (/\sstyle\s*=/i.test(stripped)) fail("index.html contains an inline style attribute");
  if (/javascript:/i.test(stripped)) fail("index.html contains a javascript: URL");
  for (const m of stripped.matchAll(/<(?:script|link|img|source)\b[^>]*\b(?:src|href)=["']([^"']+)["']/gi)) {
    const ref = m[1];
    if (/^(https?:)?\/\//i.test(ref) || /^[a-z]+:/i.test(ref)) {
      if (!ref.startsWith("data:")) fail(`index.html references a non-relative URL: ${ref}`);
    } else if (ref.startsWith("/")) {
      fail(`index.html uses an absolute root path (breaks subpath hosting): ${ref}`);
    }
  }
  if (!/<link\s+rel=["']manifest["']\s+href=["']\.\/manifest\.webmanifest["']/i.test(stripped)) {
    fail("index.html does not link ./manifest.webmanifest");
  }
  if (!/<link\s+rel=["']apple-touch-icon["']/i.test(stripped)) fail("index.html missing apple-touch-icon link");
}

// --- manifest + icons ---
const manifestPath = join(DIST, "manifest.webmanifest");
if (!existsSync(manifestPath)) {
  fail("dist/manifest.webmanifest missing");
} else {
  let manifest = null;
  try {
    manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
  } catch (err) {
    fail("manifest.webmanifest is not valid JSON: " + err.message);
  }
  if (manifest) {
    if (manifest.name !== "Markdown City") fail("manifest name must be Markdown City");
    if (manifest.short_name !== "Markdown City") fail("manifest short_name must be Markdown City");
    if (manifest.display !== "standalone") fail("manifest display must be standalone");
    for (const key of ["start_url", "scope", "id"]) {
      const value = manifest[key];
      if (typeof value !== "string" || /^(https?:)?\/\//i.test(value) || value.startsWith("/")) {
        fail(`manifest ${key} must be relative for subpath hosting`);
      }
    }
    const icons = Array.isArray(manifest.icons) ? manifest.icons : [];
    const has = (sizes, purpose) => icons.some((i) => i && i.sizes === sizes && (purpose ? i.purpose === purpose : true));
    if (!has("192x192")) fail("manifest missing 192x192 icon");
    if (!has("512x512")) fail("manifest missing 512x512 icon");
    if (!has("512x512", "maskable")) fail("manifest missing 512x512 maskable icon");
    for (const icon of icons) {
      if (!icon || typeof icon.src !== "string") {
        fail("manifest icon missing src");
        continue;
      }
      if (/^(https?:)?\/\//i.test(icon.src) || icon.src.startsWith("/")) fail(`manifest icon src must be relative: ${icon.src}`);
      const iconPath = join(DIST, icon.src);
      if (!existsSync(iconPath)) {
        fail(`manifest icon file missing: ${icon.src}`);
        continue;
      }
      const dims = pngSize(readFileSync(iconPath));
      if (!dims) fail(`manifest icon is not a PNG: ${icon.src}`);
      else if (icon.sizes && dims.width + "x" + dims.height !== icon.sizes) {
        fail(`manifest icon ${icon.src} actual size ${dims.width}x${dims.height} != ${icon.sizes}`);
      }
    }
  }
}
const appleIcon = join(DIST, "icons", "apple-touch-icon.png");
if (!existsSync(appleIcon)) fail("dist/icons/apple-touch-icon.png missing");
else {
  const dims = pngSize(readFileSync(appleIcon));
  if (!dims || dims.width !== 180 || dims.height !== 180) fail("apple-touch-icon.png must be 180x180");
}

// --- service worker: precache only same-origin static files, no runtime relay caching ---
const swPath = join(DIST, "sw.js");
if (!existsSync(swPath)) {
  fail("dist/sw.js missing");
} else {
  const sw = readFileSync(swPath, "utf8");
  if (!sw.includes("precacheAndRoute")) fail("service worker does not precache static assets");
  if (!sw.includes("NavigationRoute")) fail("service worker lacks navigation fallback");
  if (/runtimeCaching|backgroundSync|PushManager|push|registerRoute\(.*\)\s*;?\s*$/i.test(sw) && /runtimeCaching|backgroundSync|PushManager/.test(sw)) {
    fail("service worker contains runtime caching/background/push features");
  }
  const urls = [...sw.matchAll(/url:\s*["']([^"']+)["']/g)].map((m) => m[1]);
  if (urls.length === 0) fail("service worker precache manifest is empty");
  if (!urls.some((u) => u === "index.html" || u.endsWith("/index.html"))) fail("service worker precache missing index.html");
  for (const u of urls) {
    if (/^(https?:)?\/\//i.test(u) || u.startsWith("ws")) fail(`service worker precaches a remote URL: ${u}`);
  }
  for (const file of ["index.html", "manifest.webmanifest"]) {
    if (!urls.some((u) => u === file || u.endsWith("/" + file))) notes.push(`note: sw precache lookup did not match ${file}`);
  }
}

// --- static files content scan: no remote asset URLs, no inline eval in shipped JS ---
for (const file of files) {
  const rel = relative(DIST, file).split("\\").join("/");
  const ext = extname(file).toLowerCase();
  if (![".html", ".css", ".webmanifest", ".js"].includes(ext)) continue;
  const text = readFileSync(file, "utf8");
  if (ext === ".html" || ext === ".css" || ext === ".webmanifest") {
    if (/(url\(\s*["']?|src=(["'])|href=(["']))\s*(https?:)?\/\//i.test(text)) {
      fail(`${rel} references a remote asset URL`);
    }
  }
  if (ext === ".js") {
    if (/(^|[^.\w])eval\s*\(/.test(text)) fail(`${rel} contains eval()`);
    if (/\bnew\s+Function\s*\(/.test(text)) fail(`${rel} contains new Function()`);
    if (/sourceMappingURL=/.test(text)) fail(`${rel} contains sourceMappingURL`);
  }
}

// --- source hygiene scan (application source, not tests) ---
const bannedSource = [
  [/dangerouslySetInnerHTML/, "dangerouslySetInnerHTML"],
  [/\binnerHTML\b/, "innerHTML"],
  [/\bouterHTML\b/, "outerHTML"],
  [/insertAdjacentHTML/, "insertAdjacentHTML"],
  [/\bdocument\.write\b/, "document.write"],
  [/\beval\s*\(/, "eval()"],
  [/\bnew\s+Function\b/, "new Function"],
  [/\bconsole\.(log|info|warn|error|debug)\b/, "console logging"],
  [/https?:\/\//, "remote http(s) URL"],
];
let sourceFiles = [];
if (existsSync(SRC)) {
  sourceFiles = walk(SRC).filter((f) => /\.(ts|tsx|css)$/.test(f));
} else {
  fail("src directory not found");
}
for (const file of sourceFiles) {
  const rel = relative(WEB_ROOT, file).split("\\").join("/");
  const text = readFileSync(file, "utf8");
  for (const [re, label] of bannedSource) {
    if (re.test(text)) fail(`source violates security constraint (${label}): ${rel}`);
  }
  if (/\b(localStorage|sessionStorage)\b/.test(text) && !rel.endsWith("src/ui/theme.ts")) {
    fail(`source uses web storage outside the theme preference: ${rel}`);
  }
  if (rel.startsWith("src/ui/")) {
    if (/from\s+["']nostr-tools|from\s+["']@noble|from\s+["']@scure|\bindexedDB\b|crypto\.subtle/.test(text)) {
      fail(`UI layer must not touch crypto, IndexedDB, or identity libraries directly: ${rel}`);
    }
  }
  if (rel.startsWith("src/core/")) {
    if (/from\s+["']react|from\s+["']react-dom|\.\.\/worker|\.\.\/ui/.test(text)) {
      fail(`core layer must stay pure TypeScript without React/UI/worker imports: ${rel}`);
    }
  }
}

// --- report ---
notes.push(`dist files: ${files.length}, raw total: ${(totalBytes / 1024).toFixed(1)} KiB`);
notes.push(`JS files: ${jsFiles.length}, raw: ${(totalJsRaw / 1024).toFixed(1)} KiB, gzip: ${(totalJsGzip / 1024).toFixed(1)} KiB`);
for (const f of jsFiles.sort((a, b) => b.size - a.size)) {
  notes.push(`  ${f.rel}: ${(f.size / 1024).toFixed(1)} KiB raw / ${(f.gzip / 1024).toFixed(1)} KiB gzip`);
}

if (errors.length > 0) {
  console.error("check-dist FAILED:");
  for (const e of errors) console.error("  - " + e);
  process.exit(1);
}
console.log("check-dist OK (static build, strict CSP, no inline code, no remote assets, source hygiene)");
for (const n of notes) console.log("  " + n);
