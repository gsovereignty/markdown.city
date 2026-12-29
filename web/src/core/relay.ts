import type { RelayEntry } from "./types";

export function isValidRelayURL(raw: string): boolean {
  const s = raw.trim();
  if (!s || /\s/.test(s)) return false;
  let url: URL;
  try {
    url = new URL(s);
  } catch {
    return false;
  }
  const scheme = url.protocol.toLowerCase();
  if (scheme !== "ws:" && scheme !== "wss:") return false;
  if (!url.hostname) return false;
  if (url.username || url.password) return false;
  return true;
}

/** Canonical comparison form: lowercase scheme/host, drop default port and trailing slashes, no fragment. */
export function normalizeRelayURL(raw: string): string {
  const s = raw.trim();
  let url: URL;
  try {
    url = new URL(s);
  } catch {
    return s.toLowerCase();
  }
  const scheme = url.protocol.slice(0, -1).toLowerCase();
  let path = url.pathname;
  while (path.endsWith("/")) path = path.slice(0, -1);
  const host = url.host.toLowerCase();
  return scheme + "://" + host + path + url.search;
}

export function parseEntrySpec(raw: string): RelayEntry {
  const trimmed = raw.trim();
  const tokens = trimmed.split(/\s+/).filter((t) => t.length > 0);
  const urlToken = tokens[0];
  if (!urlToken) throw new Error("empty relay entry");
  if (!isValidRelayURL(urlToken)) {
    throw new Error("invalid relay URL: " + urlToken + ". Expected ws:// or wss:// URLs with a host.");
  }
  let read = false;
  let write = false;
  const roles = tokens.slice(1);
  if (roles.length === 0) {
    read = true;
    write = true;
  } else {
    for (const roleRaw of roles) {
      switch (roleRaw.toLowerCase()) {
        case "read":
        case "inbox":
          read = true;
          break;
        case "write":
        case "outbox":
          write = true;
          break;
        case "both":
        case "rw":
          read = true;
          write = true;
          break;
        default:
          throw new Error("invalid relay role: " + roleRaw + ". Expected read, write or both.");
      }
    }
  }
  return { url: urlToken, read, write };
}

export function parseRelayLines(text: string): RelayEntry[] {
  const chunks = text.split(/[\n,]/);
  let entries: RelayEntry[] = [];
  const index = new Map<string, number>();
  let sawAny = false;
  for (const chunk of chunks) {
    const trimmed = chunk.trim();
    if (!trimmed) continue;
    sawAny = true;
    const entry = parseEntrySpec(trimmed);
    const key = normalizeRelayURL(entry.url);
    const existing = index.get(key);
    if (existing !== undefined) {
      entries[existing] = { ...entries[existing], read: entries[existing].read || entry.read, write: entries[existing].write || entry.write };
    } else {
      index.set(key, entries.length);
      entries.push(entry);
    }
  }
  if (!sawAny) throw new Error("at least one relay URL is required");
  if (!entries.some((e) => e.write)) throw new Error("at least one write (outbox) relay is required");
  return entries;
}

export function normalizeEntries(rawEntries: RelayEntry[]): RelayEntry[] {
  let cleaned: RelayEntry[] = [];
  const index = new Map<string, number>();
  const invalid: string[] = [];
  for (const raw of rawEntries) {
    const url = raw.url.trim();
    if (!url) continue;
    if (!isValidRelayURL(url)) {
      invalid.push(url);
      continue;
    }
    const read = raw.read;
    const write = raw.write;
    if (!read && !write) continue;
    const key = normalizeRelayURL(url);
    const existing = index.get(key);
    if (existing !== undefined) {
      cleaned[existing] = { ...cleaned[existing], read: cleaned[existing].read || read, write: cleaned[existing].write || write };
    } else {
      index.set(key, cleaned.length);
      cleaned.push({ url, read, write });
    }
  }
  if (invalid.length > 0) {
    throw new Error("invalid relay URL" + (invalid.length > 1 ? "s" : "") + ": " + invalid.join(", ") + ". Expected ws:// or wss:// URLs with a host.");
  }
  if (cleaned.length === 0) throw new Error("at least one relay URL is required");
  if (!cleaned.some((e) => e.write)) throw new Error("at least one write (outbox) relay is required");
  return cleaned;
}

export function entriesFromURLs(urls: string[]): RelayEntry[] {
  return urls.map((url) => ({ url, read: true, write: true }));
}

export function entrySpec(entry: RelayEntry): string {
  if (entry.read && entry.write) return entry.url;
  if (entry.read) return entry.url + " read";
  if (entry.write) return entry.url + " write";
  return entry.url;
}

export function entriesToSpecs(entries: RelayEntry[]): string[] {
  return entries.map(entrySpec);
}

export function relayEntriesText(entries: RelayEntry[]): string {
  return entries.map(entrySpec).join("\n");
}

export function entryRolesLabel(entry: RelayEntry): string {
  if (entry.read && entry.write) return "inbox+outbox";
  if (entry.read) return "inbox";
  if (entry.write) return "outbox";
  return "none";
}

/** True for loopback relay URLs (local ws:// allowed during development/testing). */
export function isLoopbackRelayURL(raw: string): boolean {
  try {
    const url = new URL(raw.trim());
    const host = url.hostname.toLowerCase();
    return host === "localhost" || host === "127.0.0.1" || host === "[::1]" || host === "::1";
  } catch {
    return false;
  }
}

export function validateSecureRelays(entries: RelayEntry[]): void {
  const bad = entries.filter((e) => {
    try {
      const u = new URL(e.url.trim());
      return u.protocol.toLowerCase() === "ws:" && !isLoopbackRelayURL(e.url);
    } catch {
      return false;
    }
  });
  if (bad.length > 0) {
    throw new Error("insecure ws:// relay" + (bad.length > 1 ? "s" : "") + " not allowed in production (use wss://): " + bad.map((e) => e.url).join(", "));
  }
}

export function relayHealthKey(url: string): string {
  return normalizeRelayURL(url);
}

export function isHealthEligible(h: { consecutiveFailures: number; firstFailureAt?: number | null }, nowMs: number, failureThreshold: number, minFailureSpanMs: number): boolean {
  return h.consecutiveFailures >= failureThreshold && h.firstFailureAt != null && nowMs - h.firstFailureAt >= minFailureSpanMs;
}
