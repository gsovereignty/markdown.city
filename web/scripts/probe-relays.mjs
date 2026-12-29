#!/usr/bin/env node
// M0 feasibility probe: opens browser WebSockets from Chromium, Firefox, and WebKit
// to the default public relays and records connect/REQ/EOSE/publish/fetch/decrypt
// outcomes plus NIP-11 metadata. This is a developer/CI-optional diagnostic only;
// the web app never runs this script and has no backend component.
//
// Usage:
//   npm run probe:relays -- [--out web/M0-RELAY-PROBE.json]
//   node scripts/probe-relays.mjs --engines chromium --relays wss://relay.ditto.pub --no-publish
import { createServer } from "node:http";
import { readFileSync, writeFileSync } from "node:fs";
import { resolve, dirname } from "node:path";
import { mkdirSync } from "node:fs";
import { chromium, firefox, webkit } from "@playwright/test";
import { finalizeEvent, generateSecretKey, getPublicKey, nip44 } from "nostr-tools";

const WEB_ROOT = resolve(import.meta.dirname, "..");

function parseArgs(argv) {
  const opts = {
    engines: ["chromium", "firefox", "webkit"],
    relays: null,
    publish: true,
    out: null,
    json: false,
    timeout: 7000,
  };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--engines" && argv[i + 1]) opts.engines = argv[++i].split(",").map((s) => s.trim()).filter(Boolean);
    else if (arg === "--relay" && argv[i + 1]) (opts.relays ??= []).push(argv[++i]);
    else if (arg === "--relays" && argv[i + 1]) opts.relays = argv[++i].split(",").map((s) => s.trim()).filter(Boolean);
    else if (arg === "--out" && argv[i + 1]) opts.out = argv[++i];
    else if (arg === "--timeout" && argv[i + 1]) opts.timeout = Number(argv[++i]) || 7000;
    else if (arg === "--no-publish") opts.publish = false;
    else if (arg === "--json") opts.json = true;
    else if (arg === "--help" || arg === "-h") {
      console.log("usage: node scripts/probe-relays.mjs [--engines chromium,firefox,webkit] [--relay URL]... [--relays a,b] [--timeout ms] [--no-publish] [--out file] [--json]");
      process.exit(0);
    } else {
      console.error("Unknown argument: " + arg);
      process.exit(2);
    }
  }
  return opts;
}

function readDefaultRelays() {
  const text = readFileSync(resolve(WEB_ROOT, "src/core/types.ts"), "utf8");
  const block = /export const DEFAULT_RELAYS = \[([\s\S]*?)\]/.exec(text);
  if (!block) throw new Error("Could not parse DEFAULT_RELAYS from src/core/types.ts");
  return [...block[1].matchAll(/"([^"]+)"/g)].map((m) => m[1]);
}

function startBlankPageServer() {
  const html = "<!doctype html><html><head><meta charset=\"utf-8\"><title>relay-probe</title></head><body>probe</body></html>";
  const server = createServer((_req, res) => {
    res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
    res.end(html);
  });
  return new Promise((resolvePromise) => {
    server.listen(0, "127.0.0.1", () => {
      const port = server.address().port;
      resolvePromise({ server, url: "http://127.0.0.1:" + port + "/" });
    });
  });
}

