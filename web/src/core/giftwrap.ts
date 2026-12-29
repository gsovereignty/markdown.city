import { bytesToHex, hexToBytes, isValidPrivateKey, randomBytes, randomIntInclusive, publicKeyXOnly } from "./hex";
import { computeEventId, signedEventJSON, signEvent, verifyEvent } from "./event";
import { conversationKey, decryptPayload, encryptPayload } from "./nip44";
import { operationTs, operationToJSON, parseOperation } from "./op";
import { parseSidecar, sidecarToJSON } from "./sidecar";
import { parseNostrEvent } from "./event";
import type { NostrEvent, Operation, Sidecar } from "./types";
import { WireError } from "./errors";

export const RUMOR_KIND = 30078;
export const SEAL_KIND = 13;
export const WRAP_KIND = 1059;
export const WIRE_VERSION = "mc1";
export const SIDECAR_WIRE_VERSION = "mc2";

export type OpenedWrap =
  | { kind: "operation"; op: Operation; rumorId: string }
  | { kind: "sidecar"; sidecar: Sidecar; rumorId: string }
  | { kind: "unsupported"; version?: string };

export function makeUnsignedRumor(pubkeyHex: string, createdAt: number, tags: string[][], content: string): { event: NostrEvent; json: string } {
  const base = { kind: RUMOR_KIND, pubkey: pubkeyHex, created_at: createdAt, tags, content };
  const id = computeEventId(base);
  const event: NostrEvent = { ...base, id };
  const json =
    '{"kind":' + RUMOR_KIND +
    ',"pubkey":' + JSON.stringify(pubkeyHex) +
    ',"created_at":' + createdAt +
    ',"tags":' + JSON.stringify(tags) +
    ',"content":' + JSON.stringify(content) +
    ',"id":' + JSON.stringify(id) +
    "}";
  return { event, json: rumorJSONExact(pubkeyHex, createdAt, tags, content, id) };
}

function rumorJSONExact(pubkeyHex: string, createdAt: number, tags: string[][], content: string, id: string): string {
  return (
    '{"kind":' + RUMOR_KIND +
    ',"pubkey":' + escape(pubkeyHex) +
    ',"created_at":' + createdAt +
    ',"tags":' + tagsJSON(tags) +
    ',"content":' + escape(content) +
    ',"id":' + escape(id) +
    "}"
  );
}

import { escapeJsonString as escape, jsonTags as tagsJSON } from "./json";

export function makeRumor(op: Operation, identityPubHex: string): { event: NostrEvent; json: string } {
  return makeUnsignedRumor(identityPubHex, Math.floor(operationTs(op) / 1000), [["d", "note:" + op.id], ["v", WIRE_VERSION]], operationToJSON(op));
}

export function makeSidecarRumor(sidecar: Sidecar, identityPubHex: string): { event: NostrEvent; json: string } {
  return makeUnsignedRumor(identityPubHex, Math.floor(sidecar.generated_at / 1000), [["d", "meta:" + sidecar.id], ["v", SIDECAR_WIRE_VERSION]], sidecarToJSON(sidecar));
}

export function makeSeal(rumorJson: string, identityPriv: Uint8Array, identityPubHex: string, createdAt: number, nonce: Uint8Array): NostrEvent {
  const ck = conversationKey(identityPriv, identityPubHex);
  const content = encryptPayload(rumorJson, ck, nonce);
  return signEvent({ kind: SEAL_KIND, pubkey: identityPubHex, created_at: createdAt, tags: [], content }, identityPriv, identityPubHex);
}

export function makeWrap(sealJson: string, identityPubHex: string, wrapPriv: Uint8Array, createdAt: number, nonce: Uint8Array): NostrEvent {
  if (!isValidPrivateKey(wrapPriv)) throw new WireError("wrap key invalid");
  const wrapPub = bytesToHex(publicKeyXOnly(wrapPriv));
  const ck = conversationKey(wrapPriv, identityPubHex);
  const content = encryptPayload(sealJson, ck, nonce);
  return signEvent({ kind: WRAP_KIND, pubkey: wrapPub, created_at: createdAt, tags: [["p", identityPubHex]], content }, wrapPriv, wrapPub);
}

