#!/usr/bin/env node
// Reference verification that each selected relay stores the same encrypted wrap
// and that nostr-tools can independently verify + decrypt it.
import fs from 'node:fs';
import WebSocket from 'ws';
import { nip19, verifyEvent, nip59, getPublicKey } from 'nostr-tools';

const args = process.argv.slice(2);
const opt = (k, d) => { const i = args.indexOf(k); return i >= 0 ? args[i + 1] : d; };
const nsecFile = opt('--nsec-file');
const wrapId = opt('--wrap-id');
const noteId = opt('--note-id');
const expectedTitle = opt('--title', 'Ten Relay Redundancy Note');
const outPath = opt('--out');
const relays = opt('--relays').split(',').map(s => s.trim()).filter(Boolean);
const rawKey = process.env.MC_KEY_HEX || (nsecFile ? fs.readFileSync(nsecFile, 'utf8') : '');
const nsecMatch = rawKey.match(/nsec1[a-z0-9]+/);
const decoded = nsecMatch ? nip19.decode(nsecMatch[0]).data : null;
const skFinal = nsecMatch
  ? (decoded instanceof Uint8Array ? decoded : Uint8Array.from(Buffer.from(decoded, 'hex')))
  : Uint8Array.from(Buffer.from(rawKey.trim(), 'hex'));
const pub = getPublicKey(skFinal);

function queryRelay(url, filter, timeoutMs = 12000) {
  return new Promise((resolve) => {
    const events = [];
    let done = false;
    const ws = new WebSocket(url, { handshakeTimeout: 8000 });
    const finish = (err) => {
      if (done) return; done = true;
      try { ws.close(); } catch (_) {}
      try { ws.terminate(); } catch (_) {}
      resolve({ events, error: err || null });
    };
    const timer = setTimeout(() => finish('timeout'), timeoutMs);
    const origFinish = finish;
    const end = (err) => { clearTimeout(timer); origFinish(err); };
    ws.on('open', () => {
      const sub = 'red-' + Math.random().toString(36).slice(2, 8);
      ws.send(JSON.stringify(['REQ', sub, filter]));
    });
    ws.on('message', (data) => {
      let m; try { m = JSON.parse(data.toString()); } catch (_) { return; }
      if (!Array.isArray(m)) return;
      if (m[0] === 'EVENT' && m[2]) events.push(m[2]);
      if (m[0] === 'EOSE') { try { ws.send(JSON.stringify(['CLOSE', m[1]])); } catch (_) {} end(null); }
      if (m[0] === 'CLOSED') end('closed: ' + String(m[2] || '').slice(0, 120));
    });
    ws.on('error', (e) => end('ws error: ' + (e.message || e.code || String(e))));
    ws.on('close', () => end(null));
  });
}

const results = [];
for (const relay of relays) {
  const q = await queryRelay(relay, { kinds: [1059], '#p': [pub], limit: 100 });
  const r = {
    relay, connected: !q.error || q.events.length > 0, returned: q.events.length,
    found_wrap_id: false, event_valid: false, kind_1059: false, single_p_tag: false,
    ephemeral_wrap_pubkey: false, unwrap_ok: false, rumor_kind: null, rumor_d: null,
    trace_tag: null, op_title: null, op_id_match: Boolean(noteId && false), error: q.error,
    other_event_ids: [],
  };
  for (const ev of q.events) {
    if (ev.id !== wrapId) { r.other_event_ids.push(ev.id); continue; }
    r.found_wrap_id = true;
    r.event_valid = verifyEvent(ev);
    r.kind_1059 = ev.kind === 1059;
    r.single_p_tag = Array.isArray(ev.tags) && ev.tags.length === 1 && ev.tags[0][0] === 'p' && ev.tags[0][1] === pub;
    r.ephemeral_wrap_pubkey = ev.pubkey !== pub;
    try {
      const rumor = nip59.unwrapEvent(ev, skFinal);
      r.unwrap_ok = true;
      r.rumor_kind = rumor.kind;
      const dtag = (rumor.tags || []).find(t => t[0] === 'd');
      const vtag = (rumor.tags || []).find(t => t[0] === 'v');
      r.rumor_d = dtag ? dtag[1] : null;
      r.trace_tag = vtag ? vtag[1] : null;
      try {
        const op = JSON.parse(rumor.content);
        r.op_title = op.title || null;
        r.op_put = op.op === 'put';
        r.op_id_match = op.id === noteId;
      } catch (e) { r.op_parse_error = String(e.message || e); }
    } catch (e) { r.unwrap_error = String(e.message || e).slice(0, 140); }
  }
  r.pass = r.found_wrap_id && r.event_valid && r.kind_1059 && r.single_p_tag && r.ephemeral_wrap_pubkey && r.unwrap_ok && r.rumor_kind === 30078 && r.rumor_d === 'note:' + noteId && r.trace_tag === 'mc1' && r.op_title === expectedTitle && r.op_id_match;
  results.push(r);
}

const passed = results.filter(r => r.pass).length;
const payload = {
  verified_at: new Date().toISOString(), identity_pubkey: pub, expected_wrap_id: wrapId,
  expected_note_id: noteId, expected_title: expectedTitle,
  relays_queried: relays.length, relays_passed: passed, results,
};
console.log('reference redundancy verification: ' + passed + '/' + relays.length + ' relays hold+verify+decrypt wrap ' + wrapId);
for (const r of results) {
  console.log((r.pass ? 'PASS ' : 'FAIL ') + r.relay.padEnd(34) + ' returned=' + r.returned + ' wrap=' + r.found_wrap_id + ' sig=' + r.event_valid + ' unwrap=' + r.unwrap_ok + ' title=' + JSON.stringify(r.op_title) + ' d=' + r.rumor_d + ' v=' + r.trace_tag + ' other=' + r.other_event_ids.length + (r.error ? ' err=' + r.error : '') + (r.unwrap_error ? ' unwrap_err=' + r.unwrap_error : ''));
}
if (outPath) fs.writeFileSync(outPath, JSON.stringify(payload, null, 2));
process.exit(passed === relays.length ? 0 : 1);
