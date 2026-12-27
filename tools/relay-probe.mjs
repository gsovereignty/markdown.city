#!/usr/bin/env node
// Probes public Nostr relays for reliability: NIP-11 info, WebSocket connect, NIP-01 REQ/EOSE fetch,
// encrypted kind-1059 publish acknowledgement (EVENT/OK), and read-back by event id.
// Uses an isolated probe identity (never the app identity) and publishes ONLY NIP-44/NIP-59 ciphertext wraps.
// Usage: node tools/relay-probe.mjs --candidates <json> --out <json> [--label round1] [--timeout 15000] [--concurrency 6]
import { readFileSync, writeFileSync } from 'node:fs';
import { createHash, randomUUID } from 'node:crypto';
import { lookup } from 'node:dns/promises';
import WebSocket from 'ws';
import { getPublicKey, nip59 } from 'nostr-tools';

const args = process.argv.slice(2);
const arg = (name, def) => { const i = args.indexOf(name); return i >= 0 && args[i + 1] ? args[i + 1] : def; };
const candPath = arg('--candidates', '/Volumes/SSD/git/markdown.city/evidence/relays/candidates.json');
const outPath = arg('--out', '');
const label = arg('--label', 'round');
const timeoutMs = parseInt(arg('--timeout', '15000'), 10);
const concurrency = parseInt(arg('--concurrency', '6'), 10);
const skipNip11 = args.includes('--no-nip11');
const userAgent = arg('--ua', '');
const candidates = JSON.parse(readFileSync(candPath, 'utf8'));

const probeSk = createHash('sha256').update('markdown-city-relay-probe-v1').digest();
const probeSkBytes = new Uint8Array(probeSk);
const probePub = getPublicKey(probeSkBytes);

function makeProbeWrap(seq) {
  const now = Date.now();
  const noteId = randomUUID();
  const op = {
    v: 1, op: 'put', id: noteId, title: 'Relay Probe ' + label + ' #' + seq,
    body: 'Encrypted relay connectivity probe.', tags: ['relay-probe'],
    created_at: now, updated_at: now, device: 'relay-probe',
    op_id: createHash('sha256').update('probe-' + label + '-' + seq + '-' + now).digest('hex').slice(0, 32),
  };
  const rumor = {
    kind: 30078, pubkey: probePub, created_at: Math.floor(now / 1000),
    tags: [['d', 'note:' + noteId], ['v', 'mc1']], content: JSON.stringify(op),
  };
  rumor.id = createHash('sha256').update(JSON.stringify([0, rumor.pubkey, rumor.created_at, rumor.kind, rumor.tags, rumor.content])).digest('hex');
  const seal = nip59.createSeal(rumor, probeSkBytes, probePub);
  const wrap = nip59.createWrap(seal, probePub);
  return wrap;
}

async function fetchNip11(url) {
  const httpUrl = url.replace(/^wss:/, 'https:').replace(/^ws:/, 'http:');
  try {
    const res = await fetch(httpUrl, { headers: { Accept: 'application/nostr+json' }, signal: AbortSignal.timeout(6000) });
    if (!res.ok) return { status: res.status };
    const j = await res.json().catch(() => null);
    if (!j) return { status: res.status, json: false };
    const lim = j.limitation || {};
    return {
      status: res.status, name: j.name || null, software: j.software || null,
      supported_nips: Array.isArray(j.supported_nips) ? j.supported_nips : null,
      limitation: {
        auth_required: lim.auth_required ?? null, payment_required: lim.payment_required ?? null,
        restricted_writes: lim.restricted_writes ?? null, max_message_length: lim.max_message_length ?? null,
        max_subscriptions: lim.max_subscriptions ?? null,
      },
    };
  } catch (e) { return { error: String(e && e.message || e) }; }
}

