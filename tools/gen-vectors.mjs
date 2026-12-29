// Generates shared/vectors/vectors.json using the reference implementation (nostr-tools 2.27.0).
// Run: ln -s /Volumes/SSD/tools/nostr-ref/node_modules tools/node_modules && node tools/gen-vectors.mjs
import { createHash } from 'node:crypto';
import { writeFileSync } from 'node:fs';
import * as nt from 'nostr-tools';
import { schnorr } from '@noble/curves/secp256k1.js';
import { chacha20 } from '@noble/ciphers/chacha.js';
import { extract as hkdfExtract, expand as hkdfExpand } from '@noble/hashes/hkdf.js';
import { sha256 } from '@noble/hashes/sha2.js';
import { utf8ToBytes, bytesToHex, hexToBytes } from '@noble/hashes/utils.js';

const { nip44, nip19 } = nt;
const enc = new TextEncoder();
const dec = new TextDecoder();
const sha = (s) => createHash('sha256').update(s).digest();
const shaHex = (s) => createHash('sha256').update(s).digest('hex');
const sha512Hex = (s) => createHash('sha512').update(s).digest('hex');

// Deterministic fixed keys
const privA = shaHex('markdown-city-vector-identity');
const privB = shaHex('markdown-city-vector-peer');
const privSeal = shaHex('markdown-city-vector-seal-key');
const privWrap = shaHex('markdown-city-vector-wrap-key');
const pubA = nt.getPublicKey(hexToBytes(privA));
const pubB = nt.getPublicKey(hexToBytes(privB));
const pubSeal = nt.getPublicKey(hexToBytes(privSeal));
const pubWrap = nt.getPublicKey(hexToBytes(privWrap));

const convKey = (priv, pub) => bytesToHex(nip44.v2.utils.getConversationKey(hexToBytes(priv), pub));

// --- message key derivation reference
function messageKeys(ckHex, nonceHex) {
  const keys = hkdfExpand(sha256, hexToBytes(ckHex), hexToBytes(nonceHex), 76);
  return {
    chacha_key: bytesToHex(keys.subarray(0, 32)),
    chacha_nonce: bytesToHex(keys.subarray(32, 44)),
    hmac_key: bytesToHex(keys.subarray(44, 76)),
  };
}

const vectors = {
  meta: {
    spec: 'docs/SYNC_SPEC.md',
    wire_version: 'mc1',
    generator: 'tools/gen-vectors.mjs',
    nostr_tools_version: '2.27.0',
    description: 'Deterministic cross-platform test vectors. Both Kotlin and Swift test suites must consume this file unmodified.',
  },
  keys: [],
  nip44: { conversation_key: [], message_keys: [], padding: [], encrypt: [], chacha20: [] },
  event_id: [],
  schnorr: [],
  op_order: [],
  wrap_reference: null,
  mc2: {
    spec: 'docs/MC2_SIDECAR_SPEC.md',
    wire_version: 'mc2',
    content_hash: [],
    sidecar_reference: null,
    merge_order: [],
    validation: [],
  },
};

for (const [name, priv] of [['alice', privA], ['bob', privB], ['seal', privSeal], ['wrap', privWrap]]) {
  vectors.keys.push({
    name,
    priv_hex: priv,
    pub_hex: nt.getPublicKey(hexToBytes(priv)),
    nsec: nip19.nsecEncode(hexToBytes(priv)),
    npub: nip19.npubEncode(nt.getPublicKey(hexToBytes(priv))),
  });
}

// --- NIP-44 conversation keys (both directions must agree)
vectors.nip44.conversation_key.push(
  { priv_a: privA, pub_b: pubB, conversation_key: convKey(privA, pubB) },
  { priv_a: privB, pub_b: pubA, conversation_key: convKey(privB, pubA) },
  { priv_a: privA, pub_b: pubA, conversation_key: convKey(privA, pubA) },
);

// --- NIP-44 message keys
[0, 1, 2].forEach((i) => {
  const nonce = shaHex('markdown-city-vector-nonce-' + i);
  const ck = convKey(privA, pubB);
  vectors.nip44.message_keys.push({ conversation_key: ck, nonce, ...messageKeys(ck, nonce) });
});

