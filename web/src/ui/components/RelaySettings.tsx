import { useEffect, useState } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import { entryRolesLabel } from "../../core/relay";
import type { WorkerClient } from "../../worker/client";

interface RelaySettingsProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  onStatus: (message: string, isError?: boolean) => void;
}

export function RelaySettings({ client, snapshot, onStatus }: RelaySettingsProps) {
  const [text, setText] = useState(snapshot.relayText);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    setText(snapshot.relayText);
  }, [snapshot.relayText]);

  const save = async () => {
    setBusy(true);
    setError("");
    try {
      await client.call<AppSnapshot>("setRelayText", { text, secureOnly: true });
      onStatus("Relays saved — the shared relay list is marked for publish on the next Sync.");
    } catch (err) {
      const message = errorMessage(err);
      setError(message);
      onStatus(message, true);
    } finally {
      setBusy(false);
    }
  };

  const reset = async () => {
    setBusy(true);
    setError("");
    try {
      await client.call<AppSnapshot>("resetRelays", { secureOnly: true });
      onStatus("Relay list reset to the 10 defaults — marked for publish on the next Sync.");
    } catch (err) {
      const message = errorMessage(err);
      setError(message);
      onStatus(message, true);
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="settings-section" aria-label="Relays">
      <h2>Relays</h2>
      <p className="hint">
        One relay per line or comma-separated. Add <code>read</code> or <code>write</code> after a URL to limit its
        role; plain means both (inbox + outbox). Use <code>wss://</code> for public relays; plain <code>ws://</code>
        is only accepted for loopback local testing.
      </p>
      <label htmlFor="relay-text">Relay list</label>
      <textarea
        id="relay-text"
        rows={8}
        value={text}
        onChange={(ev) => setText(ev.target.value)}
        spellCheck={false}
      />
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      <div className="button-row">
        <button type="button" className="btn btn-primary" onClick={() => void save()} disabled={busy}>
          {busy ? "Saving…" : "Save relays"}
        </button>
        <button type="button" className="btn" onClick={() => void reset()} disabled={busy}>
          Reset to defaults
        </button>
      </div>
      <details className="relay-current">
        <summary>Current relay roles ({snapshot.relayEntries.length})</summary>
        <ul>
          {snapshot.relayEntries.map((entry) => (
            <li key={entry.url}>
              <code>{entry.url}</code> <span className="badge">{entryRolesLabel(entry)}</span>
            </li>
          ))}
        </ul>
      </details>
    </section>
  );
}