async function probeOne(cand, seq) {
  const wrap = makeProbeWrap(seq);
  let dns = { ip: null, error: null };
  try {
    const h = new URL(cand.url).hostname;
    const a = await lookup(h);
    dns = { ip: a.address, error: null };
  } catch (e) { dns = { ip: null, error: e.code || e.message }; }
  return new Promise((resolve) => {
    const r = {
      url: cand.url, label, started_at: new Date().toISOString(), wrap_id: wrap.id,
      dns_ip: dns.ip, dns_error: dns.error,
      connect: false, connect_ms: null, req_eose: false, eose_ms: null, fetch_events: 0,
      auth_challenge: false, notices: [], publish_accepted: false, publish_ms: null,
      publish_message: null, read_back: false, read_back_ms: null,
      read_back_filter: false, read_back_filter_ms: null,
      stage: 'connect', error: null, nip11: null,
    };
    let ws = null;
    let done = false;
    let stageTimer = null;
    const clearStage = () => { if (stageTimer) { clearTimeout(stageTimer); stageTimer = null; } };
    const finish = (err) => {
      if (done) return;
      done = true;
      clearStage();
      if (err && !r.error) r.error = err;
      try { if (ws && ws.readyState === WebSocket.OPEN) ws.close(); } catch (_) {}
      try { if (ws) ws.terminate(); } catch (_) {}
      r.finished_at = new Date().toISOString();
      resolve(r);
    };
    const t0 = Date.now();
    const overall = setTimeout(() => finish('overall timeout at stage ' + r.stage), timeoutMs);
    const startPublish = () => {
      r.stage = 'publish';
      try { ws.send(JSON.stringify(['EVENT', wrap])); } catch (e) { finish('send EVENT failed: ' + e.message); return; }
      stageTimer = setTimeout(() => finish('no OK for EVENT within ' + timeoutMs + 'ms'), timeoutMs);
    };
    const startReadBack = () => {
      r.stage = 'readback';
      const subRb = 'mc-rb-' + Math.random().toString(36).slice(2, 10);
      try { ws.send(JSON.stringify(['REQ', subRb, { ids: [wrap.id] }])); } catch (e) { finish('send readback REQ failed: ' + e.message); return; }
      stageTimer = setTimeout(() => { r.read_back = false; finish(null); }, 5000);
    };
    const startFilterReadBack = () => {
      r.stage = 'readback_filter';
      const subRb = 'mc-rbf-' + Math.random().toString(36).slice(2, 10);
      try { ws.send(JSON.stringify(['REQ', subRb, { kinds: [1059], '#p': [probePub], limit: 20 }])); } catch (e) { finish('send filter readback REQ failed: ' + e.message); return; }
      stageTimer = setTimeout(() => { r.read_back_filter = false; finish(null); }, 5000);
    };
    try {
      ws = new WebSocket(cand.url, { handshakeTimeout: 8000, maxPayload: 2 * 1024 * 1024, headers: userAgent ? { 'User-Agent': userAgent } : undefined });
    } catch (e) { finish('ws ctor: ' + e.message); return; }
    ws.on('open', () => {
      r.connect = true;
      r.connect_ms = Date.now() - t0;
      r.stage = 'req';
      const subFetch = 'mc-fetch-' + Math.random().toString(36).slice(2, 10);
      try { ws.send(JSON.stringify(['REQ', subFetch, { kinds: [1059], '#p': [probePub], limit: 5 }])); } catch (e) { finish('send REQ failed: ' + e.message); return; }
      stageTimer = setTimeout(() => { r.req_eose = false; startPublish(); }, 5000);
    });
    ws.on('unexpected-response', (req, res) => { finish('http ' + res.statusCode); });
    ws.on('message', (data) => {
      let msg;
      try { msg = JSON.parse(data.toString()); } catch (_) { return; }
      if (!Array.isArray(msg)) return;
      if (msg[0] === 'AUTH') { r.auth_challenge = true; return; }
      if (msg[0] === 'NOTICE') { if (r.notices.length < 3) r.notices.push(String(msg[1]).slice(0, 160)); return; }
      if (msg[0] === 'EVENT' && msg[2] && msg[2].id) {
        if (r.stage === 'req') {
          r.fetch_events += 1;
        } else if (r.stage === 'readback' && msg[2].id === wrap.id) {
          r.read_back = true;
          r.read_back_ms = Date.now() - t0;
        } else if (r.stage === 'readback_filter' && msg[2].id === wrap.id) {
          r.read_back_filter = true;
          r.read_back_filter_ms = Date.now() - t0;
        }
        return;
      }
      if (msg[0] === 'EOSE') {
        if (r.stage === 'req') {
          r.req_eose = true;
          r.eose_ms = Date.now() - t0;
          clearStage();
          try { ws.send(JSON.stringify(['CLOSE', msg[1]])); } catch (_) {}
          startPublish();
        } else if (r.stage === 'readback') {
          clearStage();
          if (r.read_back) startFilterReadBack(); else finish(null);
        } else if (r.stage === 'readback_filter') {
          clearStage();
          finish(null);
        }
        return;
      }
      if (msg[0] === 'OK' && msg[1] === wrap.id) {
        if (r.stage === 'publish') {
          r.publish_ms = Date.now() - t0;
          r.publish_message = String(msg[3] ?? '').slice(0, 160);
          r.publish_accepted = msg[2] === true;
          clearStage();
          if (r.publish_accepted) startReadBack(); else finish(null);
        }
        return;
      }
    });
    ws.on('error', (e) => { finish('ws error: ' + (e.message || e.code || String(e))); });
    ws.on('close', (code, reason) => { if (!done) finish('closed ' + code + (reason ? ' ' + String(reason).slice(0, 100) : '') + ' at stage ' + r.stage); });
    overall.unref?.();
  });
}

