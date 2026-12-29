import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { hmac } from "@noble/hashes/hmac.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { chacha20 } from "@noble/ciphers/chacha.js";
import { bytesToHex, hexToBytes } from "../src/core/hex";
import { newIdentity } from "../src/core/identity";
import { bech32 } from "@scure/base";
import { computeEventId, signBytesForTest } from "../src/core/event";
import { calcPaddedLen, conversationKey, decryptPayload, encryptPayload } from "../src/core/nip44";
import { compareOperations, operationToJSON, parseOperation } from "../src/core/op";
import { buildDeterministicSidecarWrap, buildDeterministicWrap, createWrap, openWrap } from "../src/core/giftwrap";
import { contentHash, compareSidecars, parseSidecar, sidecarToJSON, sidecarToJSON as scToJSON } from "../src/core/sidecar";
import type { NostrEvent, Operation, Sidecar } from "../src/core/types";
import { parseNostrEvent, verifyEvent } from "../src/core/event";

const vectors = JSON.parse(readFileSync(resolve(process.cwd(), "../shared/vectors/vectors.json"), "utf8"));

function bytesHex(hex: string): Uint8Array {
  return hexToBytes(hex)!;
}

describe("shared conformance vectors", () => {
  it("keys: x-only pubkey, nsec and npub", () => {
    for (const k of vectors.keys) {
      const priv = bytesHex(k.priv_hex);
      const pub = bytesToHex((globalThis as any).crypto ? requireSchnorrPub(priv) : new Uint8Array());
      expect(pub).toBe(k.pub_hex);
      expect(bech32.encode("nsec", bech32.toWords(priv))).toBe(k.nsec);
      expect(bech32.encode("npub", bech32.toWords(bytesHex(k.pub_hex)))).toBe(k.npub);
      const dec = bech32.decode(k.npub);
      expect(bytesToHex(bech32.fromWords(dec.words))).toBe(k.pub_hex);
    }
  });

  it("nip44: conversation keys, message keys, padding, encryption and chacha20", () => {
    for (const v of vectors.nip44.conversation_key) {
      const ck = conversationKey(bytesHex(v.priv_a), v.pub_b);
      expect(bytesToHex(ck)).toBe(v.conversation_key);

      const nonce = bytesHex(v.nonce ?? "");
      expect(nonce.length).toBe(0);
    }
    for (const v of vectors.nip44.message_keys) {
      const ck = bytesHex(v.conversation_key);
      const nonce = bytesHex(v.nonce);
      const t1 = hmac(sha256, ck, concat(nonce, Uint8Array.of(1)));
      const t2 = hmac(sha256, ck, concat(t1, nonce, Uint8Array.of(2)));
      const t3 = hmac(sha256, ck, concat(t2, nonce, Uint8Array.of(3)));
      const out = concat(t1, t2, t3).slice(0, 76);
      expect(bytesToHex(out.slice(0, 32))).toBe(v.chacha_key);
      expect(bytesToHex(out.slice(32, 44))).toBe(v.chacha_nonce);
      expect(bytesToHex(out.slice(44, 76))).toBe(v.hmac_key);
    }
    for (const v of vectors.nip44.padding as { len: number; padded: number }[]) {
      expect(calcPaddedLen(v.len)).toBe(v.padded);
    }
    for (const v of vectors.nip44.encrypt) {
      const key = bytesHex(v.conversation_key);
      const nonce = bytesHex(v.nonce);
      expect(encryptPayload(v.plaintext, key, nonce)).toBe(v.payload);
      expect(decryptPayload(v.payload, key)).toBe(v.plaintext);
    }
    for (const v of vectors.nip44.chacha20) {
      const out = chacha20(bytesHex(v.key_hex), bytesHex(v.nonce_hex), new Uint8Array(v.keystream_hex.length / 2));
      expect(bytesToHex(out)).toBe(v.keystream_hex);
    }
  });

  it("event ids and schnorr signatures with zero aux", () => {
    for (const v of vectors.event_id) {
      const id = computeEventId({
        pubkey: v.pubkey,
        created_at: v.created_at,
        kind: v.kind,
        tags: v.tags,
        content: v.content,
      });
      expect(id).toBe(v.id);
    }
    for (const v of vectors.schnorr) {
      const sig = signBytesForTest(v.msg_hex, v.priv_hex, v.aux_hex);
      expect(sig).toBe(v.sig_hex);
    }
  });

  it("operation ordering vectors", () => {
    for (const v of vectors.op_order) {
      const a = parseOperation(JSON.stringify(v.a));
      const b = parseOperation(JSON.stringify(v.b));
      const cmp = compareOperations(a, b);
      const winner = cmp > 0 ? "A" : "B";
      expect(winner, v.name).toBe(v.winner);
    }
  });

  it("wrap_reference reproduces exact rumor, seal and wrap", () => {
    const ref = vectors.wrap_reference;
    const op = parseOperation(JSON.stringify(ref.op)) as Operation;
    expect(operationToJSON(op)).toBe(JSON.stringify(ref.op));
    const built = buildDeterministicWrap({
      op,
      identityPrivHex: ref.identity_priv_hex,
      identityPubHex: ref.identity_pub_hex,
      wrapPrivHex: ref.wrap_priv_hex,
      sealCreatedAt: ref.seal.created_at,
      wrapCreatedAt: ref.wrap.created_at,
      sealNonceHex: ref.seal_nonce_hex,
      wrapNonceHex: ref.wrap_nonce_hex,
    });
    expect(built.rumor.id).toBe(ref.rumor.id);
    expect(built.rumor.content).toBe(ref.rumor.content);
    expect(built.rumor.tags).toEqual(ref.rumor.tags);
    expect(built.seal.content).toBe(ref.seal.content);
    expect(built.seal.id).toBe(ref.seal.id);
    expect(built.seal.sig).toBe(ref.seal.sig);
    expect(built.seal.created_at).toBe(ref.seal.created_at);
    expect(built.wrap.content).toBe(ref.wrap.content);
    expect(built.wrap.id).toBe(ref.wrap.id);
    expect(built.wrap.sig).toBe(ref.wrap.sig);
    expect(built.wrap.pubkey).toBe(ref.wrap.pubkey);
    expect(built.wrap.created_at).toBe(ref.wrap.created_at);
    expect(verifyEvent(built.wrap)).toBe(true);
    const opened = openWrap(built.wrap, bytesHex(ref.identity_priv_hex));
    expect(opened.kind).toBe("operation");
    if (opened.kind === "operation") {
      expect(operationToJSON(opened.op)).toBe(operationToJSON(op));
      expect(opened.rumorId).toBe(ref.rumor.id);
    }
    // canonical signed JSON field order
    const parsed = parseNostrEvent(JSON.stringify(ref.wrap))!;
    expect(verifyEvent(parsed)).toBe(true);
  });

  it("production wrap ignores deterministic inputs and randomizes keys/nonces/timestamps", () => {
    const ref = vectors.wrap_reference;
    const op = parseOperation(JSON.stringify(ref.op));
    const priv = bytesHex(ref.identity_priv_hex);
    const a = createWrap(op, priv, ref.identity_pub_hex, 1766700100000);
    const b = createWrap(op, priv, ref.identity_pub_hex, 1766700100000);
    expect(a.id).not.toBe(b.id);
    expect(a.pubkey).not.toBe(b.pubkey);
    expect(a.content).not.toBe(b.content);
    expect(verifyEvent(a)).toBe(true);
    expect(openWrap(a, priv).kind).toBe("operation");
    // no test hook argument is accepted by createWrap
    expect(createWrap.length).toBe(4);
  });

  it("mc2 content_hash vectors", () => {
    for (const [input, expected] of vectors.mc2.content_hash as [[string, string, string[]], string][]) {
      expect(contentHash(input[0], input[1], input[2])).toBe(expected);
    }
  });

  it("mc2 sidecar_reference reproduces byte-identical wrap", () => {
    const ref = vectors.mc2.sidecar_reference;
    const sidecar = parseSidecar(JSON.stringify(ref.sidecar)) as Sidecar;
    expect(scToJSON(sidecar)).toBe(JSON.stringify(ref.sidecar));
    const built = buildDeterministicSidecarWrap({
      sidecar,
      identityPrivHex: ref.identity_priv_hex,
      identityPubHex: ref.identity_pub_hex,
      wrapPrivHex: ref.wrap_priv_hex,
      sealCreatedAt: ref.seal.created_at,
      wrapCreatedAt: ref.wrap.created_at,
      sealNonceHex: ref.seal_nonce_hex,
      wrapNonceHex: ref.wrap_nonce_hex,
    });
    expect(built.rumor.id).toBe(ref.rumor.id);
    expect(built.rumor.tags).toEqual(ref.rumor.tags);
    expect(built.seal.content).toBe(ref.seal.content);
    expect(built.seal.id).toBe(ref.seal.id);
    expect(built.seal.sig).toBe(ref.seal.sig);
    expect(built.wrap.content).toBe(ref.wrap.content);
    expect(built.wrap.id).toBe(ref.wrap.id);
    expect(built.wrap.sig).toBe(ref.wrap.sig);
    const opened = openWrap(built.wrap, bytesHex(ref.identity_priv_hex));
    expect(opened.kind).toBe("sidecar");
    if (opened.kind === "sidecar") {
      expect(opened.sidecar).toEqual(sidecar);
      expect(opened.rumorId).toBe(ref.rumor.id);
    }
  });

  it("mc2 merge_order vectors", () => {
    for (const v of vectors.mc2.merge_order) {
      const a = { ...sidecarFromKey(v.a) };
      const b = { ...sidecarFromKey(v.b) };
      const cmp = compareSidecars(a, b);
      expect(cmp > 0 ? "A" : "B", v.name).toBe(v.winner);
    }
  });

  it("mc2 validation vectors reject/accept exactly as specified", () => {
    for (const v of vectors.mc2.validation) {
      if (v.valid) {
        const parsed = parseSidecar(v.sidecar_json);
        expect(parseSidecar(sidecarToJSON(parsed)), v.name).toEqual(parsed);
      } else {
        expect(() => parseSidecar(v.sidecar_json), v.name).toThrow();
      }
    }
  });
});

function concat(...arrays: Uint8Array[]): Uint8Array {
  const total = arrays.reduce((n, a) => n + a.length, 0);
  const out = new Uint8Array(total);
  let off = 0;
  for (const a of arrays) {
    out.set(a, off);
    off += a.length;
  }
  return out;
}

import { publicKeyXOnly } from "../src/core/hex";
function requireSchnorrPub(priv: Uint8Array): Uint8Array {
  return publicKeyXOnly(priv);
}

function sidecarFromKey(k: { generated_at: number; device: string; op_id: string }): Sidecar {
  return {
    v: 2,
    op: "meta",
    id: "0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10",
    content_hash: "577a22766f0c1131556afa6fe4645b6f21675aebe36692c26d0dfebb3d7bd32d",
    summary: "x",
    keywords: [],
    model: "m",
    generated_at: k.generated_at,
    device: k.device,
    op_id: k.op_id,
  };
}