// Runs entirely in the browser page. Returns raw protocol observations; crypto is
// verified in Node afterwards so the probe does not need app bundles on the page.
async function probeInPage({ tasks, connectTimeout, opTimeout, publish }) {
  async function probeOne(task) {
    const { relayUrl, event, recipient, subId, retrySubId, publishEvent } = task;
    const out = {
      relayUrl,
      opened: false,
      openMs: null,
      connectError: null,
      closeInfo: null,
      socketError: false,
      authSeen: false,
      authChallenge: null,
      notices: [],
      fetch: { eose: false, eventsReturned: 0, error: null, closed: null },
      publish: null,
      roundTrip: { found: false, event: null, error: null },
      elapsedMs: 0,
    };
    const startedAt = performance.now();
    const inbox = [];
    const listeners = new Set();
    const notify = () => {
      for (const fn of [...listeners]) fn();
    };
    let closing = false;
    let ws;
    try {
      ws = new WebSocket(relayUrl);
    } catch (err) {
      out.connectError = "constructor error: " + String(err);
      out.elapsedMs = Math.round(performance.now() - startedAt);
      return out;
    }
    ws.addEventListener("message", (ev) => {
      let parsed = null;
      try {
        parsed = JSON.parse(String(ev.data));
      } catch {
        parsed = ["NOTICE", "invalid-json"];
      }
      inbox.push(parsed);
      if (Array.isArray(parsed)) {
        if (parsed[0] === "NOTICE") out.notices.push(String(parsed[1] ?? "").slice(0, 300));
        if (parsed[0] === "AUTH") {
          out.authSeen = true;
          if (!out.authChallenge) out.authChallenge = String(parsed[1] ?? "").slice(0, 200);
        }
      }
      notify();
    });
    ws.addEventListener("error", () => {
      if (!closing) out.socketError = true;
      notify();
    });
    ws.addEventListener("close", (ev) => {
      out.closeInfo = { code: ev.code, reason: String(ev.reason ?? "").slice(0, 300), wasClean: ev.wasClean };
      notify();
    });

    const waitFor = (predicate, timeoutMs) =>
      new Promise((resolvePromise) => {
        const find = () => inbox.find((m) => predicate(m));
        const existing = find();
        if (existing) {
          resolvePromise(existing);
          return;
        }
        let finished = false;
        const finish = (value) => {
          if (finished) return;
          finished = true;
          clearTimeout(timer);
          listeners.delete(check);
          resolvePromise(value);
        };
        const check = () => {
          const found = find();
          if (found) finish(found);
        };
        const timer = setTimeout(() => finish(null), timeoutMs);
        listeners.add(check);
      });

    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

    const opened = await new Promise((resolvePromise) => {
      let settled = false;
      const finish = (value) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolvePromise(value);
      };
      const timer = setTimeout(() => finish({ ok: false, error: "connect timeout after " + connectTimeout + "ms" }), connectTimeout);
      ws.addEventListener("open", () => finish({ ok: true }), { once: true });
      ws.addEventListener("error", () => finish({ ok: false, error: "websocket error during connect" }), { once: true });
      ws.addEventListener(
        "close",
        (ev) => finish({ ok: false, error: "closed during connect", code: ev.code, reason: String(ev.reason ?? "") }),
        { once: true },
      );
    });
    if (!opened.ok) {
      out.connectError = opened.error;
      out.elapsedMs = Math.round(performance.now() - startedAt);
      return out;
    }
    out.opened = true;
    out.openMs = Math.round(performance.now() - startedAt);

    // Fetch phase: empty subscription for kind 1059 addressed to a random test pubkey.
    try {
      ws.send(JSON.stringify(["REQ", subId, { kinds: [1059], "#p": [recipient], limit: 1 }]));
      const eose = await waitFor(
        (m) =>
          Array.isArray(m) &&
          ((m[0] === "EOSE" && m[1] === subId) ||
            (m[0] === "CLOSED" && m[1] === subId) ||
            (m[0] === "NOTICE")),
        opTimeout,
      );
      out.fetch.eose = Array.isArray(eose) && eose[0] === "EOSE";
      if (Array.isArray(eose) && eose[0] === "CLOSED") out.fetch.closed = String(eose[2] ?? "").slice(0, 300);
      if (!eose) out.fetch.error = "no EOSE/CLOSED within " + opTimeout + "ms";
      out.fetch.eventsReturned = inbox.filter((m) => Array.isArray(m) && m[0] === "EVENT" && m[1] === subId).length;
      ws.send(JSON.stringify(["CLOSE", subId]));
    } catch (err) {
      out.fetch.error = "fetch phase error: " + String(err);
    }

    // Publish phase: publish a fresh NIP-59 kind-1059 wrap and wait for OK.
    if (publish && ws.readyState === WebSocket.OPEN) {
      try {
        ws.send(JSON.stringify(["EVENT", publishEvent]));
        const ok = await waitFor(
          (m) => Array.isArray(m) && ((m[0] === "OK" && m[1] === event.id) || m[0] === "NOTICE"),
          opTimeout,
        );
        if (!ok) {
          out.publish = { ok: false, accepted: null, message: "no OK within " + opTimeout + "ms" };
        } else if (ok[0] === "OK") {
          out.publish = { ok: true, accepted: !!ok[2], message: String(ok[3] ?? "").slice(0, 300) };
        } else {
          out.publish = { ok: false, accepted: false, message: "notice before OK: " + String(ok[1] ?? "").slice(0, 300) };
        }
        if (out.publish.ok && out.publish.accepted) {
          const queryOwn = () => {
            ws.send(JSON.stringify(["REQ", retrySubId, { ids: [event.id], kinds: [1059] }]));
          };
          queryOwn();
          await waitFor((m) => Array.isArray(m) && m[0] === "EOSE" && m[1] === retrySubId, opTimeout);
          let found = inbox.find(
            (m) => Array.isArray(m) && m[0] === "EVENT" && m[1] === retrySubId && m[2] && m[2].id === event.id,
          );
          if (!found) {
            await sleep(600);
            const retrySubId2 = retrySubId + "-r";
            ws.send(JSON.stringify(["REQ", retrySubId2, { ids: [event.id], kinds: [1059] }]));
            await waitFor((m) => Array.isArray(m) && m[0] === "EOSE" && m[1] === retrySubId2, opTimeout);
            found = inbox.find(
              (m) => Array.isArray(m) && m[0] === "EVENT" && m[1] === retrySubId2 && m[2] && m[2].id === event.id,
            );
          }
          ws.send(JSON.stringify(["CLOSE", retrySubId]));
          if (found) {
            out.roundTrip.found = true;
            out.roundTrip.event = found[2];
          } else {
            out.roundTrip.error = "published event not returned by follow-up REQ";
          }
        }
      } catch (err) {
        out.publish = { ok: false, accepted: false, message: "publish error: " + String(err) };
      }
    }

    closing = true;
    try {
      ws.close();
    } catch {
      /* ignore */
    }
    await sleep(50);
    out.elapsedMs = Math.round(performance.now() - startedAt);
    return out;
  }

  return await Promise.all(tasks.map((task) => probeOne(task)));
}

