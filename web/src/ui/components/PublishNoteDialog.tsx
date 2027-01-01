import { useCallback, useEffect, useMemo, useState } from "react";
import type { Note } from "../../core/types";
import { errorMessage } from "../../core/errors";
import { displayTitle } from "../../core/model/title";
import { extractImageReferences } from "../../core/public/blossom";
import { comparePublishedState, type PublishedDiffSummary } from "../../core/public/compare";
import {
  normalizePublishMetadata,
  type PublicPublishMetadata,
  type PublicPublishProgress,
  type PublicPublishResult,
  type PublicPublishState,
} from "../../core/public/publish";
import type { WorkerClient } from "../../worker/client";
import { Modal } from "./Modal";
import { allowLoopbackBlossom } from "./BlossomImageView";

interface PublishNoteDialogProps {
  client: WorkerClient;
  note: Note;
  identityNpub: string;
  writeRelays: string[];
  mediaServers: string[];
  onClose: () => void;
  onStatus: (message: string, isError?: boolean) => void;
  onLoadPublished?: (body: string, tags: string[]) => void;
}

interface ProgressRow {
  key: string;
  label: string;
  status: "pending" | "ok" | "error";
  error: string | null;
}

function summarizeProgress(events: PublicPublishProgress[]): ProgressRow[] {
  const rows: ProgressRow[] = [];
  const index = new Map<string, number>();
  const setRow = (key: string, label: string, status: ProgressRow["status"], error: string | null) => {
    const existing = index.get(key);
    if (existing !== undefined) {
      rows[existing] = { key, label, status, error };
      return;
    }
    index.set(key, rows.length);
    rows.push({ key, label, status, error });
  };
  for (const event of events) {
    if (event.phase === "relay") {
      const status = event.status === "start" ? "pending" : event.status;
      setRow("relay:" + event.relay, event.relay, status, event.status === "error" ? event.error : null);
    } else if (event.phase === "media") {
      const shortHash = event.sha256.slice(0, 12);
      const status = event.status === "start" ? "pending" : event.status;
      setRow(
        "media:" + event.server + ":" + event.sha256,
        event.server + " · " + shortHash,
        status,
        event.status === "error" ? event.error : null,
      );
    }
  }
  return rows;
}

function formatTimestamp(timestampMs: number): string {
  const date = new Date(timestampMs);
  if (Number.isNaN(date.getTime())) return "unknown";
  try {
    return date.toLocaleString();
  } catch {
    return date.toISOString();
  }
}

function ShareBlock({
  result,
  copyStatus,
  onCopy,
}: {
  result: PublicPublishResult & { ok: true };
  copyStatus: string;
  onCopy: (label: string, value: string) => void;
}) {
  const shareUrl = new URL("#/a/" + result.naddr, window.location.href).toString();
  return (
    <div className="publish-share">
      <label htmlFor="publish-share-url">Share link</label>
      <div className="publish-share-row">
        <input
          id="publish-share-url"
          className="publish-share-input"
          readOnly
          value={shareUrl}
          onFocus={(ev) => ev.currentTarget.select()}
        />
        <button type="button" className="btn btn-small" onClick={() => onCopy("Share link", shareUrl)}>
          Copy link
        </button>
      </div>
      <p className="meta-line">
        naddr: <code className="publish-naddr">{result.naddr}</code>
      </p>
      <p className="meta-line">
        event <code className="publish-event-id">{result.eventId}</code>
      </p>
      {copyStatus ? (
        <p className="hint" role="status">
          {copyStatus}
        </p>
      ) : null}
    </div>
  );
}

