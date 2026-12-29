import { useId, useState } from "react";
import { QrCode } from "./QrCode";

interface PairingSharePanelProps {
  payload: string;
  npub: string;
}

export function PairingSharePanel({ payload, npub }: PairingSharePanelProps) {
  const payloadId = useId();
  const [copyStatus, setCopyStatus] = useState("");
  const [copyError, setCopyError] = useState("");
  const [showPayload, setShowPayload] = useState(false);

  const copyPayload = async () => {
    setCopyStatus("");
    setCopyError("");
    try {
      await navigator.clipboard.writeText(payload);
      setCopyStatus("Pairing payload copied to clipboard.");
    } catch {
      setShowPayload(true);
      setCopyError("Could not copy automatically. Select and copy the pairing payload below.");
    }
  };

  return (
    <>
      <div className="key-block">
        <p className="label-inline">Account being shared</p>
        <code className="key-code" data-testid="pairing-npub">
          {npub}
        </code>
      </div>
      <QrCode value={payload} />
      <p className="hint">
        On your other device, open Markdown City, choose Sign in, then scan this QR code or paste the pairing payload.
      </p>
      <div className="button-row">
        <button type="button" className="btn" onClick={() => void copyPayload()}>
          Copy pairing payload
        </button>
        <button
          type="button"
          className="btn"
          aria-expanded={showPayload}
          onClick={() => setShowPayload((value) => !value)}
        >
          {showPayload ? "Hide pairing payload text" : "Show pairing payload text"}
        </button>
      </div>
      {copyStatus && (
        <p className="hint" role="status">
          {copyStatus}
        </p>
      )}
      {copyError && (
        <p className="error" role="alert">
          {copyError}
        </p>
      )}
      {showPayload && (
        <div className="form-stack">
          <label htmlFor={payloadId}>Pairing payload</label>
          <textarea
            id={payloadId}
            rows={3}
            readOnly
            value={payload}
            spellCheck={false}
            onFocus={(ev) => ev.currentTarget.select()}
          />
        </div>
      )}
    </>
  );
}