export function randomCreatedAt(nowMs: number): number {
  const nowSec = Math.floor(nowMs / 1000);
  const back = randomIntInclusive(60, 172800);
  return Math.max(0, nowSec - back);
}

export function buildDeterministicWrap(params: {
  op: Operation;
  identityPrivHex: string;
  identityPubHex: string;
  wrapPrivHex: string;
  sealCreatedAt: number;
  wrapCreatedAt: number;
  sealNonceHex: string;
  wrapNonceHex: string;
}): { rumor: NostrEvent; seal: NostrEvent; wrap: NostrEvent; rumorJson: string; sealJson: string; wrapJson: string } {
  const identityPriv = hexToBytes(params.identityPrivHex);
  const wrapPriv = hexToBytes(params.wrapPrivHex);
  const sealNonce = hexToBytes(params.sealNonceHex);
  const wrapNonce = hexToBytes(params.wrapNonceHex);
  if (!identityPriv || !wrapPriv || !sealNonce || !wrapNonce) throw new WireError("bad deterministic inputs");
  const { event: rumor, json: rumorJson } = makeRumor(params.op, params.identityPubHex);
  const seal = makeSeal(rumorJson, identityPriv, params.identityPubHex, params.sealCreatedAt, sealNonce);
  const sealJson = signedEventJSON(seal);
  const wrap = makeWrap(sealJson, params.identityPubHex, wrapPriv, params.wrapCreatedAt, wrapNonce);
  const wrapJson = signedEventJSON(wrap);
  return { rumor, seal, wrap, rumorJson, sealJson, wrapJson };
}

export function buildDeterministicSidecarWrap(params: {
  sidecar: Sidecar;
  identityPrivHex: string;
  identityPubHex: string;
  wrapPrivHex: string;
  sealCreatedAt: number;
  wrapCreatedAt: number;
  sealNonceHex: string;
  wrapNonceHex: string;
}): { rumor: NostrEvent; seal: NostrEvent; wrap: NostrEvent; rumorJson: string; sealJson: string; wrapJson: string } {
  const identityPriv = hexToBytes(params.identityPrivHex);
  const wrapPriv = hexToBytes(params.wrapPrivHex);
  const sealNonce = hexToBytes(params.sealNonceHex);
  const wrapNonce = hexToBytes(params.wrapNonceHex);
  if (!identityPriv || !wrapPriv || !sealNonce || !wrapNonce) throw new WireError("bad deterministic inputs");
  const { event: rumor, json: rumorJson } = makeSidecarRumor(params.sidecar, params.identityPubHex);
  const seal = makeSeal(rumorJson, identityPriv, params.identityPubHex, params.sealCreatedAt, sealNonce);
  const sealJson = signedEventJSON(seal);
  const wrap = makeWrap(sealJson, params.identityPubHex, wrapPriv, params.wrapCreatedAt, wrapNonce);
  const wrapJson = signedEventJSON(wrap);
  return { rumor, seal, wrap, rumorJson, sealJson, wrapJson };
}

/** Production wrap with a fresh ephemeral wrap key, fresh nonces and CSPRNG-randomized timestamps. */
export function createWrap(op: Operation, identityPriv: Uint8Array, identityPubHex: string, nowMs: number): NostrEvent {
  if (!isValidPrivateKey(identityPriv)) throw new WireError("identity key invalid");
  let wrapPriv = randomBytes(32);
  while (!isValidPrivateKey(wrapPriv)) wrapPriv = randomBytes(32);
  const { json: rumorJson } = makeRumor(op, identityPubHex);
  const seal = makeSeal(rumorJson, identityPriv, identityPubHex, randomCreatedAt(nowMs), randomBytes(32));
  const sealJson = signedEventJSON(seal);
  return makeWrap(sealJson, identityPubHex, wrapPriv, randomCreatedAt(nowMs), randomBytes(32));
}

