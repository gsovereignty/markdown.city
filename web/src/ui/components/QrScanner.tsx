import { useEffect, useRef, useState } from "react";

interface QrScannerProps {
  onResult: (text: string) => void;
}

interface DetectedBarcode {
  rawValue?: string;
}

interface BarcodeDetectorLike {
  detect(source: CanvasImageSource): Promise<DetectedBarcode[]>;
}

interface BarcodeDetectorCtor {
  new (options?: { formats?: string[] }): BarcodeDetectorLike;
  getSupportedFormats?: () => Promise<string[]>;
}

type BarcodeMode = "unknown" | "ok" | "off";

function cameraErrorMessage(err: unknown): string {
  const name = err instanceof DOMException ? err.name : "";
  if (name === "NotAllowedError" || name === "SecurityError") {
    return "Camera permission was denied. Allow camera access in your browser's site settings and try again, or paste the pairing payload below.";
  }
  if (name === "NotFoundError" || name === "OverconstrainedError") {
    return "No camera was found on this device. Paste the pairing payload below instead.";
  }
  if (name === "NotReadableError" || name === "AbortError") {
    return "The camera could not be started — it may be in use by another app. Close other apps using it and try again, or paste the pairing payload below.";
  }
  return "Camera could not be started. Paste the pairing payload below instead.";
}

export function QrScanner({ onResult }: QrScannerProps) {
  const videoRef = useRef<HTMLVideoElement>(null);
  const streamRef = useRef<MediaStream | null>(null);
  const stoppedRef = useRef(false);
  const timerRef = useRef<number | null>(null);
  const detectorRef = useRef<BarcodeDetectorLike | null>(null);
  const barcodeModeRef = useRef<BarcodeMode>("unknown");
  const [active, setActive] = useState(false);
  const [status, setStatus] = useState("");

  const stopCamera = () => {
    stoppedRef.current = true;
    if (timerRef.current !== null) {
      window.clearTimeout(timerRef.current);
      timerRef.current = null;
    }
    const stream = streamRef.current;
    if (stream) {
      for (const track of stream.getTracks()) track.stop();
      streamRef.current = null;
    }
    if (videoRef.current) {
      videoRef.current.srcObject = null;
    }
    detectorRef.current = null;
    barcodeModeRef.current = "unknown";
    setActive(false);
  };

  useEffect(() => {
    return () => stopCamera();
  }, []);

  const startCamera = async () => {
    setStatus("");
    if (!window.isSecureContext) {
      setStatus(
        "Camera scanning needs a secure browser context (HTTPS or localhost). Open the app over HTTPS or localhost, or paste the pairing payload below instead.",
      );
      return;
    }
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      setStatus("Camera access is not available in this browser. Paste the pairing payload below instead.");
      return;
    }
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        video: { facingMode: { ideal: "environment" } },
        audio: false,
      });
      streamRef.current = stream;
      stoppedRef.current = false;
      detectorRef.current = null;
      barcodeModeRef.current = "unknown";
      const video = videoRef.current;
      if (!video) {
        stopCamera();
        return;
      }
      video.srcObject = stream;
      await video.play();
      setActive(true);
      setStatus("Point the camera at the pairing QR code.");
      scanLoop();
    } catch (err) {
      setStatus(cameraErrorMessage(err));
      stopCamera();
    }
  };

  const decodeWithJsQr = async (video: HTMLVideoElement): Promise<string | null> => {
    const jsQR = (await import("jsqr")).default;
    const vw = video.videoWidth || 640;
    const vh = video.videoHeight || 480;
    const scale = Math.min(1, 1024 / Math.max(vw, vh));
    const w = Math.max(1, Math.round(vw * scale));
    const h = Math.max(1, Math.round(vh * scale));
    const canvas = document.createElement("canvas");
    canvas.width = w;
    canvas.height = h;
    const ctx = canvas.getContext("2d", { willReadFrequently: true });
    if (!ctx) return null;
    ctx.drawImage(video, 0, 0, w, h);
    const image = ctx.getImageData(0, 0, w, h);
    const found = jsQR(image.data, image.width, image.height);
    return found && found.data ? found.data : null;
  };

  const scanLoop = async () => {
    if (stoppedRef.current) return;
    const video = videoRef.current;
    if (!video || video.readyState < 2 || video.videoWidth === 0) {
      timerRef.current = window.setTimeout(() => void scanLoop(), 150);
      return;
    }
    let text: string | null = null;
    const BD = (window as unknown as { BarcodeDetector?: BarcodeDetectorCtor }).BarcodeDetector;
    if (BD && barcodeModeRef.current !== "off") {
      try {
        if (barcodeModeRef.current === "unknown") {
          let supported = true;
          if (typeof BD.getSupportedFormats === "function") {
            const formats = await BD.getSupportedFormats();
            supported = Array.isArray(formats) && formats.includes("qr_code");
          }
          barcodeModeRef.current = supported ? "ok" : "off";
        }
        if (barcodeModeRef.current === "ok") {
          if (!detectorRef.current) detectorRef.current = new BD({ formats: ["qr_code"] });
          const codes = await detectorRef.current.detect(video);
          if (codes && codes.length > 0 && codes[0].rawValue) text = String(codes[0].rawValue);
        }
      } catch {
        // Native detector unavailable or failed on this frame: permanently use the bundled decoder.
        barcodeModeRef.current = "off";
        detectorRef.current = null;
      }
    }
    if (!text) {
      try {
        text = await decodeWithJsQr(video);
      } catch {
        // Decoding failure on a single frame is non-fatal; try the next frame.
      }
    }
    if (stoppedRef.current) return;
    if (text) {
      stopCamera();
      setStatus("QR code captured.");
      onResult(text);
      return;
    }
    timerRef.current = window.setTimeout(() => void scanLoop(), 200);
  };

  return (
    <div className="qr-scanner">
      <div className="qr-preview-wrap">
        <video
          ref={videoRef}
          className="qr-video"
          autoPlay
          muted
          playsInline
          aria-label="Camera preview for QR scanning"
        />
      </div>
      <div className="button-row">
        {!active ? (
          <button type="button" className="btn" onClick={() => void startCamera()}>
            Start camera
          </button>
        ) : (
          <button type="button" className="btn" onClick={stopCamera}>
            Stop camera
          </button>
        )}
      </div>
      {status && (
        <p className="hint" role="status">
          {status}
        </p>
      )}
    </div>
  );
}