// --- padding table
for (const len of [1, 2, 31, 32, 33, 63, 64, 65, 96, 97, 100, 127, 128, 129, 200, 255, 256, 257, 384, 385, 512, 513, 1000, 1024, 1025, 4096, 65535, 65536, 65537, 70000, 100000]) {
  vectors.nip44.padding.push({ len, padded: nip44.v2.utils.calcPaddedLen(len) });
}

// --- ChaCha20 raw keystream (RFC 8439 section 2.4.2 test vector + our fixed keys)
{
  const key = hexToBytes('000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f');
  const nonce = hexToBytes('000000000000004a00000000');
  const stream = chacha20(key, nonce, new Uint8Array(64));
  vectors.nip44.chacha20.push({ key_hex: bytesToHex(key), nonce_hex: bytesToHex(nonce), keystream_hex: bytesToHex(stream) });
  const stream2 = chacha20(key, nonce, new Uint8Array(300));
  vectors.nip44.chacha20.push({ key_hex: bytesToHex(key), nonce_hex: bytesToHex(nonce), keystream_hex: bytesToHex(stream2) });
}

// --- NIP-44 encrypt/decrypt vectors with fixed nonces
const plaintexts = [
  'a',
  '0123456789abcdef0123456789abcdef', // 32 bytes
  '0123456789abcdef0123456789abcdefX', // 33 bytes
  'hello nostr',
  '# Título 🚀\n\n- item one\n- **bold** and \u0060code\u0060\n',
  'x'.repeat(255),
  'y'.repeat(256),
  'z'.repeat(1000),
  'w'.repeat(65535),
  'q'.repeat(65536),
  'r'.repeat(70000),
];
plaintexts.forEach((pt, i) => {
  const ck = bytesToHex(nip44.v2.utils.getConversationKey(hexToBytes(privA), pubB));
  const nonce = shaHex('markdown-city-vector-enc-' + i);
  const payload = nip44.v2.encrypt(pt, hexToBytes(ck), hexToBytes(nonce));
  const ckSelf = bytesToHex(nip44.v2.utils.getConversationKey(hexToBytes(privA), pubA));
  const nonceSelf = shaHex('markdown-city-vector-enc-self-' + i);
  const payloadSelf = nip44.v2.encrypt(pt, hexToBytes(ckSelf), hexToBytes(nonceSelf));
  vectors.nip44.encrypt.push({ plaintext: pt, conversation_key: ck, nonce, payload });
  if (i < 5) vectors.nip44.encrypt.push({ plaintext: pt, conversation_key: ckSelf, nonce: nonceSelf, payload: payloadSelf, self: true });
});

// --- event id vectors
function eventHash(ev) { return nt.getEventHash(ev); }
const evSamples = [
  { pubkey: pubA, created_at: 1766700000, kind: 30078, tags: [['d', 'note:0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10'], ['v', 'mc1']], content: '{"v":1,"op":"delete","id":"0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10","deleted_at":1766700200000,"device":"dev-a","op_id":"11223344556677889900aabbccddeeff"}' },
  { pubkey: pubWrap, created_at: 1766700000, kind: 1059, tags: [['p', pubA]], content: 'quoted "string" with \\ backslash and \n newline and ünïcode' },
];
for (const ev of evSamples) {
  vectors.event_id.push({ ...ev, id: eventHash(ev) });
}

// --- Schnorr BIP-340 vectors with aux = 32 zero bytes
{
  const msg = sha('markdown-city-vector-schnorr-msg');
  const aux = new Uint8Array(32);
  const sig = schnorr.sign(msg, hexToBytes(privA), aux);
  vectors.schnorr.push({ priv_hex: privA, pub_hex: pubA, msg_hex: bytesToHex(msg), aux_hex: bytesToHex(aux), sig_hex: bytesToHex(sig), msg: 'sha256("markdown-city-vector-schnorr-msg")' });
  // Also sign an event id
  const ev = evSamples[1];
  const idBytes = hexToBytes(eventHash(ev));
  const sig2 = schnorr.sign(idBytes, hexToBytes(privWrap), aux);
  vectors.schnorr.push({ priv_hex: privWrap, pub_hex: pubWrap, msg_hex: bytesToHex(idBytes), aux_hex: bytesToHex(aux), sig_hex: bytesToHex(sig2), msg: 'event_id of event_id vector 1' });
}