function PublishedStateBlock({
  state,
  comparison,
  metadataError,
  onLoadPublished,
}: {
  state: PublicPublishState;
  comparison: PublishedDiffSummary | null;
  metadataError: string;
  onLoadPublished?: (body: string, tags: string[]) => void;
}) {
  return (
    <div className="publish-state" data-published-state="true">
      <p className="meta-line">
        Last published {formatTimestamp(state.publishedLocallyAt)} · event{" "}
        <code className="publish-state-event">{state.eventId.slice(0, 12)}</code>{" "}
        <a className="publish-view-public" href={"#/a/" + state.naddr} target="_blank" rel="noopener noreferrer">
          View public version
        </a>
      </p>
      {comparison && !comparison.changed && !metadataError ? (
        <p className="hint publish-state-unchanged">Published version matches this saved note — no local changes.</p>
      ) : null}
      {comparison && comparison.changed ? (
        <div className="publish-local-changes">
          <p className="warning-text">
            Unpublished local changes: {comparison.changes.join(", ")}.
          </p>
          <details className="publish-diff-details">
            <summary>
              Compare with published version (+{comparison.addedLines} / -{comparison.removedLines})
            </summary>
            <pre className="publish-diff" aria-label="Diff between published and local Markdown">
              {comparison.diff.map((line, i) => (
                <span key={i} className={"publish-diff-line publish-diff-" + line.kind}>
                  {line.kind === "added" ? "+ " : line.kind === "removed" ? "- " : "  "}
                  {line.text + "\n"}
                </span>
              ))}
            </pre>
          </details>
          {onLoadPublished ? (
            <button
              type="button"
              className="btn btn-small"
              onClick={() => onLoadPublished(state.body, state.tags)}
            >
              Load published version into editor
            </button>
          ) : null}
        </div>
      ) : null}
    </div>
  );
}

