#!/usr/bin/env node
// Persistence check: ask each relay which of its earlier probe-round wrap ids it still stores and serves.
import fs from 'node:fs';
import WebSocket from 'ws';

const dir = process.argv[2] || '../evidence/relays';
const rounds = ['round2', 'round3', 'round4', 'round5-okhttp-ua'];
const scopeFile = process.argv[3] || 'candidates-28.json';
const scope = new Set(JSON.parse(fs.readFileSync(dir + '/' + scopeFile, 'utf8')).map(c => c.url));
const byRelay = new Map();
for (const l of rounds) {
  const d = JSON.parse(fs.readFileSync(dir + '/' + l + '.json', 'utf8'));
  for (const r of d.results) {
    if (!r.wrap_id || !scope.has(r.url)) continue;
    if (!byRelay.has(r.url)) byRelay.set(r.url, []);
    byRelay.get(r.url).push({ round: l, id: r.wrap_id });
  }
}
function queryIds(url, ids, timeoutMs = 12000) {
  return new Promise((resolve) => {
    let done = false;
    const ws = new WebSocket(url, { handshakeTimeout: 8000 });
    const found = new Set();
    const end = (err) => { if (done) return; done = true; try { ws.close(); } catch (_) {} try { ws.terminate(); } catch (_) {} resolve({ found, err: err || null }); };
    const t = setTimeout(() => end('timeout'), timeoutMs);
    ws.on('open', () => ws.send(JSON.stringify(['REQ', 'persist', { ids }])));
    ws.on('message', (d) => {
      let m; try { m = JSON.parse(d.toString()); } catch (_) { return; }
      if (!Array.isArray(m)) return;
      if (m[0] === 'EVENT' && m[2] && m[2].id) found.add(m[2].id);
      if (m[0] === 'EOSE') { clearTimeout(t); end(null); }
      if (m[0] === 'CLOSED') { clearTimeout(t); end('closed ' + String(m[2] || '').slice(0, 80)); }
    });
    ws.on('error', (e) => { clearTimeout(t); end('ws error: ' + (e.message || e.code)); });
  });
}
const summary = [];
for (const [url, items] of byRelay) {
  const ids = [...new Set(items.map(i => i.id))];
  const q = await queryIds(url, ids);
  const found = ids.filter(id => q.found.has(id)).length;
  const missingRounds = items.filter(i => !q.found.has(i.id)).map(i => i.round);
  const pass = found === ids.length;
  summary.push({ url, expected: ids.length, found, missing_rounds: missingRounds, error: q.err });
  console.log((pass ? 'PASS ' : 'FAIL ') + url.padEnd(34) + ' persisted=' + found + '/' + ids.length + (missingRounds.length ? ' missing=' + missingRounds.join(',') : '') + (q.err ? ' err=' + q.err : ''));
}
const passed = summary.filter(s => s.found === s.expected).length;
console.log('persistence check: ' + passed + '/' + byRelay.size + ' relays still serve all earlier probe wraps');
const outIdx = process.argv.indexOf('--out');
if (outIdx > 0) fs.writeFileSync(process.argv[outIdx + 1], JSON.stringify({ checked_at: new Date().toISOString(), rounds, relays: byRelay.size, passed, summary }, null, 2));
process.exit(passed === byRelay.size ? 0 : 1);
