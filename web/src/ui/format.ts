export function relativeTime(timestamp: number, now: number = Date.now()): string {
  const diff = Math.max(0, now - timestamp);
  const sec = Math.floor(diff / 1000);
  if (sec < 60) return "just now";
  const min = Math.floor(sec / 60);
  if (min < 60) return min + "m ago";
  const hr = Math.floor(min / 60);
  if (hr < 24) return hr + "h ago";
  const day = Math.floor(hr / 24);
  if (day < 30) return day + "d ago";
  return new Date(timestamp).toLocaleDateString();
}

export function formatDateTime(timestamp: number): string {
  try {
    return new Date(timestamp).toLocaleString();
  } catch {
    return new Date(timestamp).toISOString();
  }
}

export function summaryBase(summary: import("../core/types").SyncSummary): string {
  const okRelays = summary.relays.filter((r) => r.fetchOk || r.publishSuccesses > 0).length;
  if (summary.published === 0 && okRelays === 0 && summary.fetchedEvents === 0) {
    return "Sync failed: no relay reachable. Local notes unaffected.";
  }
  let msg = "Synced: published " + summary.published + ", fetched " + summary.fetchedEvents + ", applied " + summary.appliedOps + ", relays " + okRelays + "/" + summary.relays.length + ", pending " + summary.pendingRemaining;
  if (summary.appliedMeta > 0) msg += ", metadata " + summary.appliedMeta;
  return msg;
}

export function relayReplacementSuffix(summary: import("../core/types").SyncSummary): string {
  const replacements = summary.replacedRelays;
  if (!replacements || replacements.length === 0) return "";
  const shown = replacements.slice(0, 2).map((r) => r.old + " → " + r.new).join(", ");
  const more = replacements.length > 2 ? " (+" + (replacements.length - 2) + " more)" : "";
  return " · relay replaced: " + shown + more;
}

export function summaryMessage(summary: import("../core/types").SyncSummary): string {
  let msg = summaryBase(summary);
  if (summary.resurrectedTitles.length > 0) {
    const shown = summary.resurrectedTitles.slice(0, 3).join(", ");
    const more = summary.resurrectedTitles.length > 3 ? " (+" + (summary.resurrectedTitles.length - 3) + " more)" : "";
    msg += " · restored by newer edit: " + shown + more;
  }
  msg += relayReplacementSuffix(summary);
  return msg;
}

export function maskSecret(secret: string): string {
  if (secret.length <= 8) return "••••••••";
  return secret.slice(0, 8) + "…" + secret.slice(-4);
}
