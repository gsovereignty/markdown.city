import { useEffect, useRef, useState } from "react";
import {
  discoverAuthorBlossomServers,
  extractBlossomHash,
  fetchVerifiedBlob,
  isAllowedBlossomMediaURL,
} from "../../core/public/blossom";
import { errorMessage } from "../../core/errors";

export function allowLoopbackBlossom(): boolean {
  try {
    return import.meta.env.DEV === true || import.meta.env.MODE === "e2e";
  } catch {
    return false;
  }
}

const serverCache = new Map<string, Promise<string[]>>();

function loadServers(pubkey: string, relays: string[], allowLoopback: boolean): Promise<string[]> {
  const key = pubkey + "\n" + relays.join("\n") + "\n" + (allowLoopback ? "1" : "0");
  const existing = serverCache.get(key);
  if (existing) return existing;
  const pending = discoverAuthorBlossomServers(pubkey, relays, { allowLoopback })
    .then((list) => {
      if (list.length === 0) serverCache.delete(key);
      return list;
    })
    .catch(() => {
      serverCache.delete(key);
      return [] as string[];
    });
  serverCache.set(key, pending);
  return pending;
}

export interface BlossomImageViewProps {
  src: string;
  alt: string;
  authorPubkey?: string;
  discoveryRelays?: string[];
  className?: string;
}

type LoadState =
  | { phase: "loading" }
  | { phase: "loaded"; objectUrl: string; source: string; mime: string }
  | { phase: "error"; message: string };

export function BlossomImageView({ src, alt, authorPubkey, discoveryRelays, className }: BlossomImageViewProps) {
  const loc = extractBlossomHash(src);
  const allowLoopback = allowLoopbackBlossom();
  const allowed = loc !== null && isAllowedBlossomMediaURL(src, { allowLoopback });
  const [attempt, setAttempt] = useState(0);
  const [state, setState] = useState<LoadState>(() => (allowed ? { phase: "loading" } : { phase: "error", message: "Image unavailable" }));
  const objectUrlRef = useRef<string | null>(null);

  useEffect(() => {
    if (!allowed || !loc) {
      setState({ phase: "error", message: "Image unavailable" });
      return;
    }
    let cancelled = false;
    setState({ phase: "loading" });
    const run = async () => {
      const tried: string[] = [];
      let lastError = "";
      const urls = [src.trim()];
      try {
        const first = await fetchVerifiedBlob(src, loc.hash, { allowLoopback });
        if (cancelled) return;
        show(first);
        return;
      } catch (err) {
        lastError = errorMessage(err);
        tried.push(src);
      }
      const relays = discoveryRelays && discoveryRelays.length > 0 ? discoveryRelays : [];
      if (authorPubkey && relays.length > 0) {
        const servers = await loadServers(authorPubkey, relays, allowLoopback);
        for (const server of servers) {
          if (cancelled) return;
          const candidate = server + "/" + loc.hash + loc.ext;
          if (tried.includes(candidate)) continue;
          if (!isAllowedBlossomMediaURL(candidate, { allowLoopback })) continue;
          tried.push(candidate);
          urls.push(candidate);
          try {
            const blob = await fetchVerifiedBlob(candidate, loc.hash, { allowLoopback });
            if (cancelled) return;
            show(blob);
            return;
          } catch (err) {
            lastError = errorMessage(err);
          }
        }
      }
      if (!cancelled) setState({ phase: "error", message: lastError || "Image unavailable" });
    };
    const show = (blob: { bytes: Uint8Array; mime: string; url: string }) => {
      if (objectUrlRef.current) {
        try {
          URL.revokeObjectURL(objectUrlRef.current);
        } catch {
          /* ignore */
        }
      }
      const url = URL.createObjectURL(new Blob([blob.bytes as unknown as BlobPart], { type: blob.mime }));
      objectUrlRef.current = url;
      setState({ phase: "loaded", objectUrl: url, source: blob.url, mime: blob.mime });
    };
    void run();
    return () => {
      cancelled = true;
    };
  }, [src, loc?.hash, loc?.ext, allowed, authorPubkey, discoveryRelays ? discoveryRelays.join("\n") : "", attempt]);

  useEffect(() => {
    return () => {
      if (objectUrlRef.current) {
        try {
          URL.revokeObjectURL(objectUrlRef.current);
        } catch {
          /* ignore */
        }
        objectUrlRef.current = null;
      }
    };
  }, []);

  if (!allowed) {
    return <span className="md-image-inert">[Image: {alt}{src ? " — " + src : ""}]</span>;
  }
  if (state.phase === "loading") {
    return (
      <span className={"blossom-image-wrap " + (className ?? "")} data-blossom-state="loading" role="status" aria-live="polite">
        <span className="blossom-image-loading">Loading image…</span>
        <span className="blossom-image-alt">{alt}</span>
      </span>
    );
  }
  if (state.phase === "error") {
    return (
      <span className={"blossom-image-wrap blossom-image-error " + (className ?? "")} data-blossom-state="error">
        <span className="blossom-image-error-text">Image unavailable{alt ? " — " + alt : ""}</span>
        {state.message ? <span className="blossom-image-error-detail"> {state.message}</span> : null}
        <button type="button" className="btn btn-small" onClick={() => setAttempt((n) => n + 1)}>
          Retry image
        </button>
      </span>
    );
  }
  return (
    <span className={"blossom-image-wrap " + (className ?? "")} data-blossom-state="loaded">
      <img
        src={state.objectUrl}
        alt={alt}
        className="blossom-image"
        data-blossom-image="true"
        data-blossom-source={state.source}
        referrerPolicy="no-referrer"
      />
      <span className="blossom-image-source">Blossom: {state.source}</span>
    </span>
  );
}
