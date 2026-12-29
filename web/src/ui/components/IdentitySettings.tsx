import { useEffect, useRef, useState } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import { maskSecret } from "../format";
import type { WorkerClient } from "../../worker/client";
import { KeepLocalNotesDialog } from "./KeepLocalNotesDialog";
import { Modal } from "./Modal";
import { PairingSharePanel } from "./PairingSharePanel";
import { QrScanner } from "./QrScanner";

interface IdentitySettingsProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  onStatus: (message: string, isError?: boolean) => void;
  onImported: (snapshot: AppSnapshot) => void;
  onImportingChange: (importing: boolean) => void;
}

const AUTO_HIDE_MS = 20000;

export function IdentitySettings({ client, snapshot, onStatus, onImported, onImportingChange }: IdentitySettingsProps) {
  const [revealed, setRevealed] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [status, setStatus] = useState("");
  const [importRaw, setImportRaw] = useState("");
  const [confirmImportRaw, setConfirmImportRaw] = useState<string | null>(null);
  const [importing, setImporting] = useState(false);
  const [importError, setImportError] = useState("");
  const [qrPayload, setQrPayload] = useState("");
  const [qrOpen, setQrOpen] = useState(false);
  const [qrBusy, setQrBusy] = useState(false);
  const [scanOpen, setScanOpen] = useState(false);
  const [scanText, setScanText] = useState("");
  const hideTimer = useRef<number | null>(null);

  const clearReveal = () => {
    if (hideTimer.current !== null) {
      window.clearTimeout(hideTimer.current);
      hideTimer.current = null;
    }
    setRevealed("");
  };

  useEffect(() => {
    return () => {
      if (hideTimer.current !== null) window.clearTimeout(hideTimer.current);
    };
  }, []);

  const copyNpub = async () => {
    setError("");
    try {
      await navigator.clipboard.writeText(snapshot.npub);
      setStatus("Public key (npub) copied.");
    } catch {
      setError("Could not copy automatically. Select and copy the public key manually.");
    }
  };

  const reveal = async () => {
    setError("");
    setStatus("");
    try {
      const value = await client.call<string>("getSecretIdentity");
      setRevealed(value);
      if (hideTimer.current !== null) window.clearTimeout(hideTimer.current);
      hideTimer.current = window.setTimeout(() => {
        setRevealed("");
        hideTimer.current = null;
      }, AUTO_HIDE_MS);
    } catch (err) {
      setError(errorMessage(err));
    }
  };

  const copySecret = async () => {
    setError("");
    setStatus("");
    try {
      const value = revealed || (await client.call<string>("getSecretIdentity"));
      await navigator.clipboard.writeText(value);
      setStatus("Secret key copied to clipboard.");
    } catch {
      setError("Could not copy automatically. Reveal the secret key and copy it manually.");
    }
  };

  const requestImport = (raw: string) => {
    const trimmed = raw.trim();
    setImportError("");
    if (!trimmed) {
      setError("Paste an nsec, hex key, or pairing payload first.");
      return;
    }
    if (snapshot.keepableNoteCount > 0) {
      setConfirmImportRaw(trimmed);
    } else {
      void doImport(trimmed, false);
    }
  };

  const doImport = async (raw: string, keepLocalNotes: boolean) => {
    setImporting(true);
    setImportError("");
    setError("");
    onImportingChange(true);
    try {
      const imported = await client.call<AppSnapshot>("importIdentity", { raw, keepLocalNotes });
      setConfirmImportRaw(null);
      setImportRaw("");
      setScanText("");
      setScanOpen(false);
      clearReveal();
      const kept = keepLocalNotes ? snapshot.keepableNoteCount : 0;
      const message =
        kept > 0
          ? "Identity imported. Kept " + kept + " local " + (kept === 1 ? "note" : "notes") + " as new " + (kept === 1 ? "note" : "notes") + " queued for sync. Syncing notes from relays…"
          : "Identity imported. Syncing notes from relays…";
      setStatus(message);
      onStatus(message);
      onImported(imported);
    } catch (err) {
      const message = errorMessage(err);
      setImportError(message);
      setError(message);
    } finally {
      onImportingChange(false);
      setImporting(false);
    }
  };

  const showQr = async () => {
    setQrBusy(true);
    setError("");
    try {
      const payload = await client.call<string>("getPairingPayload");
      setQrPayload(payload);
      setQrOpen(true);
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setQrBusy(false);
    }
  };

  const onScanResult = (text: string) => {
    setScanOpen(false);
    setScanText(text);
    requestImport(text);
  };

  return (
    <section className="settings-section" aria-label="Identity">
      <h2>Identity</h2>
      <div className="key-block">
        <p className="label-inline">Public key (npub)</p>
        <code className="key-code">{snapshot.npub}</code>
        <div className="button-row">
          <button type="button" className="btn" onClick={() => void copyNpub()}>
            Copy npub
          </button>
        </div>
      </div>

      <div className="key-block">
        <p className="label-inline">Secret key (nsec)</p>
        {revealed ? (
          <code className="key-code secret-code" data-testid="settings-secret">
            {revealed}
          </code>
        ) : (
          <code className="key-code masked-secret" data-testid="settings-masked-secret">
            {maskSecret("x".repeat(64))}
          </code>
        )}
        <div className="button-row">
          {revealed ? (
            <button type="button" className="btn" onClick={clearReveal}>
              Hide
            </button>
          ) : (
            <button type="button" className="btn" onClick={() => void reveal()}>
              Reveal
            </button>
          )}
          <button type="button" className="btn" onClick={() => void copySecret()}>
            Copy secret key
          </button>
          <button type="button" className="btn" onClick={() => void showQr()} disabled={qrBusy}>
            {qrBusy ? "Preparing QR…" : "Show pairing QR"}
          </button>
          <button type="button" className="btn" onClick={() => setScanOpen(true)}>
            Scan pairing QR with camera
          </button>
        </div>
        <p className="warning-text">
          The secret key controls your identity and decrypts your notes. Only reveal, copy, or show it as a QR when
          you are somewhere private. The pairing QR and payload contain the secret key.
        </p>
      </div>

      <div className="import-block">
        <h3>Import identity or pairing payload</h3>
        <label htmlFor="settings-import">Identity key or pairing payload</label>
        <textarea
          id="settings-import"
          rows={3}
          value={importRaw}
          onChange={(ev) => setImportRaw(ev.target.value)}
          placeholder="nsec1…, hex key, nostr:nsec1…, markdowncity://pair/v1?…, or bare nsec=…&relay=…"
          spellCheck={false}
        />
        <div className="button-row">
          <button type="button" className="btn" onClick={() => requestImport(importRaw)} disabled={importing}>
            {importing ? "Importing…" : "Import identity"}
          </button>
        </div>
        <p className="hint">
          Importing replaces the identity and sets relay hints from a pairing payload. The example note and unsynced
          changes from the previous identity are dropped; if you have other local notes, you will be asked whether to
          keep them as new notes in the new account or drop them.
        </p>
      </div>

      {(error || status) && (
        <div aria-live="polite">
          {error && (
            <p className="error" role="alert">
              {error}
            </p>
          )}
          {status && !error && (
            <p className="hint" role="status">
              {status}
            </p>
          )}
        </div>
      )}

      {confirmImportRaw !== null && (
        <KeepLocalNotesDialog
          noteCount={snapshot.keepableNoteCount}
          busy={importing}
          error={importError}
          onCancel={() => {
            if (!importing) setConfirmImportRaw(null);
          }}
          onDrop={() => void doImport(confirmImportRaw, false)}
          onKeep={() => void doImport(confirmImportRaw, true)}
        />
      )}

      {qrOpen && (
        <Modal
          title="Pairing QR"
          onClose={() => {
            setQrOpen(false);
            setQrPayload("");
          }}
        >
          <p className="warning-text" role="note">
            This QR code and payload contain your secret key. Anyone who scans or copies it can read and sync your
            notes. Show it only to your own other device or browser, then close this dialog.
          </p>
          {qrPayload && <PairingSharePanel payload={qrPayload} npub={snapshot.npub} />}
          <div className="button-row modal-actions">
            <button
              type="button"
              className="btn"
              onClick={() => {
                setQrOpen(false);
                setQrPayload("");
              }}
            >
              Close
            </button>
          </div>
        </Modal>
      )}

      {scanOpen && (
        <Modal title="Scan or paste pairing payload" onClose={() => setScanOpen(false)}>
          <p className="warning-text">
            The pairing payload contains a secret key. Camera frames are processed only in this browser and are
            never uploaded or logged.
          </p>
          <QrScanner onResult={onScanResult} />
          <div className="form-stack">
            <label htmlFor="scan-paste">Or paste identity key / pairing payload</label>
            <textarea
              id="scan-paste"
              rows={3}
              value={scanText}
              onChange={(ev) => setScanText(ev.target.value)}
              placeholder="nsec1… or markdowncity://pair/v1?…"
              spellCheck={false}
            />
            <div className="button-row modal-actions">
              <button type="button" className="btn" onClick={() => setScanOpen(false)}>
                Cancel
              </button>
              <button
                type="button"
                className="btn btn-primary"
                disabled={importing}
                onClick={() => {
                  setScanOpen(false);
                  requestImport(scanText);
                }}
              >
                {importing ? "Importing…" : "Import pairing payload"}
              </button>
            </div>
          </div>
        </Modal>
      )}
    </section>
  );
}