async function fetchNip11(relayUrl, timeoutMs) {
  const httpUrl = relayUrl.replace(/^wss:/i, "https:").replace(/^ws:/i, "http:");
  try {
    const resp = await fetch(httpUrl, {
      headers: { Accept: "application/nostr+json" },
      signal: AbortSignal.timeout(timeoutMs),
    });
    let info = null;
    try {
      info = await resp.json();
    } catch {
      info = null;
    }
    return {
      url: httpUrl,
      status: resp.status,
      ok: resp.ok,
      info: info
        ? {
            name: info.name ?? null,
            software: info.software ?? null,
            supported_nips: Array.isArray(info.supported_nips) ? info.supported_nips : null,
            limitation: info.limitation ?? null,
          }
        : null,
    };
  } catch (err) {
    return { url: httpUrl, ok: false, error: String(err && err.message ? err.message : err) };
  }
}

async function runEngine(engineName, browserType, relays, url, opts, wrapFactory, recipient, recipientPriv) {
  const browser = await browserType.launch();
  const results = [];
  try {
    const context = await browser.newContext();
    const page = await context.newPage();
    await page.goto(url);
    const tasks = relays.map((relayUrl, idx) => {
      const { event, plaintext } = wrapFactory();
      return {
        relayUrl,
        event,
        recipient,
        subId: "probe-" + idx + "-" + Math.random().toString(36).slice(2, 8),
        retrySubId: "probe-rt-" + idx + "-" + Math.random().toString(36).slice(2, 8),
        publishEvent: event,
        plaintext,
      };
    });
    const observations = await page.evaluate(
      probeInPage,
      {
        tasks: tasks.map((t) => ({
          relayUrl: t.relayUrl,
          event: t.event,
          publishEvent: t.publishEvent,
          recipient: t.recipient,
          subId: t.subId,
          retrySubId: t.retrySubId,
        })),
        connectTimeout: opts.timeout,
        opTimeout: Math.max(3000, opts.timeout - 1000),
        publish: opts.publish,
      },
    );
    const nip11s = await Promise.all(relays.map((r) => fetchNip11(r, opts.timeout)));
    for (let i = 0; i < tasks.length; i++) {
      const obs = observations[i];
      const task = tasks[i];
      let decryptOk = null;
      let decryptError = null;
      let returnedIdMatches = null;
      if (obs.roundTrip.found && obs.roundTrip.event) {
        try {
          returnedIdMatches = obs.roundTrip.event.id === task.event.id;
          const key = nip44.v2.utils.getConversationKey(recipientPriv, task.event.pubkey);
          const decrypted = nip44.v2.decrypt(obs.roundTrip.event.content, key);
          decryptOk = decrypted === task.plaintext;
          if (!decryptOk) decryptError = "decrypted plaintext mismatch";
        } catch (err) {
          decryptOk = false;
          decryptError = String(err && err.message ? err.message : err);
        }
      }
      results.push({
        engine: engineName,
        relay: task.relayUrl,
        connect: { ok: obs.opened, ms: obs.openMs, error: obs.connectError },
        close: obs.closeInfo,
        socketError: obs.socketError,
        authSeen: obs.authSeen,
        authChallengeSeen: !!obs.authChallenge,
        notices: obs.notices,
        fetch: obs.fetch,
        publish: obs.publish,
        roundTrip: {
          found: obs.roundTrip.found,
          returnedIdMatches,
          decryptOk,
          decryptError,
          error: obs.roundTrip.error,
        },
        nip11: nip11s[i],
        elapsedMs: obs.elapsedMs,
      });
    }
    await context.close();
  } finally {
    await browser.close();
  }
  return results;
}

