import { useState } from "react";
import type { FormEvent } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import type { WorkerClient } from "../../worker/client";

interface LockScreenProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
}

export function LockScreen({ client, snapshot }: LockScreenProps) {
  const [passphrase, setPassphrase] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const unlock = async (event: FormEvent) => {
    event.preventDefault();
    if (!passphrase) {
      setError("Enter your passphrase to unlock.");
      return;
    }
    setBusy(true);
    setError("");
    try {
      await client.call<AppSnapshot>("unlock", { passphrase });
      setPassphrase("");
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="centered-screen">
      <section className="card lock-card" aria-label="Unlock identity">
        <h1>Markdown City Web is locked</h1>
        <p>Enter your passphrase to decrypt your identity and view your notes. Notes stay hidden while locked.</p>
        <form onSubmit={unlock}>
          <label htmlFor="unlock-passphrase">Passphrase</label>
          <input
            id="unlock-passphrase"
            type="password"
            autoComplete="current-password"
            value={passphrase}
            onChange={(ev) => setPassphrase(ev.target.value)}
            autoFocus
          />
          {error && (
            <p className="error" role="alert">
              {error}
            </p>
          )}
          <div className="button-row">
            <button type="submit" className="btn btn-primary" disabled={busy}>
              {busy ? "Unlocking…" : "Unlock"}
            </button>
          </div>
        </form>
        <p className="hint">
          A forgotten passphrase cannot be recovered. Recovery is only possible with your exported secret key or a
          backup that includes it.
        </p>
        {snapshot.vaultEnabled && <p className="meta-line">Passphrase lock is enabled in this browser.</p>}
      </section>
    </div>
  );
}