export function PublishNoteDialog({
  client,
  note,
  identityNpub,
  writeRelays,
  mediaServers,
  onClose,
  onStatus,
  onLoadPublished,
}: PublishNoteDialogProps) {
  const [busy, setBusy] = useState(false);
  const [busyAction, setBusyAction] = useState<"publish" | "retry">("publish");
  const [result, setResult] = useState<PublicPublishResult | null>(null);
  const [progress, setProgress] = useState<PublicPublishProgress[]>([]);
  const [copyStatus, setCopyStatus] = useState("");
  const [retryError, setRetryError] = useState("");
  const [metaSummary, setMetaSummary] = useState("");
  const [metaImage, setMetaImage] = useState("");
  const [metaLanguage, setMetaLanguage] = useState("");
  const [publishState, setPublishState] = useState<PublicPublishState | null>(null);
  const title = displayTitle(note.body, note.title);

  const refreshPublishState = useCallback(async () => {
    try {
      const state = await client.call<PublicPublishState | null>("getPublishState", { noteId: note.id });
      setPublishState(state);
    } catch {
      /* state is optional UI context */
    }
  }, [client, note.id]);

  useEffect(() => {
    let cancelled = false;
    Promise.all([
      client.call<PublicPublishMetadata>("getPublishMetadata", { noteId: note.id }),
      client.call<PublicPublishState | null>("getPublishState", { noteId: note.id }),
    ])
      .then(([metadata, state]) => {
        if (cancelled) return;
        setMetaSummary(metadata.summary);
        setMetaImage(metadata.image);
        setMetaLanguage(metadata.language);
        setPublishState(state);
      })
      .catch(() => {
        /* metadata and state are optional */
      });
    return () => {
      cancelled = true;
    };
  }, [client, note.id]);

  const allowLoopback = allowLoopbackBlossom();

  const metadataCheck = useMemo(() => {
    try {
      const clean = normalizePublishMetadata(
        { summary: metaSummary, image: metaImage, language: metaLanguage },
        { allowLoopback },
      );
      return { error: "", clean };
    } catch (err) {
      return { error: errorMessage(err), clean: null as PublicPublishMetadata | null };
    }
  }, [metaSummary, metaImage, metaLanguage, allowLoopback]);

  const imageRefs = useMemo(() => {
    try {
      return extractImageReferences(note.body, metaImage.trim() ? [metaImage.trim()] : []);
    } catch {
      return { blossom: [], nonBlossom: [] };
    }
  }, [note.body, metaImage]);

  const comparison = useMemo(() => {
    if (!publishState) return null;
    try {
      return comparePublishedState(
        publishState,
        note,
        { summary: metaSummary, image: metaImage, language: metaLanguage },
        { allowLoopback },
      );
    } catch {
      try {
        return comparePublishedState(publishState, note, undefined, { allowLoopback });
      } catch {
        return null;
      }
    }
  }, [publishState, note, metaSummary, metaImage, metaLanguage, allowLoopback]);

  const publish = useCallback(async () => {
    if (busy) return;
    if (!metadataCheck.clean) {
      onStatus(metadataCheck.error, true);
      return;
    }
    setBusy(true);
    setBusyAction("publish");
    setResult(null);
    setProgress([]);
    setCopyStatus("");
    setRetryError("");
    try {
      const response = await client.call<PublicPublishResult>(
        "publishPublicNote",
        { noteId: note.id, metadata: metadataCheck.clean },
        (event) => setProgress((prev) => [...prev, event as PublicPublishProgress]),
      );
      setResult(response);
      if (response.ok) {
        await refreshPublishState();
        const failedRelays = response.relays.filter((outcome) => !outcome.ok).length;
        const failedMedia = response.media.filter((outcome) => !outcome.ok).length;
        if (response.unchanged) onStatus("Already published — no changes.", false);
        else if (failedRelays > 0 || failedMedia > 0) {
          onStatus("Published publicly, but some destinations missed it.", true);
        } else onStatus("Published publicly — copy the share link.", false);
      } else onStatus(response.message, true);
    } catch (err) {
      const message = errorMessage(err);
      setResult({ ok: false, code: "publish-failed", message, relays: [] });
      onStatus(message, true);
    } finally {
      setBusy(false);
    }
  }, [busy, client, note.id, metadataCheck, onStatus, refreshPublishState]);

  const retryFailed = useCallback(async () => {
    if (busy || !result || !result.ok || result.unchanged) return;
    const failedRelays = result.relays.some((outcome) => !outcome.ok);
    const failedMedia = result.media.some((outcome) => !outcome.ok);
    if (!failedRelays && !failedMedia) return;
    setBusy(true);
    setBusyAction("retry");
    setProgress([]);
    setCopyStatus("");
    setRetryError("");
    try {
      const next = await client.call<PublicPublishResult>(
        "retryPublicNoteRelays",
        {
          noteId: note.id,
          eventJson: result.eventJson,
          previousRelays: result.relays,
          previousMedia: result.media,
        },
        (event) => setProgress((prev) => [...prev, event as PublicPublishProgress]),
      );
      setResult(next);
      if (next.ok) {
        await refreshPublishState();
        const remainingRelays = next.relays.filter((outcome) => !outcome.ok).length;
        const remainingMedia = next.media.filter((outcome) => !outcome.ok).length;
        if (remainingRelays === 0 && remainingMedia === 0) {
          onStatus("All relays and media servers received this document.", false);
        } else {
          const parts: string[] = [];
          if (remainingRelays > 0) parts.push(remainingRelays + " relay(s)");
          if (remainingMedia > 0) parts.push(remainingMedia + " media destination(s)");
          onStatus("Still missing " + parts.join(" and ") + ".", true);
        }
      } else {
        onStatus(next.message, true);
      }
    } catch (err) {
      const message = errorMessage(err);
      setRetryError(message);
      onStatus(message, true);
    } finally {
      setBusy(false);
      setBusyAction("publish");
    }
  }, [busy, client, note.id, onStatus, refreshPublishState, result]);

  const copy = async (label: string, value: string) => {
    try {
      await navigator.clipboard.writeText(value);
      setCopyStatus(label + " copied to clipboard.");
    } catch {
      setCopyStatus("Copy failed — select the text and copy manually.");
    }
  };

  const close = () => {
    if (!busy) onClose();
  };

  const okCount = result && result.ok ? result.relays.filter((outcome) => outcome.ok).length : 0;
  const hasFailedRelays = !!(result && result.ok && !result.unchanged && result.relays.some((outcome) => !outcome.ok));
  const hasFailedMedia = !!(result && result.ok && result.media.some((outcome) => !outcome.ok));
  const liveRows = useMemo(() => summarizeProgress(progress), [progress]);
  let dialogTitle = "Publish note publicly?";
  if (busy) {
    dialogTitle =
      busyAction === "retry"
        ? "Retrying failed destinations…"
        : result
          ? "Publishing publicly…"
          : "Publishing publicly…";
  } else if (result) {
    dialogTitle = result.ok ? (result.unchanged ? "Already published" : "Published publicly") : "Couldn't publish";
  }

  return (
    <Modal title={dialogTitle} onClose={close}>
      {busy ? (
        <div className="publish-busy" role="status" aria-live="polite">
          <span className="spinner" aria-hidden="true" />
          <p>
            {busyAction === "retry"
              ? "Retrying failed relays and media servers with the same signed event…"
              : "Publishing to " + writeRelays.length + " relay(s)…"}
          </p>
          {liveRows.length > 0 ? (
            <ul className="publish-live-list" aria-label="Live delivery progress">
              {liveRows.map((row) => (
                <li
                  key={row.key}
                  className={
                    "publish-live-row publish-live-" + row.status + (row.key.startsWith("media:") ? " publish-live-media" : "")
                  }
                  data-progress-status={row.status}
                >
                  <code>{row.label}</code>{" "}
                  {row.status === "pending" ? "…" : row.status === "ok" ? "✓" : "✗ " + (row.error ?? "failed")}
                </li>
              ))}
            </ul>
          ) : null}
        </div>
      ) : !result ? (
        <>
          <div className="confirm-body">
            <p>
              Publishing “{title}” makes its title, body, and tags public to anyone who has the link or queries public
              relays.
            </p>
            <p>
              It will be signed with this app's identity key{" "}
              {identityNpub ? <code className="publish-npub">{identityNpub}</code> : "for your identity"}.
            </p>

            {publishState ? (
              <PublishedStateBlock
                state={publishState}
                comparison={comparison}
                metadataError={metadataCheck.error}
                onLoadPublished={onLoadPublished}
              />
            ) : null}

            <div className="publish-metadata">
              <p className="meta-line">Details (optional)</p>
              <label htmlFor="publish-summary">Summary</label>
              <textarea
                id="publish-summary"
                rows={2}
                maxLength={300}
                value={metaSummary}
                placeholder="Short summary for cards and previews"
                onChange={(ev) => setMetaSummary(ev.target.value)}
              />
              <label htmlFor="publish-cover">Cover image address</label>
              <input
                id="publish-cover"
                type="text"
                value={metaImage}
                placeholder="Hash-addressed Blossom image address"
                spellCheck={false}
                autoCapitalize="none"
                onChange={(ev) => setMetaImage(ev.target.value)}
              />
              <label htmlFor="publish-language">Language</label>
              <input
                id="publish-language"
                type="text"
                maxLength={2}
                value={metaLanguage}
                placeholder="en"
                spellCheck={false}
                autoCapitalize="none"
                onChange={(ev) => setMetaLanguage(ev.target.value.toLowerCase())}
              />
              <p className="hint">Two-letter ISO 639-1 code, e.g. en, de, ja. Leave empty to omit language tags.</p>
              {metadataCheck.error ? (
                <p className="error" role="alert">
                  {metadataCheck.error}
                </p>
              ) : null}
            </div>

            <div className="publish-media-preview">
              <p className="meta-line">Images</p>
              {imageRefs.blossom.length > 0 ? (
                <div className="publish-media-targets">
                  <p>
                    {imageRefs.blossom.length} hash-addressed Blossom image(s) detected.
                  </p>
                  {mediaServers.length > 0 ? (
                    <>
                      <p className="hint">On publish they are mirrored to your Blossom servers:</p>
                      <ul className="publish-relay-list publish-media-list">
                        {mediaServers.map((server) => (
                          <li key={server}>
                            <code>{server}</code>
                          </li>
                        ))}
                      </ul>
                    </>
                  ) : (
                    <p className="warning-text">
                      No Blossom servers are configured. The document can still publish, but images are not uploaded
                      or mirrored. Add HTTPS servers in Settings → Media servers.
                    </p>
                  )}
                </div>
              ) : null}
              {imageRefs.nonBlossom.length > 0 ? (
                <p className="warning-text">
                  {imageRefs.nonBlossom.length} image reference(s) are not hash-addressed Blossom images. They will not
                  be uploaded, mirrored, or copied to your Blossom servers, and readers show them as inert links.
                </p>
              ) : null}
              {imageRefs.blossom.length === 0 && imageRefs.nonBlossom.length === 0 ? (
                <p className="hint">No images detected in the body or cover field.</p>
              ) : null}
            </div>

            {writeRelays.length > 0 ? (
              <div className="publish-relays">
                <p className="meta-line">Write relays ({writeRelays.length})</p>
                <ul className="publish-relay-list">
                  {writeRelays.map((relay) => (
                    <li key={relay}>
                      <code>{relay}</code>
                    </li>
                  ))}
                </ul>
              </div>
            ) : (
              <p className="warning-text">No write relays are configured. Add a relay in Settings before publishing.</p>
            )}
            <p className="warning-text">
              Public posts can be copied and cached by relays. Deleting the note in Markdown City does not remove
              published copies.
            </p>
          </div>
          <div className="button-row modal-actions">
            <button type="button" className="btn" onClick={close}>
              Cancel
            </button>
            <button
              type="button"
              className="btn btn-primary"
              onClick={() => void publish()}
              disabled={writeRelays.length === 0 || !metadataCheck.clean}
            >
              Publish
            </button>
          </div>
        </>
      ) : result.ok ? (
        <>
          <div
            className="confirm-body publish-result"
            data-publish-ok="true"
            data-publish-unchanged={result.unchanged ? "true" : "false"}
          >
            {result.unchanged ? (
              <p>Already published — no changes.</p>
            ) : (
              <p>
                Published to {okCount} of {result.relays.length} relay(s).
              </p>
            )}
            <ul className="publish-relay-list">
              {result.relays.map((outcome) => (
                <li key={outcome.relay} className={outcome.ok ? "publish-relay-ok" : "publish-relay-fail"}>
                  <code>{outcome.relay}</code> {outcome.ok ? "✓" : "✗ " + (outcome.error ?? "failed")}
                </li>
              ))}
            </ul>
            {result.media.length > 0 ? (
              <div className="publish-media-results">
                <p className="meta-line">Media destinations ({result.media.length})</p>
                <ul className="publish-relay-list publish-media-list">
                  {result.media.map((outcome) => (
                    <li
                      key={outcome.server + "|" + outcome.sha256}
                      className={outcome.ok ? "publish-relay-ok publish-media-ok" : "publish-relay-fail publish-media-fail"}
                    >
                      <code>{outcome.server}</code> <span className="publish-media-hash">{outcome.sha256.slice(0, 12)}</span>{" "}
                      {outcome.ok ? "✓" : "✗ " + (outcome.error ?? "failed")}
                    </li>
                  ))}
                </ul>
              </div>
            ) : null}
            {hasFailedRelays || hasFailedMedia ? (
              <p className="warning-text">
                {hasFailedRelays
                  ? "Some relays missed this document. Retry sends the same signed event only to failed relays"
                  : "Some Blossom servers missed these images. Retry mirrors the same images again"}
                {hasFailedRelays && hasFailedMedia ? " and retries failed media destinations" : ""}.
              </p>
            ) : null}
            <ShareBlock result={result} copyStatus={copyStatus} onCopy={(label, value) => void copy(label, value)} />
            {retryError ? (
              <p className="error" role="alert">
                {retryError}
              </p>
            ) : null}
          </div>
          <div className="button-row modal-actions">
            {hasFailedRelays ? (
              <button type="button" className="btn" onClick={() => void retryFailed()} disabled={busy}>
                Retry failed relays
              </button>
            ) : hasFailedMedia ? (
              <button type="button" className="btn" onClick={() => void retryFailed()} disabled={busy}>
                Retry failed media
              </button>
            ) : null}
            <button type="button" className="btn btn-primary" onClick={close}>
              Close
            </button>
          </div>
        </>
      ) : (
        <>
          <div className="confirm-body publish-result" data-publish-ok="false" data-publish-error-code={result.code}>
            <p className="error" role="alert">
              {result.message}
            </p>
            {result.relays.length > 0 ? (
              <ul className="publish-relay-list">
                {result.relays.map((outcome) => (
                  <li key={outcome.relay} className={outcome.ok ? "publish-relay-ok" : "publish-relay-fail"}>
                    <code>{outcome.relay}</code> {outcome.ok ? "✓" : "✗ " + (outcome.error ?? "failed")}
                  </li>
                ))}
              </ul>
            ) : null}
          </div>
          <div className="button-row modal-actions">
            <button type="button" className="btn" onClick={close}>
              Close
            </button>
            <button type="button" className="btn btn-primary" onClick={() => void publish()}>
              Try again
            </button>
          </div>
        </>
      )}
    </Modal>
  );
}
