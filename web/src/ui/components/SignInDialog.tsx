import { useState } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import type { WorkerClient } from "../../worker/client";
import { ConfirmDialog } from "./ConfirmDialog";
import { Modal } from "./Modal";
import { QrScanner } from "./QrScanner";

interface SignInDialogProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  onClose: () => void;
  onStatus: (message: string, isError?: boolean) => void;
}

export function SignInDialog({ client, snapshot, onClose, onStatus }: SignInDialogProps) {
  const [raw, setRaw] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [scanActive, setScanActive] = useState(true);
  const [confirmRaw, setConfirmRaw] = useState<string | null>(null);

  const requestImport = (value: string) => {
    setError("");
    const trimmed = value.trim();
    if (!trimmed) {
      setError("Scan a QR code or paste an identity key or pairing payload first.");
      return;
    }
    if (snapshot.notes.length > 0 || snapshot.pendingCount > 0) {
      setConfirmRaw(trimmed);
    } else {
      void doImport(trimmed);
    }
  };

  const doImport = async (value: string) => {
    if (busy) return;
    setBusy(true);
    setError("");
    try {
      await client.call<AppSnapshot>("importIdentity", { raw: value });
      setConfirmRaw(null);
      setRaw("");
      onStatus("Signed in. Press Sync to pull notes for this identity.");
      onClose();
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setBusy(false);
    }
  };

  const onScanResult = (text: string) => {
    setScanActive(false);
    const trimmed = text.trim();
    if (!trimmed) {
      setError("That QR code did not contain an identity.");
      return;
    }
    setRaw(trimmed);
    requestImport(trimmed);
  };

  return (
    <>
      {confirmRaw === null && (
        <Modal
          title="Sign in"
          wide
          onClose={() => {
            if (!busy) onClose();
          }}
        >
        <p className="hint">
          Sign in with an identity from another browser or device. This replaces the identity currently in this
          browser; local notes stay here.
        </p>
        <p className="warning-text">
          The QR code and pairing payload contain your secret key. Camera frames are processed only in this browser
          and are never uploaded or logged.
        </p>

        <div className="signin-block">
          <h3>Scan pairing QR with camera</h3>
          {scanActive ? (
            <QrScanner onResult={onScanResult} />
          ) : (
            <button type="button" className="btn" onClick={() => setScanActive(true)} disabled={busy}>
              Scan QR code again
            </button>
          )}
        </div>

        <div className="signin-block">
          <h3>Or paste an identity key or pairing payload</h3>
          <label htmlFor="signin-identity" className="visually-hidden">
            Identity key or pairing payload
          </label>
          <textarea
            id="signin-identity"
            rows={3}
            value={raw}
            onChange={(ev) => setRaw(ev.target.value)}
            placeholder="nsec1…, hex key, markdowncity://pair/v1?…"
            spellCheck={false}
          />
          {error && (
            <p className="error" role="alert">
              {error}
            </p>
          )}
          <div className="button-row modal-actions">
            <button type="button" className="btn" onClick={onClose} disabled={busy}>
              Cancel
            </button>
            <button
              type="button"
              className="btn btn-primary"
              onClick={() => requestImport(raw)}
              disabled={busy}
            >
              {busy ? "Signing in…" : "Sign in"}
            </button>
          </div>
        </div>
        </Modal>
      )}

      {confirmRaw !== null && (
        <ConfirmDialog
          title="Replace identity?"
          confirmLabel="Sign in"
          busy={busy}
          onCancel={() => {
            if (!busy) setConfirmRaw(null);
          }}
          onConfirm={() => void doImport(confirmRaw)}
        >
          <p>
            This browser has {snapshot.notes.length} local note{snapshot.notes.length === 1 ? "" : "s"} and{" "}
            {snapshot.pendingCount} pending wrap{snapshot.pendingCount === 1 ? "" : "s"}. Signing in replaces the
            identity in this browser, but local notes stay in this browser:
          </p>
          <ul>
            <li>Pre-sign-in notes are not republished under the new identity until edited and saved.</li>
            <li>
              Pending wraps stay addressed to the previous identity and are retried unchanged — they are never
              re-wrapped for the new identity.
            </li>
            <li>Pairing payload relay hints replace the relay list.</li>
          </ul>
          {error && (
            <p className="error" role="alert">
              {error}
            </p>
          )}
        </ConfirmDialog>
      )}
    </>
  );
}
