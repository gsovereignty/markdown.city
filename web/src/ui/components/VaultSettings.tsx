import { useState } from "react";
import type { FormEvent } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import type { WorkerClient } from "../../worker/client";

interface VaultSettingsProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  onStatus: (message: string, isError?: boolean) => void;
}

export function VaultSettings({ client, snapshot, onStatus }: VaultSettingsProps) {
  const [passphrase, setPassphrase] = useState("");
  const [confirm, setConfirm] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const enable = async (event: FormEvent) => {
    event.preventDefault();
    setError("");
    if (passphrase.length < 8) {
      setError("Passphrase must be at least 8 characters.");
      return;
    }
    if (passphrase !== confirm) {
      setError("Passphrases do not match.");
      return;
    }
    setBusy(true);
    try {
      await client.call<AppSnapshot>("enableVault", { passphrase });
      setPassphrase("");
      setConfirm("");
      onStatus("Passphrase lock enabled. Keep your passphrase safe — it cannot be recovered.");
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setBusy(false);
    }
  };

  const disable = async (event: FormEvent) => {
    event.preventDefault();
    setError("");
    if (!passphrase) {
      setError("Enter your current passphrase to disable the lock.");
      return;
    }
    setBusy(true);
    try {
      await client.call<AppSnapshot>("disableVault", { passphrase });
      setPassphrase("");
      onStatus("Passphrase lock disabled. The identity key is stored unencrypted in IndexedDB again.");
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setBusy(false);
    }
  };

  const lockNow = async () => {
    setError("");
    setBusy(true);
    try {
      await client.call<AppSnapshot>("lock");
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="settings-section" aria-label="Passphrase lock">
      <h2>Passphrase lock</h2>
      <p className="hint">
        Encrypts the stored identity key in this browser with AES-GCM using a key derived from your passphrase.
        Unlock is required each time Markdown City Web is opened in this browser. A forgotten passphrase cannot be
        recovered — only an exported secret key or backup containing it can restore access. A script running on this
        site while unlocked could still reach the key.
      </p>
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      {snapshot.vaultEnabled ? (
        <>
          <p>
            <strong>Passphrase lock is enabled.</strong> Notes are hidden until you unlock.
          </p>
          <div className="button-row">
            <button type="button" className="btn btn-primary" onClick={() => void lockNow()} disabled={busy}>
              Lock now
            </button>
          </div>
          <form className="form-stack" onSubmit={disable}>
            <label htmlFor="disable-vault-pass">Current passphrase</label>
            <input
              id="disable-vault-pass"
              type="password"
              autoComplete="current-password"
              value={passphrase}
              onChange={(ev) => setPassphrase(ev.target.value)}
            />
            <div className="button-row">
              <button type="submit" className="btn btn-danger" disabled={busy}>
                Disable passphrase lock
              </button>
            </div>
          </form>
        </>
      ) : (
        <form className="form-stack" onSubmit={enable}>
          <label htmlFor="enable-vault-pass">New passphrase (at least 8 characters)</label>
          <input
            id="enable-vault-pass"
            type="password"
            autoComplete="new-password"
            value={passphrase}
            onChange={(ev) => setPassphrase(ev.target.value)}
          />
          <label htmlFor="enable-vault-confirm">Confirm passphrase</label>
          <input
            id="enable-vault-confirm"
            type="password"
            autoComplete="new-password"
            value={confirm}
            onChange={(ev) => setConfirm(ev.target.value)}
          />
          <div className="button-row">
            <button type="submit" className="btn btn-primary" disabled={busy}>
              Enable passphrase lock
            </button>
          </div>
        </form>
      )}
    </section>
  );
}
