import { useEffect, useRef, useState, type KeyboardEvent } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import type { WorkerClient } from "../../worker/client";
import { ConfirmDialog } from "./ConfirmDialog";
import { Modal } from "./Modal";
import { PairingSharePanel } from "./PairingSharePanel";
import { QrScanner } from "./QrScanner";

interface SignInDialogProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  onClose: () => void;
  onStatus: (message: string, isError?: boolean) => void;
}

type SignInTab = "receive" | "share";

export function SignInDialog({ client, snapshot, onClose, onStatus }: SignInDialogProps) {
  const [tab, setTab] = useState<SignInTab>("receive");
  const [raw, setRaw] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [scanActive, setScanActive] = useState(true);
  const [confirmRaw, setConfirmRaw] = useState<string | null>(null);
  const [qrPayload, setQrPayload] = useState("");
  const [qrBusy, setQrBusy] = useState(false);
  const [qrError, setQrError] = useState("");
  const receiveTabRef = useRef<HTMLButtonElement>(null);
  const shareTabRef = useRef<HTMLButtonElement>(null);
  const showQrRef = useRef<HTMLButtonElement>(null);
  const hideQrRef = useRef<HTMLButtonElement>(null);
  const focusShowAfterHide = useRef(false);
  const qrRequestRef = useRef(0);

  const clearShare = () => {
    qrRequestRef.current += 1;
    setQrPayload("");
    setQrError("");
    setQrBusy(false);
  };

  const selectTab = (next: SignInTab) => {
    if (busy || next === tab) return;
    clearShare();
    setTab(next);
  };

  useEffect(() => {
    if (tab === "share" && qrPayload !== "" && hideQrRef.current) {
      hideQrRef.current.focus();
    }
  }, [tab, qrPayload]);

  useEffect(() => {
    if (tab === "share" && qrPayload === "" && !qrBusy && focusShowAfterHide.current) {
      focusShowAfterHide.current = false;
      showQrRef.current?.focus();
    }
  }, [tab, qrPayload, qrBusy]);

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

  const showQr = async () => {
    if (qrBusy) return;
    const requestId = qrRequestRef.current + 1;
    qrRequestRef.current = requestId;
    setQrBusy(true);
    setQrError("");
    try {
      const payload = await client.call<string>("getPairingPayload");
      if (qrRequestRef.current === requestId) setQrPayload(payload);
    } catch (err) {
      if (qrRequestRef.current === requestId) setQrError(errorMessage(err));
    } finally {
      if (qrRequestRef.current === requestId) setQrBusy(false);
    }
  };

  const hideQr = () => {
    focusShowAfterHide.current = true;
    clearShare();
  };

  const onTabKeyDown = (event: KeyboardEvent<HTMLButtonElement>) => {
    if (event.key !== "ArrowRight" && event.key !== "ArrowLeft" && event.key !== "Home" && event.key !== "End") {
      return;
    }
    event.preventDefault();
    if (busy) return;
    let next: SignInTab = tab;
    if (event.key === "ArrowRight" || event.key === "ArrowLeft") {
      next = tab === "receive" ? "share" : "receive";
    } else if (event.key === "Home") {
      next = "receive";
    } else {
      next = "share";
    }
    selectTab(next);
    (next === "share" ? shareTabRef : receiveTabRef).current?.focus();
  };

  const canClose = !busy && !qrBusy;

  return (
    <>
      {confirmRaw === null && (
        <Modal
          title="Sign in or share account"
          wide
          onClose={() => {
            if (canClose) onClose();
          }}
        >
          <p className="hint">
            Move the same identity between your devices. Both directions share your secret key; only do this on
            devices you control.
          </p>

          <div className="signin-tabs" role="tablist" aria-label="Account transfer direction">
            <button
              type="button"
              role="tab"
              id="signin-tab-receive"
              ref={receiveTabRef}
              className="signin-tab"
              aria-selected={tab === "receive"}
              aria-controls="signin-panel-receive"
              tabIndex={tab === "receive" ? 0 : -1}
              disabled={busy}
              onClick={() => selectTab("receive")}
              onKeyDown={onTabKeyDown}
            >
              Sign in on this device
            </button>
            <button
              type="button"
              role="tab"
              id="signin-tab-share"
              ref={shareTabRef}
              className="signin-tab"
              aria-selected={tab === "share"}
              aria-controls="signin-panel-share"
              tabIndex={tab === "share" ? 0 : -1}
              disabled={busy}
              onClick={() => selectTab("share")}
              onKeyDown={onTabKeyDown}
            >
              Share this account
            </button>
          </div>

          {tab === "receive" && (
            <div
              id="signin-panel-receive"
              role="tabpanel"
              aria-labelledby="signin-tab-receive"
              className="signin-panel"
            >
              <p className="warning-text">
                The QR code and pairing payload contain your secret key. Camera frames are processed only in this
                browser and are never uploaded or logged.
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
            </div>
          )}

          {tab === "share" && (
            <div
              id="signin-panel-share"
              role="tabpanel"
              aria-labelledby="signin-tab-share"
              className="signin-panel"
            >
              <p className="warning-text">
                This QR code and pairing payload contain your secret key. Anyone who scans or copies it can read and
                sync your notes. Show it only to your own other device or browser, then hide it or close this dialog.
              </p>

              <div className="signin-block">
                <h3>Share this account to another device</h3>
                {qrPayload ? (
                  <>
                    <PairingSharePanel payload={qrPayload} npub={snapshot.npub} />
                    <div className="button-row">
                      <button
                        type="button"
                        className="btn"
                        ref={hideQrRef}
                        onClick={hideQr}
                        disabled={qrBusy}
                      >
                        Hide QR
                      </button>
                    </div>
                  </>
                ) : (
                  <>
                    <p className="hint">
                      Show a QR code or copy the pairing payload, then choose Sign in on your other device.
                    </p>
                    <div className="button-row">
                      <button
                        type="button"
                        className="btn btn-primary"
                        ref={showQrRef}
                        onClick={() => void showQr()}
                        disabled={qrBusy}
                      >
                        {qrBusy ? "Preparing QR…" : "Show pairing QR"}
                      </button>
                    </div>
                  </>
                )}
                {qrError && (
                  <p className="error" role="alert">
                    {qrError}
                  </p>
                )}
              </div>

              <div className="button-row modal-actions">
                <button type="button" className="btn" onClick={onClose} disabled={!canClose}>
                  Close
                </button>
              </div>
            </div>
          )}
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