// WebSocket probes with a worker pool; NIP-11 is fetched inside each worker (skip with --no-nip11).
const tStart = Date.now();
const results = new Array(candidates.length);
let next = 0;
async function worker() {
  while (true) {
    const i = next++;
    if (i >= candidates.length) return;
    try {
      results[i] = await probeOne(candidates[i], i + 1);
    } catch (e) {
      results[i] = { url: candidates[i].url, label, error: 'probe threw: ' + (e.message || e), connect: false, publish_accepted: false, read_back: false };
    }
    if (!skipNip11) results[i].nip11 = await fetchNip11(candidates[i].url);
    results[i].candidate = candidates[i];
  }
}
await Promise.all(Array.from({ length: Math.min(concurrency, candidates.length) }, () => worker()));

const summary = results.map((r) => ({
  url: r.url, pass_connect: r.connect, pass_fetch: r.req_eose, pass_publish: r.publish_accepted, pass_readback: r.read_back && r.read_back_filter,
  pass_all: r.connect && r.req_eose && r.publish_accepted && r.read_back && r.read_back_filter,
  connect_ms: r.connect_ms, eose_ms: r.eose_ms, publish_ms: r.publish_ms, read_back_ms: r.read_back_ms,
  read_back_filter: r.read_back_filter, read_back_filter_ms: r.read_back_filter_ms,
  fetch_events: r.fetch_events, auth_challenge: r.auth_challenge, publish_message: r.publish_message,
  nip11_auth: r.nip11?.limitation?.auth_required ?? null, nip11_payment: r.nip11?.limitation?.payment_required ?? null,
  nip11_restricted: r.nip11?.limitation?.restricted_writes ?? null,
  dns_ip: r.dns_ip ?? null, dns_error: r.dns_error ?? null,
  error: r.error, nip11_error: r.nip11?.error || (r.nip11?.status && r.nip11.status !== 200 ? 'http ' + r.nip11.status : null),
}));
const passCount = summary.filter((s) => s.pass_all).length;
console.log('relay probe [' + label + ']: candidates=' + candidates.length + ' pass_all=' + passCount + ' elapsed_ms=' + (Date.now() - tStart));
console.log('pass  connect fetch pub ok  readback  conn  eose  pub  rb   relay  | detail');
for (const s of summary.sort((a, b) => Number(b.pass_all) - Number(a.pass_all) || (a.connect_ms ?? 9e9) - (b.connect_ms ?? 9e9))) {
  const f = (v) => (v === null || v === undefined ? '-' : String(v));
  const detail = s.error ? (s.dns_error ? 'DNS ' + s.dns_error + ' / ' + s.error : s.error) : (s.publish_message && !s.pass_all ? s.publish_message : (s.auth_challenge ? 'AUTH challenge' : ''));
  console.log(
    (s.pass_all ? 'PASS ' : 'fail ') + ' ' + [s.pass_connect, s.pass_fetch, s.pass_publish, s.pass_readback].map((b) => (b ? 'Y' : 'n')).join('    ') +
    '  ' + [f(s.connect_ms), f(s.eose_ms), f(s.publish_ms), f(s.read_back_ms)].map((v) => v.padStart(5)).join(' ') +
    '  ' + s.url.padEnd(42) + ' | ' + detail
  );
}
const payload = { probe_pubkey: probePub, label, user_agent: userAgent || null, started_at: new Date(tStart).toISOString(), finished_at: new Date().toISOString(), candidates: candidates.length, pass_all: passCount, results: results };
if (outPath) writeFileSync(outPath, JSON.stringify(payload, null, 1));
