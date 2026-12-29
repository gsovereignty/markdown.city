import { verifyEvent } from "../event";
import { hexToBytes } from "../hex";
import { isValidRelayURL, normalizeRelayURL } from "../relay";
import type { NostrEvent } from "../types";

export const NIP66_KIND = 30166;

export interface RelayDiscoveryConfig {
  failureThreshold: number;
  minFailureSpanMs: number;
  discoveryCooldownMs: number;
  maxMonitorAgeSeconds: number;
  minMonitorAgreement: number;
  maxReplacementsPerSync: number;
}

export const DEFAULT_DISCOVERY_CONFIG: RelayDiscoveryConfig = {
  failureThreshold: 3,
  minFailureSpanMs: 60 * 60 * 1000,
  discoveryCooldownMs: 60 * 60 * 1000,
  maxMonitorAgeSeconds: 7 * 24 * 60 * 60,
  minMonitorAgreement: 2,
  maxReplacementsPerSync: 1,
};

export interface RelayDiscoveryCandidate {
  url: string;
  monitorCount: number;
  latestCreatedAt: number;
  rttOpenMs?: number;
}

interface MonitorObservation {
  createdAt: number;
  rttOpenMs?: number;
}

function tagValues(event: NostrEvent, name: string): string[] {
  const out: string[] = [];
  for (const tag of event.tags) {
    if (tag.length >= 2 && tag[0] === name) out.push(tag[1]);
  }
  return out;
}

export function isPublicClearnetRelayURL(raw: string): boolean {
  if (!isValidRelayURL(raw)) return false;
  let url: URL;
  try {
    url = new URL(raw.trim());
  } catch {
    return false;
  }
  const scheme = url.protocol.slice(0, -1).toLowerCase();
  const host = url.hostname.toLowerCase();
  if (scheme !== "wss" || !host) return false;
  if (host.includes(":")) return false;
  if (host === "localhost" || host.endsWith(".local") || host.endsWith(".onion") || host.endsWith(".i2p") || host.endsWith(".localhost")) return false;
  if (host === "0.0.0.0" || host.startsWith("127.") || host.startsWith("10.") || host.startsWith("192.168.") || host.startsWith("169.254.")) return false;
  if (host.startsWith("172.")) {
    const parts = host.split(".");
    if (parts.length === 4) {
      const second = Number(parts[1]);
      if (Number.isInteger(second) && second >= 16 && second <= 31) return false;
    }
  }
  return true;
}

export function selectRelayCandidates(
  events: NostrEvent[],
  existingRelayKeys: Set<string>,
  nowSeconds: number,
  config: RelayDiscoveryConfig,
): RelayDiscoveryCandidate[] {
  const observations = new Map<string, Map<string, MonitorObservation>>();
  const displayURL = new Map<string, string>();
  const disqualified = new Set<string>();

  for (const event of events) {
    if (event.kind !== NIP66_KIND) continue;
    if (!verifyEvent(event)) continue;
    if (event.created_at > nowSeconds + 300) continue;
    if (nowSeconds - event.created_at > config.maxMonitorAgeSeconds) continue;
    const pubBytes = hexToBytes(event.pubkey);
    if (event.pubkey.length !== 64 || !pubBytes || pubBytes.length !== 32) continue;
    const dTag = event.tags.find((t) => t.length >= 2 && t[0] === "d")?.[1];
    if (!dTag) continue;
    const rawUrl = dTag.trim();
    if (!isPublicClearnetRelayURL(rawUrl)) continue;
    const key = normalizeRelayURL(rawUrl);
    if (existingRelayKeys.has(key)) continue;
    if (disqualified.has(key)) continue;

    const networkTags = tagValues(event, "n").map((n) => n.toLowerCase());
    if (networkTags.length > 0 && !networkTags.includes("clearnet")) {
      disqualified.add(key);
      continue;
    }
    const nipTags = new Set(tagValues(event, "N"));
    if (!nipTags.has("59") || !nipTags.has("1")) continue;
    const requirementTags = tagValues(event, "R");
    if (requirementTags.some((r) => r.length > 0 && !r.startsWith("!"))) {
      disqualified.add(key);
      continue;
    }
    let rtt: number | undefined;
    const rawRtt = tagValues(event, "rtt-open")[0];
    if (rawRtt !== undefined) {
      const parsed = Number(rawRtt);
      if (Number.isSafeInteger(parsed) && parsed >= 0) rtt = parsed;
    }
    const observation: MonitorObservation = { createdAt: event.created_at, rttOpenMs: rtt };
    let perMonitor = observations.get(key);
    if (!perMonitor) {
      perMonitor = new Map();
      observations.set(key, perMonitor);
    }
    const prior = perMonitor.get(event.pubkey);
    if (prior) {
      if (event.created_at > prior.createdAt || (event.created_at === prior.createdAt && (rtt ?? Number.MAX_SAFE_INTEGER) < (prior.rttOpenMs ?? Number.MAX_SAFE_INTEGER))) {
        perMonitor.set(event.pubkey, observation);
      }
    } else {
      perMonitor.set(event.pubkey, observation);
    }
    if (!displayURL.has(key)) displayURL.set(key, key);
  }

  const candidates: RelayDiscoveryCandidate[] = [];
  for (const [key, perMonitor] of observations) {
    if (disqualified.has(key)) continue;
    const fresh = [...perMonitor.values()].filter((o) => nowSeconds - o.createdAt <= config.maxMonitorAgeSeconds);
    if (fresh.length < Math.max(1, config.minMonitorAgreement)) continue;
    const latest = Math.max(...fresh.map((o) => o.createdAt));
    const rttValues = fresh.map((o) => o.rttOpenMs).filter((v): v is number => v !== undefined);
    candidates.push({
      url: displayURL.get(key) ?? key,
      monitorCount: fresh.length,
      latestCreatedAt: latest,
      rttOpenMs: rttValues.length > 0 ? Math.min(...rttValues) : undefined,
    });
  }
  candidates.sort((a, b) => {
    if (a.monitorCount !== b.monitorCount) return b.monitorCount - a.monitorCount;
    const ar = a.rttOpenMs ?? Number.MAX_SAFE_INTEGER;
    const br = b.rttOpenMs ?? Number.MAX_SAFE_INTEGER;
    if (ar !== br) return ar - br;
    if (a.latestCreatedAt !== b.latestCreatedAt) return b.latestCreatedAt - a.latestCreatedAt;
    return a.url < b.url ? -1 : a.url > b.url ? 1 : 0;
  });
  return candidates;
}
