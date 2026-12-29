import type { SyncSummary } from "../types";

export function reachableRelayCount(summary: SyncSummary): number {
  return summary.relays.filter((r) => r.fetchOk || r.publishSuccesses > 0).length;
}

export function allRelaysFailed(summary: SyncSummary): boolean {
  return summary.relays.length > 0 && reachableRelayCount(summary) === 0;
}

export function hasSyncFailures(summary: SyncSummary): boolean {
  return allRelaysFailed(summary) || summary.relays.some((r) => !!r.fetchError || r.publishErrors.length > 0);
}