export function createSidecarWrap(sidecar: Sidecar, identityPriv: Uint8Array, identityPubHex: string, nowMs: number): NostrEvent {
  if (!isValidPrivateKey(identityPriv)) throw new WireError("identity key invalid");
  let wrapPriv = randomBytes(32);
  while (!isValidPrivateKey(wrapPriv)) wrapPriv = randomBytes(32);
  const { json: rumorJson } = makeSidecarRumor(sidecar, identityPubHex);
  const seal = makeSeal(rumorJson, identityPriv, identityPubHex, randomCreatedAt(nowMs), randomBytes(32));
  const sealJson = signedEventJSON(seal);
  return makeWrap(sealJson, identityPubHex, wrapPriv, randomCreatedAt(nowMs), randomBytes(32));
}

/** Decrypts and authenticates a wrap addressed to the identity key, dispatching on the rumor v-tag. */
export function openWrap(wrap: NostrEvent, identityPriv: Uint8Array): OpenedWrap {
  if (wrap.kind !== WRAP_KIND) throw new WireError("wrap kind");
  if (!verifyEvent(wrap)) throw new WireError("wrap id/signature");
  if (!(wrap.tags.length === 1 && wrap.tags[0].length === 2 && wrap.tags[0][0] === "p")) throw new WireError("wrap tags");
  if (!isValidPrivateKey(identityPriv)) throw new WireError("identity key");
  const identityPub = publicKeyXOnly(identityPriv);
  const identityPubHex = bytesToHex(identityPub);
  if (wrap.tags[0][1] !== identityPubHex) throw new WireError("wrap recipient != identity");
  const wrapPub = hexToBytes(wrap.pubkey);
  if (!wrapPub || wrapPub.length !== 32) throw new WireError("wrap pubkey");
  const wrapCk = conversationKey(identityPriv, wrapPub);
  const sealJson = decryptPayload(wrap.content, wrapCk);
  const seal = parseNostrEvent(sealJson);
  if (!seal) throw new WireError("seal json");
  if (seal.kind !== SEAL_KIND) throw new WireError("seal kind");
  if (seal.tags.length !== 0) throw new WireError("seal tags");
  if (!verifyEvent(seal)) throw new WireError("seal id/signature");
  if (seal.pubkey !== identityPubHex) throw new WireError("seal pubkey != identity");
  const sealCk = conversationKey(identityPriv, identityPub);
  const rumorJson = decryptPayload(seal.content, sealCk);
  const rumor = parseNostrEvent(rumorJson);
  if (!rumor) throw new WireError("rumor json");
  if (rumor.kind !== RUMOR_KIND) throw new WireError("rumor kind");
  if (!rumor.id || computeEventId(rumor) !== rumor.id) throw new WireError("rumor id");
  if (rumor.pubkey !== identityPubHex) throw new WireError("rumor pubkey != identity");
  const versionTags = rumor.tags.filter((t) => t.length === 2 && t[0] === "v").map((t) => t[1]);
  if (versionTags.includes(WIRE_VERSION)) {
    const op = parseOperation(rumor.content);
    if (!rumor.tags.some((t) => t.length === 2 && t[0] === "d" && t[1] === "note:" + op.id)) throw new WireError("rumor d tag");
    if (!rumor.tags.some((t) => t.length === 2 && t[0] === "v" && t[1] === WIRE_VERSION)) throw new WireError("rumor v tag");
    return { kind: "operation", op, rumorId: rumor.id };
  }
  if (versionTags.includes(SIDECAR_WIRE_VERSION)) {
    const sidecar = parseSidecar(rumor.content);
    const tagsOk =
      rumor.tags.length === 2 &&
      rumor.tags.some((t) => t.length === 2 && t[0] === "d" && t[1] === "meta:" + sidecar.id) &&
      rumor.tags.some((t) => t.length === 2 && t[0] === "v" && t[1] === SIDECAR_WIRE_VERSION);
    if (!tagsOk) throw new WireError("rumor tags");
    return { kind: "sidecar", sidecar, rumorId: rumor.id };
  }
  return { kind: "unsupported", version: versionTags[0] };
}

export function parseOpenedWrapJSON(json: string, identityPriv: Uint8Array): OpenedWrap {
  const wrap = parseNostrEvent(json);
  if (!wrap) throw new WireError("bad event json");
  return openWrap(wrap, identityPriv);
}
