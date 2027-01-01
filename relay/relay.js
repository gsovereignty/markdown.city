#!/usr/bin/env node
// Minimal NIP-01 relay for deterministic end-to-end tests and raw traffic capture.
// Usage: node relay/relay.js [--port 7777] [--capture /path/events.jsonl]
// Stores events in memory, validates id + schnorr signature (via nostr-tools), supports
// EVENT/REQ/EOSE/CLOSE/OK and filters on kinds, authors, ids, #<tag>, since, until, limit.
// Accepts the event kinds clients publish: kind-0 profiles, kind-1059 NIP-59 wraps,
// kind-10002 NIP-65 relay lists, kind-30023 NIP-23 public documents, and kind-5 NIP-09 deletion requests.
import { createRequire } from 'node:module';
import { WebSocketServer } from 'ws';
import { appendFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { dirname } from 'node:path';

const require = createRequire(import.meta.url);
const nt = require('nostr-tools');

const args = process.argv.slice(2);
function argOf(name, def) {
  const i = args.indexOf(name);
  return i >= 0 && args[i + 1] ? args[i + 1] : def;
}
const port = parseInt(argOf('--port', '7777'), 10);
const eoseDelayMs = parseInt(argOf('--eose-delay-ms', '0'), 10);
const capturePath = argOf('--capture', '/Volumes/SSD/git/markdown.city/relay/capture/relay-events.jsonl');
mkdirSync(dirname(capturePath), { recursive: true });
writeFileSync(capturePath, '');

const events = new Map(); // id -> event
const startedAt = new Date().toISOString();
console.log(JSON.stringify({ relay: 'markdown-city-local', port, capture: capturePath, startedAt }));

function capture(record) {
  appendFileSync(capturePath, JSON.stringify(record) + '\n');
}

function matches(filter, ev) {
  if (filter.ids && !filter.ids.includes(ev.id)) return false;
  if (filter.authors && !filter.authors.includes(ev.pubkey)) return false;
  if (filter.kinds && !filter.kinds.includes(ev.kind)) return false;
  if (filter.since !== undefined && ev.created_at < filter.since) return false;
  if (filter.until !== undefined && ev.created_at > filter.until) return false;
  for (const [key, vals] of Object.entries(filter)) {
    if (key.startsWith('#') && Array.isArray(vals)) {
      const tagName = key.slice(1);
      const has = ev.tags.some((t) => t[0] === tagName && vals.includes(t[1]));
      if (!has) return false;
    }
  }
  return true;
}

const wss = new WebSocketServer({ port });
let connectionCount = 0;

wss.on('connection', (ws) => {
  connectionCount += 1;
  const connId = connectionCount;
  ws.on('message', (data) => {
    const raw = data.toString();
    const receivedAt = new Date().toISOString();
    capture({ dir: 'in', conn: connId, ts: receivedAt, raw });
    let msg;
    try { msg = JSON.parse(raw); } catch { ws.send(JSON.stringify(['NOTICE', 'invalid: bad json'])); return; }
    if (!Array.isArray(msg)) { ws.send(JSON.stringify(['NOTICE', 'invalid: not an array'])); return; }
    const type = msg[0];
    if (type === 'EVENT') {
      const ev = msg[1];
      try {
        const acceptedKinds = [0, 1059, 10002, 10063, 30023, 31989, 31990, 5];
        if (!ev || !acceptedKinds.includes(ev.kind) || typeof ev.id !== 'string' || typeof ev.sig !== 'string') {
          ws.send(JSON.stringify(['OK', ev && ev.id, false, 'invalid: bad event']));
          return;
        }
        if (!nt.verifyEvent(ev)) {
          ws.send(JSON.stringify(['OK', ev.id, false, 'invalid: bad signature']));
          return;
        }
        if (events.has(ev.id)) {
          ws.send(JSON.stringify(['OK', ev.id, true, 'duplicate: already have this event']));
          return;
        }
        events.set(ev.id, ev);
        capture({ dir: 'stored', conn: connId, ts: receivedAt, event: ev });
        ws.send(JSON.stringify(['OK', ev.id, true, '']));
        // deliver live to other subscribers
        for (const client of wss.clients) {
          if (client !== ws && client.readyState === 1) {
            for (const [subId, filters] of client.subs || []) {
              if (filters.some((f) => matches(f, ev))) {
                client.send(JSON.stringify(['EVENT', subId, ev]));
              }
            }
          }
        }
      } catch (e) {
        ws.send(JSON.stringify(['OK', ev && ev.id, false, 'error: ' + e.message]));
      }
    } else if (type === 'REQ') {
      const subId = msg[1];
      const filters = msg.slice(2);
      ws.subs = ws.subs || new Map();
      ws.subs.set(subId, filters);
      let matched = [];
      for (const ev of events.values()) {
        if (filters.some((f) => matches(f, ev))) matched.push(ev);
      }
      matched.sort((a, b) => b.created_at - a.created_at);
      const limitFilter = filters.find((f) => typeof f.limit === 'number');
      if (limitFilter) matched = matched.slice(0, limitFilter.limit);
      for (const ev of matched) ws.send(JSON.stringify(['EVENT', subId, ev]));
      const sendEose = () => {
        if (ws.readyState === 1) ws.send(JSON.stringify(['EOSE', subId]));
      };
      if (eoseDelayMs > 0) setTimeout(sendEose, eoseDelayMs);
      else sendEose();
      capture({ dir: 'req', conn: connId, ts: receivedAt, subId, filters, returned: matched.length });
    } else if (type === 'CLOSE') {
      if (ws.subs) ws.subs.delete(msg[1]);
      capture({ dir: 'close', conn: connId, ts: receivedAt, subId: msg[1] });
    } else {
      ws.send(JSON.stringify(['NOTICE', 'unsupported: ' + type]));
    }
  });
});

wss.on('listening', () => console.log('relay listening on ws://127.0.0.1:' + port));
