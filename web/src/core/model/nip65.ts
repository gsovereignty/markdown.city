import { signEvent, verifyEvent } from "../event";
import { normalizeRelayURL, isValidRelayURL } from "../relay";
import type { NostrEvent, RelayEntry } from "../types";

export const NIP65_KIND = 10002;

export function relayListTags(entries: RelayEntry[]): string[][] {
  const tags: string[][] = [];
  for (const entry of entries) {
    if (entry.read && entry.write) tags.push(["r", entry.url]);
    else if (entry.read) tags.push(["r", entry.url, "read"]);
    else if (entry.write) tags.push(["r", entry.url, "write"]);
  }
  return tags;
}

export function makeSignedRelayListEvent(entries: RelayEntry[], identityPriv: Uint8Array, identityPubHex: string, createdAt: number): NostrEvent {
  return signEvent(
    { kind: NIP65_KIND, pubkey: identityPubHex, created_at: createdAt, tags: relayListTags(entries), content: "" },
    identityPriv,
    identityPubHex,
  );
}

export function parseRelayListEntries(event: NostrEvent): RelayEntry[] | null {
  if (event.kind !== NIP65_KIND || !verifyEvent(event)) return null;
  let entries: RelayEntry[] = [];
  const index = new Map<string, number>();
  for (const tag of event.tags) {
    if (tag.length < 2 || tag[0] !== "r") continue;
    const rawUrl = tag[1].trim();
    if (!isValidRelayURL(rawUrl)) continue;
    const marker = tag.length >= 3 ? tag[2].toLowerCase() : "";
    let read: boolean;
    let write: boolean;
    if (marker === "") {
      read = true;
      write = true;
    } else if (marker === "read") {
      read = true;
      write = false;
    } else if (marker === "write") {
      read = false;
      write = true;
    } else {
      continue;
    }
    const key = normalizeRelayURL(rawUrl);
    const existing = index.get(key);
    if (existing !== undefined) {
      entries[existing] = { ...entries[existing], read: entries[existing].read || read, write: entries[existing].write || write };
    } else {
      index.set(key, entries.length);
      entries.push({ url: rawUrl, read, write });
    }
  }
  if (entries.length === 0 || !entries.some((e) => e.write)) return null;
  return entries;
}
