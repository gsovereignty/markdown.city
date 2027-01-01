import { useEffect, useState } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import { MAX_BLOSSOM_SERVERS, normalizeBlossomServerURL } from "../../core/public/blossom";
import type { WorkerClient } from "../../worker/client";
import { allowLoopbackBlossom } from "./BlossomImageView";

interface MediaSettingsProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  onStatus: (message: string, isError?: boolean) => void;
}

function formatSyncTime(timestamp: number | null): string {
  if (!timestamp) return "never";
  const date = new Date(timestamp * 1000);
  if (Number.isNaN(date.getTime())) return "unknown";
  try {
    return date.toLocaleString();
  } catch {
    return date.toISOString();
  }
}

export function MediaSettings({ client, snapshot, onStatus }: MediaSettingsProps) {
  const [servers, setServers] = useState<string[]>(snapshot.mediaServers);
  const [draft, setDraft] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    setServers(snapshot.mediaServers);
  }, [snapshot.mediaServers.join("\n")]);

  const allowLoopback = allowLoopbackBlossom();

  const addServer = () => {
    setError("");
    const normalized = normalizeBlossomServerURL(draft, { allowLoopback });
    if (!normalized) {
      setError("Enter an HTTPS Blossom server origin with no path, query, credentials, or fragment.");
      return;
    }
    if (servers.includes(normalized)) {
      setError("That Blossom server is already in the list.");
      return;
    }
    if (servers.length >= MAX_BLOSSOM_SERVERS) {
      setError("At most " + MAX_BLOSSOM_SERVERS + " Blossom servers are supported.");
      return;
    }
    setServers([...servers, normalized]);
    setDraft("");
  };

  const removeServer = (index: number) => {
    setServers(servers.filter((_, i) => i !== index));
    setError("");
  };

  const moveServer = (index: number, delta: -1 | 1) => {
    const next = index + delta;
    if (next < 0 || next >= servers.length) return;
    const copy = [...servers];
    const [item] = copy.splice(index, 1);
    copy.splice(next, 0, item);
    setServers(copy);
  };

  const save = async () => {
    setBusy(true);
    setError("");
    try {
      await client.call<AppSnapshot>("setMediaServers", { servers });
      onStatus("Blossom servers saved — the shared kind 10063 list is marked for publish on the next Sync.");
    } catch (err) {
      const message = errorMessage(err);
      setError(message);
      onStatus(message, true);
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="settings-section media-settings" aria-label="Media servers (Blossom)">
      <h2>Media servers (Blossom)</h2>
      <p className="hint">
        Ordered HTTPS Blossom servers used for image upload and mirroring. Markdown City has no default server: upload
        and mirroring stay disabled until you add one. The list is shared as a NIP-B7 kind 10063 event on the next
        Sync.
      </p>
      {servers.length === 0 ? (
        <p className="hint media-settings-empty">No Blossom servers configured.</p>
      ) : (
        <ol className="media-settings-list">
          {servers.map((server, index) => (
            <li key={server} className="media-settings-item">
              <code>{server}</code>
              <div className="button-row">
                <button
                  type="button"
                  className="btn btn-small"
                  onClick={() => moveServer(index, -1)}
                  disabled={busy || index === 0}
                  aria-label={"Move " + server + " up"}
                >
                  ↑
                </button>
                <button
                  type="button"
                  className="btn btn-small"
                  onClick={() => moveServer(index, 1)}
                  disabled={busy || index === servers.length - 1}
                  aria-label={"Move " + server + " down"}
                >
                  ↓
                </button>
                <button
                  type="button"
                  className="btn btn-small btn-danger"
                  onClick={() => removeServer(index)}
                  disabled={busy}
                  aria-label={"Remove " + server}
                >
                  Remove
                </button>
              </div>
            </li>
          ))}
        </ol>
      )}
      <label htmlFor="media-server-url">Add Blossom server</label>
      <div className="media-settings-add">
        <input
          id="media-server-url"
          type="text"
          value={draft}
          placeholder="Secure HTTPS origin of your Blossom server"
          spellCheck={false}
          autoCapitalize="none"
          autoCorrect="off"
          onChange={(ev) => setDraft(ev.target.value)}
          onKeyDown={(ev) => {
            if (ev.key === "Enter") {
              ev.preventDefault();
              addServer();
            }
          }}
        />
        <button type="button" className="btn" onClick={addServer} disabled={busy || !draft.trim()}>
          Add server
        </button>
      </div>
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      <div className="button-row">
        <button type="button" className="btn btn-primary" onClick={() => void save()} disabled={busy}>
          {busy ? "Saving…" : "Save media servers"}
        </button>
      </div>
      <p className="meta-line media-settings-sync">
        kind 10063 last synced: {formatSyncTime(snapshot.mediaLastSyncedAt)}
        {snapshot.mediaListDirty ? " · pending publish on next Sync" : ""}
      </p>
      <p className="hint">
        Suggested public servers are documented in docs/PUBLIC_DOCUMENTS_IMPROVEMENTS.md. Server policies and limits
        vary; every upload or mirror still checks the server response and reports failures as retryable gaps.
      </p>
    </section>
  );
}
