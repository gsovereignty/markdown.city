import * as nip44 from "nostr-tools/nip44";
import { bytesToHex, hexToBytesStrict } from "./hex";

export function conversationKey(privA: Uint8Array, pubB: string | Uint8Array): Uint8Array {
  const pubHex = typeof pubB === "string" ? pubB : bytesToHex(pubB);
  return nip44.getConversationKey(privA, pubHex);
}

export function encryptPayload(plaintext: string, key: Uint8Array, nonce?: Uint8Array): string {
  if (nonce) return nip44.encrypt(plaintext, key, nonce);
  return nip44.encrypt(plaintext, key);
}

export function decryptPayload(payload: string, key: Uint8Array): string {
  return nip44.decrypt(payload, key);
}

export function calcPaddedLen(len: number): number {
  return nip44.v2.utils.calcPaddedLen(len);
}

export function padPlaintext(plaintext: string): Uint8Array {
  return nip44.v2.utils.pad(plaintext);
}

export function nonceFromHex(hex: string): Uint8Array {
  return hexToBytesStrict(hex);
}
