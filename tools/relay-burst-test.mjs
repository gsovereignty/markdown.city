#!/usr/bin/env node
// Burst reliability test: publish N encrypted NIP-59 wraps back-to-back (one fresh WebSocket per event,
// mirroring the Android RelayClient publish path), then query by #p filter and count stored wraps.
import fs from 'node:fs';
import { createHash, randomUUID } from 'node:crypto';
import WebSocket from 'ws';
import { getPublicKey, nip59 } from 'nostr-tools';

const rest = process.argv.slice(2);
const outIdxArg = rest.indexOf('--out');
const outFile = outIdxArg >= 0 ? rest[outIdxArg + 1] : null;
const relays = rest.filter((a, i) => !a.startsWith('--') && i !== outIdxArg + 1);
const COUNT = 2;
const probeSk = createHash('sha256').update('markdown-city-relay-probe-v1').digest();
const sk = new Uint8Array(probeSk);
const pub = getPublicKey(sk);

function makeWrap(seq, marker) {
  const now = Date.now();
  const noteId = randomUUID();
  const op = { v: 1, op: 'put', id: noteId, title: 'Burst Probe ' + marker + ' #' + seq, body: 'Encrypted burst probe.', tags: ['burst-probe'], created_at: now, updated_at: now, device: 'relay-probe', op_id: createHash('sha256').update('burst-' + marker + '-' + seq + '-' + now + '-' + Math.random()).digest('hex').slice(0, 32) };
  const rumor = { kind: 30078, pubkey: pub, created_at: Math.floor(now / 1000), tags: [['d', 'note:' + noteId], ['v', 'mc1']], content: JSON.stringify(op) };
  rumor.id = createHash('sha256').update(JSON.stringify([0, rumor.pubkey, rumor.created_at, rumor.kind, rumor.tags, rumor.content])).digest('hex');
  const seal = nip59.createSeal(rumor, sk, pub);
  return { wrap: nip59.createWrap(seal, pub), noteId };
}

function publishOne(url, wrap, timeoutMs = 10000) {
  return new Promise((resolve) => {
    let done = false;
    const ws = new WebSocket(url, { handshakeTimeout: 8000 });
    const finish = (v) => { if (done) return; done = true; try { ws.close(); } catch (_) {} try { ws.terminate(); } catch (_) {} resolve(v); };
    const t = setTimeout(() => finish({ ok: false, msg: 'timeout' }), timeoutMs);
    ws.on('open', () => ws.send(JSON.stringify(['EVENT', wrap])));
    ws.on('message', (d) => {
      let m; try { m = JSON.parse(d.toString()); } catch (_) { return; }
      if (Array.isArray(m) && m[0] === 'OK' && m[1] === wrap.id) { clearTimeout(t); finish({ ok: m[2] === true, msg: String(m[3] || '').slice(0, 100) }); }
      if (Array.isArray(m) && (m[0] === 'NOTICE' || m[0] === 'CLOSED')) { clearTimeout(t); finish({ ok: false, msg: m[0] + ' ' + String(m[1] || '').slice(0, 100) }); }
    });
    ws.on('error', (e) => { clearTimeout(t); finish({ ok: false, msg: 'ws error: ' + (e.message || e.code) }); });
    ws.on('unexpected-response', (req, res) => { clearTimeout(t); finish({ ok: false, msg: 'http ' + res.statusCode }); });
  });
}

function queryStored(url, ids, timeoutMs = 12000) {
  return new Promise((resolve) => {
    let done = false;
    const ws = new WebSocket(url, { handshakeTimeout: 8000 });
    const found = new Map();
    const finish = (err) => {
      if (done) return; done = true;
      try { ws.close(); } catch (_) {} try { ws.terminate(); } catch (_) {}
      resolve({ found, error: err || null });
    };
    const t = setTimeout(() => finish('timeout'), timeoutMs);
    ws.on('open', () => ws.send(JSON.stringify(['REQ', 'burst-rb', { ids }])));
    ws.on('message', (d) => {
      let m; try { m = JSON.parse(d.toString()); } catch (_) { return; }
      if (!Array.isArray(m)) return;
      if (m[0] === 'EVENT' && m[2] && m[2].id) found.set(m[2].id, m[2]);
      if (m[0] === 'EOSE') { clearTimeout(t); finish(null); }
      if (m[0] === 'CLOSED') { clearTimeout(t); finish('closed ' + String(m[2] || '').slice(0, 80)); }
    });
    ws.on('error', (e) => { clearTimeout(t); finish('ws error: ' + (e.message || e.code)); });
  });
}

const marker = Date.now().toString(36);
const summary = [];
for (const url of relays) {
  const wraps = Array.from({ length: COUNT }, (_, i) => makeWrap(i + 1, marker));
  const pubs = [];
  for (const w of wraps) {
    pubs.push(await publishOne(url, w.wrap));
    await new Promise(r => setTimeout(r, 150)); // small gap like UI create->save
  }
  const accepted = pubs.filter(p => p.ok).length;
  let stored = 0, err = null, missing = [];
  // Poll up to 3 times over ~6s for eventual consistency
  for (let attempt = 0; attempt < 3; attempt++) {
    const q = await queryStored(url, wraps.map(w => w.wrap.id));
    err = q.error;
    stored = 0; missing = [];
    for (const w of wraps) {
      const ev = q.found.get(w.wrap.id);
      if (ev) {
        try {
          const rumor = nip59.unwrapEvent(ev, sk);
          const op = JSON.parse(rumor.content);
          if (op.title === 'Burst Probe ' + marker + ' #' + (wraps.indexOf(w) + 1)) stored++;
          else missing.push('title-mismatch:' + op.title);
        } catch (e) { missing.push('unwrap:' + e.message); }
      } else missing.push(w.wrap.id.slice(0, 10));
    }
    if (stored === COUNT) break;
    await new Promise(r => setTimeout(r, 3000));
  }
  const pass = accepted === COUNT && stored === COUNT;
  summary.push({ url, pass, accepted, stored, missing, errors: pubs.map(p => p.msg), query_error: err });
  console.log((pass ? 'PASS ' : 'FAIL ') + url.padEnd(34) + ' accepted=' + accepted + '/' + COUNT + ' stored=' + stored + '/' + COUNT + (missing.length ? ' missing=' + missing.join(',') : '') + (pubs.some(p => !p.ok) ? ' msgs=' + JSON.stringify(pubs.map(p => p.msg)) : '') + (err ? ' qerr=' + err : ''));
}
const passed = summary.filter(s => s.pass).length;
console.log('burst test: ' + passed + '/' + relays.length + ' relays stored both wraps');
if (outFile) fs.writeFileSync(outFile, JSON.stringify({ tested_at: new Date().toISOString(), marker, count: COUNT, relays: relays.length, passed, summary }, null, 2));
process.exit(passed === relays.length ? 0 : 1);
