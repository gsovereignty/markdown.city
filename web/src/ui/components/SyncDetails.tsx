import { useState } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import { entryRolesLabel } from "../../core/relay";
import { formatDateTime, summaryMessage } from "../format";
import type { WorkerClient } from "../../worker/client";
import { Modal } from "./Modal";

interface SyncDetailsProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  onClose: () => void;
}

export function SyncDetails({ client, snapshot, onClose }: SyncDetailsProps) {
  const [confirmingRescan, setConfirmingRescan] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [status, setStatus] = useState("");
  const lastSync = snapshot.lastSync;

  const roleFor = (url: string): string => {
    const entry = snapshot.relayEntries.find((e) => e.url === url);
    return entry ? entryRolesLabel(entry) : "not configured";
  };

  const rescan = async () => {
    setBusy(true);
    setError("");
    setStatus("");
    try {
      await client.call("rescanRelayHistory");
      setStatus("Relay history rescanned.");
      setConfirmingRescan(false);
    } catch (err) {
      setError(errorMessage(err));
      setConfirmingRescan(false);
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal title="Sync details" onClose={onClose} wide>
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      {status && (
        <p className="hint" role="status">
          {status}
        </p>
      )}
      <section className="details-section" aria-label="Sync summary">
        <p>
          Pending wraps: <strong>{snapshot.pendingCount}</strong>
          {snapshot.pendingPreviousIdentityCount > 0 && (
            <span className="warning-text">
              {" "}
              · {snapshot.pendingPreviousIdentityCount} pending for previous identity
            </span>
          )}
        </p>
        {lastSync ? (
          <>
            <p>{summaryMessage(lastSync)}</p>
            <p className="meta-line">
              Last sync finished {formatDateTime(lastSync.finishedAt)} · fetched {lastSync.fetchedEvents} · applied{" "}
              {lastSync.appliedOps} operations
              {lastSync.appliedMeta > 0 ? " · metadata " + lastSync.appliedMeta : ""}
              {lastSync.invalid > 0 ? " · rejected " + lastSync.invalid : ""}
            </p>
          </>
        ) : (
          <p className="hint">No sync has been run yet. Sync is always manual.</p>
        )}
      </section>

      <section className="details-section" aria-label="Per-relay status">
        <h3>Relays</h3>
        {lastSync && lastSync.relays.length > 0 ? (
          <ul className="relay-status-list">
            {lastSync.relays.map((relay) => (
              <li key={relay.relay} className="relay-status-row">
                <div className="relay-status-head">
                  <code>{relay.relay}</code>
                  <span className="badge">{roleFor(relay.relay)}</span>
                </div>
                <p className="meta-line">
                  Publish: {relay.publishSuccesses}/{relay.publishAttempts} accepted
                  {relay.publishErrors.length > 0 ? " · errors: " + relay.publishErrors.join("; ") : ""}
                </p>
                <p className="meta-line">
                  Fetch: {relay.fetchOk ? "OK" : "failed"} · {relay.fetchedEvents} events
                  {relay.fetchError ? " · " + relay.fetchError : ""}
                </p>
              </li>
            ))}
          </ul>
        ) : (
          <ul className="relay-status-list">
            {snapshot.relayEntries.map((entry) => (
              <li key={entry.url} className="relay-status-row">
                <div className="relay-status-head">
                  <code>{entry.url}</code>
                  <span className="badge">{entryRolesLabel(entry)}</span>
                </div>
                <p className="meta-line">Not synced yet</p>
              </li>
            ))}
          </ul>
        )}
      </section>

      <section className="details-section" aria-label="Rescan relay history">
        <h3>Rescan relay history</h3>
        <p className="hint">
          Clears the processed-event dedupe list so existing wraps can be re-ingested on the next Sync. Notes and
          history are not deleted.
        </p>
        {!confirmingRescan ? (
          <button type="button" className="btn" onClick={() => setConfirmingRescan(true)} disabled={busy}>
            Rescan relay history
          </button>
        ) : (
          <div className="confirm-inline" role="group" aria-label="Confirm rescan">
            <p>Rescan relay history on the next Sync? This may re-read wraps already seen.</p>
            <div className="button-row">
              <button type="button" className="btn" onClick={() => setConfirmingRescan(false)} disabled={busy}>
                Cancel
              </button>
              <button type="button" className="btn btn-primary" onClick={rescan} disabled={busy}>
                {busy ? "Rescanning…" : "Rescan now"}
              </button>
            </div>
          </div>
        )}
      </section>

      <div className="button-row modal-actions">
        <button type="button" className="btn" onClick={onClose}>
          Close
        </button>
      </div>
    </Modal>
  );
}
