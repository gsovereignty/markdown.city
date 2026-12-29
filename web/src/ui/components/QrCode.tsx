import { useEffect, useState } from "react";

export function QrCode({ value }: { value: string }) {
  const [src, setSrc] = useState("");
  const [error, setError] = useState("");

  useEffect(() => {
    let cancelled = false;
    setSrc("");
    setError("");
    if (!value) return;
    import("qrcode")
      .then((mod) => mod.default.toDataURL(value, { errorCorrectionLevel: "M", margin: 2, width: 320 }))
      .then((url) => {
        if (!cancelled) setSrc(url);
      })
      .catch(() => {
        if (!cancelled) setError("Could not render the QR code. Use Copy pairing payload instead.");
      });
    return () => {
      cancelled = true;
    };
  }, [value]);

  if (error) return <p className="error" role="alert">{error}</p>;
  if (!src) return <p className="hint">Generating QR code…</p>;
  return <img className="qr-image" src={src} alt="Pairing QR code containing the identity secret key" />;
}