// --- op order vectors (mirrors SYNC_SPEC section 5)
function cmpOp(a, b) {
  const tsA = a.op === 'put' ? a.updated_at : a.deleted_at;
  const tsB = b.op === 'put' ? b.updated_at : b.deleted_at;
  const rankA = a.op === 'put' ? 0 : 1;
  const rankB = b.op === 'put' ? 0 : 1;
  if (tsA !== tsB) return tsA < tsB ? -1 : 1;
  if (rankA !== rankB) return rankA < rankB ? -1 : 1;
  if (a.device !== b.device) return a.device < b.device ? -1 : 1;
  if (a.op_id !== b.op_id) return a.op_id < b.op_id ? -1 : 1;
  return 0;
}
const base = { v: 1, op: 'put', id: '0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10', title: 'T', body: 'B', tags: ['t'], created_at: 1000, updated_at: 2000, device: 'device-a', op_id: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' };
const baseDel = { v: 1, op: 'delete', id: base.id, deleted_at: 2000, device: 'device-a', op_id: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb' };
const pairs = [
  ['later put wins over earlier put', { ...base, updated_at: 3000, op_id: '11111111111111111111111111111111' }, { ...base, updated_at: 2000 }],
  ['delete at same ms beats put', { ...base, updated_at: 2000, op_id: 'ffffffffffffffffffffffffffffffff' }, { ...baseDel, deleted_at: 2000 }],
  ['newer put beats older delete', { ...base, updated_at: 2001 }, { ...baseDel, deleted_at: 2000 }],
  ['newer delete beats older put', { ...base, updated_at: 2000 }, { ...baseDel, deleted_at: 2001 }],
  ['same ts, same rank, larger device wins', { ...base, updated_at: 5000, device: 'device-b' }, { ...base, updated_at: 5000, device: 'device-a' }],
  ['same ts/device, larger op_id wins', { ...base, updated_at: 5000, device: 'device-a', op_id: 'ffffffffffffffffffffffffffffffff' }, { ...base, updated_at: 5000, device: 'device-a', op_id: '00000000000000000000000000000001' }],
  ['newer update wins even with smaller device', { ...base, updated_at: 5001, device: 'a' }, { ...base, updated_at: 5000, device: 'z' }],
];
for (const [name, a, b] of pairs) {
  const w = cmpOp(a, b) >= 0 ? 'A' : 'B';
  vectors.op_order.push({ name, a, b, winner: w });
}

// --- complete reference wrap (fixed timestamps, keys, nonces, per spec sections 3-4)
function canonicalEvent(ev) {
  return JSON.stringify([0, ev.pubkey, ev.created_at, ev.kind, ev.tags, ev.content]);
}
function signEvent(ev, priv) {
  const id = shaHex(canonicalEvent(ev));
  const sig = bytesToHex(schnorr.sign(hexToBytes(id), hexToBytes(priv), new Uint8Array(32)));
  return { ...ev, id, sig };
}
const refOp = {
  v: 1, op: 'put', id: '0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10',
  title: 'Reference Note', body: '# Hello\n\nThis is a **reference** note with ünïcode 🚀.',
  tags: ['ref', 'test'], created_at: 1766700000000, updated_at: 1766700100000,
  device: '11111111-2222-4333-8444-555555555555', op_id: '00112233445566778899aabbccddeeff',
};
const refOpJson = JSON.stringify(refOp);
const rumor = {
  kind: 30078,
  pubkey: pubA,
  created_at: Math.floor(refOp.updated_at / 1000),
  tags: [['d', 'note:' + refOp.id], ['v', 'mc1']],
  content: refOpJson,
};
rumor.id = shaHex(canonicalEvent(rumor));
const sealNonce = 'a'.repeat(64);
const wrapNonce = 'b'.repeat(64);
// NIP-59: the seal pubkey MUST equal the sender/rumor pubkey and the seal is signed by it.
const sealTmp = {
  kind: 13, pubkey: pubA, created_at: 1766700000 - 12345, tags: [],
  content: nip44.v2.encrypt(JSON.stringify(rumor), nip44.v2.utils.getConversationKey(hexToBytes(privA), pubA), hexToBytes(sealNonce)),
};
const seal = signEvent(sealTmp, privA);
const wrapTmp = {
  kind: 1059, pubkey: pubWrap, created_at: 1766700000 - 54321, tags: [['p', pubA]],
  content: nip44.v2.encrypt(JSON.stringify(seal), nip44.v2.utils.getConversationKey(hexToBytes(privWrap), pubA), hexToBytes(wrapNonce)),
};
const wrap = signEvent(wrapTmp, privWrap);
vectors.wrap_reference = {
  identity_priv_hex: privA,
  identity_pub_hex: pubA,
  op: refOp,
  rumor,
  seal_nonce_hex: sealNonce,
  seal,
  wrap_priv_hex: privWrap,
  wrap_nonce_hex: wrapNonce,
  wrap,
};

// sanity: reference wrap decrypts with nostr-tools
{
  const ckW = nip44.v2.utils.getConversationKey(hexToBytes(privA), wrap.pubkey);
  const s = JSON.parse(nip44.v2.decrypt(wrap.content, ckW));
  if (s.id !== seal.id) throw new Error('seal mismatch');
  const ckS = nip44.v2.utils.getConversationKey(hexToBytes(privA), seal.pubkey);
  const r = JSON.parse(nip44.v2.decrypt(seal.content, ckS));
  if (r.id !== rumor.id) throw new Error('rumor mismatch');
  if (!nt.verifyEvent(wrap)) throw new Error('wrap verify failed');
  if (!nt.verifyEvent(seal)) throw new Error('seal verify failed');
  if (seal.pubkey !== pubA) throw new Error('seal pubkey must equal identity pubkey');
  const unwrapped = nt.nip59.unwrapEvent(wrap, hexToBytes(privA));
  if (unwrapped.id !== rumor.id) throw new Error('nip59.unwrapEvent mismatch');
}


// --- mc2 sidecar vectors (docs/MC2_SIDECAR_SPEC.md)
const contentHashOf = (title, body, tags) => shaHex(JSON.stringify([title, body, tags]));
{
  const hashCases = [
    ['Groceries', '# List\n\n- milk', ['todo']],
    ['Título 🚀', '# Hello\n\nLine "quoted" \\ slash\ttab', ['ref', 'ünïcode']],
    ['Untitled', '', []],
    ['Line\nBreak', 'body\nwith\nnewlines', ['a', 'b', 'a']],
  ];
  for (const [title, body, tags] of hashCases) {
    vectors.mc2.content_hash.push([[title, body, tags], contentHashOf(title, body, tags)]);
  }

  const refSidecar = {
    v: 2, op: 'meta', id: refOp.id,
    content_hash: contentHashOf(refOp.title, refOp.body, refOp.tags),
    summary: 'Reference summary with ünïcode 🚀 and "quotes".',
    keywords: ['ref', 'summary', 'test'],
    model: 'test-model#1',
    generated_at: 1766700300000,
    device: '11111111-2222-4333-8444-555555555555',
    op_id: '11223344556677889900aabbccddeeff',
  };
  const refSidecarJson = JSON.stringify(refSidecar);
  const sidecarRumor = {
    kind: 30078,
    pubkey: pubA,
    created_at: Math.floor(refSidecar.generated_at / 1000),
    tags: [['d', 'meta:' + refSidecar.id], ['v', 'mc2']],
    content: refSidecarJson,
  };
  sidecarRumor.id = shaHex(canonicalEvent(sidecarRumor));
  const sealNonce2 = 'c'.repeat(64);
  const wrapNonce2 = 'd'.repeat(64);
  const seal2Tmp = {
    kind: 13, pubkey: pubA, created_at: 1766700300 - 12345, tags: [],
    content: nip44.v2.encrypt(JSON.stringify(sidecarRumor), nip44.v2.utils.getConversationKey(hexToBytes(privA), pubA), hexToBytes(sealNonce2)),
  };
  const seal2 = signEvent(seal2Tmp, privA);
  const wrap2Tmp = {
    kind: 1059, pubkey: pubWrap, created_at: 1766700300 - 54321, tags: [['p', pubA]],
    content: nip44.v2.encrypt(JSON.stringify(seal2), nip44.v2.utils.getConversationKey(hexToBytes(privWrap), pubA), hexToBytes(wrapNonce2)),
  };
  const wrap2 = signEvent(wrap2Tmp, privWrap);
  vectors.mc2.sidecar_reference = {
    identity_priv_hex: privA,
    identity_pub_hex: pubA,
    sidecar: refSidecar,
    rumor: sidecarRumor,
    seal_nonce_hex: sealNonce2,
    seal: seal2,
    wrap_priv_hex: privWrap,
    wrap_nonce_hex: wrapNonce2,
    wrap: wrap2,
  };

  // sanity: reference sidecar wrap decrypts and verifies with nostr-tools
  {
    const ckW = nip44.v2.utils.getConversationKey(hexToBytes(privA), wrap2.pubkey);
    const s = JSON.parse(nip44.v2.decrypt(wrap2.content, ckW));
    if (s.id !== seal2.id) throw new Error('mc2 seal mismatch');
    const ckS = nip44.v2.utils.getConversationKey(hexToBytes(privA), seal2.pubkey);
    const r = JSON.parse(nip44.v2.decrypt(seal2.content, ckS));
    if (r.id !== sidecarRumor.id) throw new Error('mc2 rumor mismatch');
    if (JSON.parse(r.content).summary !== refSidecar.summary) throw new Error('mc2 sidecar mismatch');
    if (!nt.verifyEvent(wrap2)) throw new Error('mc2 wrap verify failed');
    if (!nt.verifyEvent(seal2)) throw new Error('mc2 seal verify failed');
    if (seal2.pubkey !== pubA) throw new Error('mc2 seal pubkey must equal identity pubkey');
    const unwrapped = nt.nip59.unwrapEvent(wrap2, hexToBytes(privA));
    if (unwrapped.id !== sidecarRumor.id) throw new Error('mc2 nip59.unwrapEvent mismatch');
  }

  const keys = [
    ['later generated_at wins', { generated_at: 2000, device: 'device-a', op_id: '00000000000000000000000000000001' }, { generated_at: 1000, device: 'device-z', op_id: 'ffffffffffffffffffffffffffffffff' }, 'A'],
    ['generated_at tie broken by larger device', { generated_at: 5000, device: 'device-b', op_id: '00000000000000000000000000000001' }, { generated_at: 5000, device: 'device-a', op_id: 'ffffffffffffffffffffffffffffffff' }, 'A'],
    ['generated_at/device tie broken by larger op_id', { generated_at: 5000, device: 'device-a', op_id: 'ffffffffffffffffffffffffffffffff' }, { generated_at: 5000, device: 'device-a', op_id: '00000000000000000000000000000001' }, 'A'],
    ['newer generated_at wins even with smaller device', { generated_at: 5001, device: 'a', op_id: '00000000000000000000000000000001' }, { generated_at: 5000, device: 'z', op_id: 'ffffffffffffffffffffffffffffffff' }, 'A'],
    ['older generated_at loses', { generated_at: 4999, device: 'z', op_id: 'ffffffffffffffffffffffffffffffff' }, { generated_at: 5000, device: 'a', op_id: '00000000000000000000000000000001' }, 'B'],
  ];
  for (const [name, a, b, winner] of keys) {
    vectors.mc2.merge_order.push({ name, a, b, winner });
  }

  const baseSidecar = () => ({
    v: 2, op: 'meta', id: '0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10',
    content_hash: '577a22766f0c1131556afa6fe4645b6f21675aebe36692c26d0dfebb3d7bd32d',
    summary: 'A short summary.',
    keywords: ['alpha', 'beta'],
    model: 'test-model#1',
    generated_at: 1766700300000,
    device: '11111111-2222-4333-8444-555555555555',
    op_id: 'aabbccddeeff00112233445566778899',
  });
  const withoutKey = (k) => { const o = baseSidecar(); delete o[k]; return o; };
  const validationCases = [
    ['valid full', baseSidecar(), true],
    ['valid empty keywords', { ...baseSidecar(), keywords: [] }, true],
    ['valid newline and tab in summary', { ...baseSidecar(), summary: 'line1\nline2\ttab' }, true],
    ['wrong v', { ...baseSidecar(), v: 3 }, false],
    ['wrong op', { ...baseSidecar(), op: 'put' }, false],
    ['bad id uppercase', { ...baseSidecar(), id: '0B6F0C0E-7A1E-4F1A-9A57-0E7A9F1E2B10' }, false],
    ['bad content_hash short', { ...baseSidecar(), content_hash: 'abcd' }, false],
    ['bad content_hash uppercase', { ...baseSidecar(), content_hash: 'A'.repeat(64) }, false],
    ['extra field', { ...baseSidecar(), extra: 'x' }, false],
    ['missing summary', withoutKey('summary'), false],
    ['missing keywords', withoutKey('keywords'), false],
    ['empty summary', { ...baseSidecar(), summary: '' }, false],
    ['summary over 1024 bytes', { ...baseSidecar(), summary: 'a'.repeat(1025) }, false],
    ['summary control char', { ...baseSidecar(), summary: 'bad\u0001char' }, false],
    ['keyword over 48 bytes', { ...baseSidecar(), keywords: ['k'.repeat(49)] }, false],
    ['too many keywords', { ...baseSidecar(), keywords: Array.from({ length: 13 }, (_, i) => 'k' + i) }, false],
    ['duplicate keywords', { ...baseSidecar(), keywords: ['same', 'same'] }, false],
    ['keyword leading space', { ...baseSidecar(), keywords: [' alpha'] }, false],
    ['keyword trailing space', { ...baseSidecar(), keywords: ['alpha '] }, false],
    ['keyword control char', { ...baseSidecar(), keywords: ['bad\u0001'] }, false],
    ['model empty', { ...baseSidecar(), model: '' }, false],
    ['model over 128 bytes', { ...baseSidecar(), model: 'm'.repeat(129) }, false],
    ['model control char', { ...baseSidecar(), model: 'm\u0001' }, false],
    ['generated_at zero', { ...baseSidecar(), generated_at: 0 }, false],
    ['generated_at negative', { ...baseSidecar(), generated_at: -1 }, false],
    ['device empty', { ...baseSidecar(), device: '' }, false],
    ['device over 64 chars', { ...baseSidecar(), device: 'd'.repeat(65) }, false],
    ['op_id too short', { ...baseSidecar(), op_id: 'ab' }, false],
    ['op_id uppercase', { ...baseSidecar(), op_id: 'AABBCCDDEEFF00112233445566778899' }, false],
  ];
  for (const [name, sidecar, valid] of validationCases) {
    vectors.mc2.validation.push({ name, sidecar_json: JSON.stringify(sidecar), valid });
  }
}

const out = new URL('../shared/vectors/vectors.json', import.meta.url);
writeFileSync(out, JSON.stringify(vectors, null, 1));
console.log('wrote', out.pathname, 'vectors:', {
  keys: vectors.keys.length,
  nip44: Object.fromEntries(Object.entries(vectors.nip44).map(([k, v]) => [k, v.length])),
  event_id: vectors.event_id.length, schnorr: vectors.schnorr.length, op_order: vectors.op_order.length,
  mc2: { content_hash: vectors.mc2.content_hash.length, merge_order: vectors.mc2.merge_order.length, validation: vectors.mc2.validation.length },
});