function summarize(results) {
  const summary = {};
  for (const r of results) {
    const s = (summary[r.engine] ??= {
      tested: 0,
      connected: 0,
      eose: 0,
      publishAccepted: 0,
      roundTripDecrypted: 0,
      authChallenges: 0,
    });
    s.tested += 1;
    if (r.connect.ok) s.connected += 1;
    if (r.fetch.eose) s.eose += 1;
    if (r.publish && r.publish.ok && r.publish.accepted) s.publishAccepted += 1;
    if (r.roundTrip.decryptOk) s.roundTripDecrypted += 1;
    if (r.authSeen) s.authChallenges += 1;
  }
  return summary;
}

function printTable(results, summary) {
  console.log("engine    relay                                   connect  eose  publish  roundtrip  nip11  auth");
  for (const r of results) {
    const relayShort = r.relay.replace(/^wss?:\/\//, "").slice(0, 38).padEnd(39);
    const connect = r.connect.ok ? String(r.connect.ms ?? 0) + "ms" : "FAIL";
    const eose = r.fetch.eose ? "yes" : "no";
    const pub = r.publish ? (r.publish.accepted ? "yes" : "no") : "-";
    const rt = r.roundTrip.decryptOk ? "ok" : r.roundTrip.found ? "bad" : "-";
    const nip = r.nip11.ok ? String(r.nip11.status) : "ERR";
    console.log(
      r.engine.padEnd(9) +
        " " +
        relayShort +
        " " +
        connect.padEnd(8) +
        " " +
        eose.padEnd(5) +
        " " +
        pub.padEnd(8) +
        " " +
        rt.padEnd(10) +
        " " +
        nip.padEnd(6) +
        " " +
        (r.authSeen ? "yes" : "no"),
    );
  }
  console.log("");
  for (const [engine, s] of Object.entries(summary)) {
    console.log(
      engine +
        ": connected " +
        s.connected +
        "/" +
        s.tested +
        ", EOSE " +
        s.eose +
        "/" +
        s.tested +
        ", publish accepted " +
        s.publishAccepted +
        "/" +
        s.tested +
        ", roundtrip decrypt " +
        s.roundTripDecrypted +
        "/" +
        s.tested +
        (s.authChallenges ? ", auth challenges " + s.authChallenges : ""),
    );
  }
}

const opts = parseArgs(process.argv.slice(2));
const defaults = readDefaultRelays();
const relays = opts.relays && opts.relays.length > 0 ? opts.relays : defaults;
const browserTypes = { chromium, firefox, webkit };
for (const engine of opts.engines) {
  if (!browserTypes[engine]) {
    console.error("Unknown engine: " + engine + " (expected chromium, firefox, webkit)");
    process.exit(2);
  }
}

const recipientPriv = generateSecretKey();
const recipient = getPublicKey(recipientPriv);
function makeWrap() {
  const ephemeralPriv = generateSecretKey();
  const ephemeralPub = getPublicKey(ephemeralPriv);
  const plaintext = JSON.stringify({
    probe: "markdown-city-m0",
    nonce: Math.random().toString(36).slice(2),
    sentAt: new Date().toISOString(),
  });
  const key = nip44.v2.utils.getConversationKey(recipientPriv, ephemeralPub);
  const content = nip44.v2.encrypt(plaintext, key);
  const nowSec = Math.floor(Date.now() / 1000);
  const createdAt = nowSec - 60 - Math.floor(Math.random() * 600);
  const event = finalizeEvent(
    { kind: 1059, created_at: createdAt, tags: [["p", recipient]], content, pubkey: ephemeralPub },
    ephemeralPriv,
  );
  return { event: { ...event, pubkey: ephemeralPub }, plaintext };
}

const { server, url } = await startBlankPageServer();
const allResults = [];
try {
  const perEngine = await Promise.all(
    opts.engines.map((engine) =>
      runEngine(engine, browserTypes[engine], relays, url, opts, makeWrap, recipient, recipientPriv),
    ),
  );
  for (const list of perEngine) allResults.push(...list);
} finally {
  server.close();
}

const summary = summarize(allResults);
const report = {
  generatedAt: new Date().toISOString(),
  node: process.version,
  source: opts.relays && opts.relays.length > 0 ? "cli" : "src/core/types.ts DEFAULT_RELAYS",
  publishEnabled: opts.publish,
  engines: opts.engines,
  relays,
  results: allResults,
  summary,
};
if (opts.json) {
  console.log(JSON.stringify(report, null, 2));
} else {
  printTable(allResults, summary);
}
if (opts.out) {
  const outPath = resolve(process.cwd(), opts.out);
  mkdirSync(dirname(outPath), { recursive: true });
  writeFileSync(outPath, JSON.stringify(report, null, 2) + "\n");
  if (!opts.json) console.log("\nWrote " + outPath);
}
