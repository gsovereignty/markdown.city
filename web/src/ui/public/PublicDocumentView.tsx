import { useState } from "react";
import { MarkdownView } from "../components/MarkdownView";
import { BlossomImageView } from "../components/BlossomImageView";
import { APP_NAME } from "../../core/public/config";
import type { PublicDocumentFailure, PublicDocumentSuccess } from "../../core/public/fetchDocument";
import { encodeNaddr } from "../../core/public/nip19";
import { NIP23_KIND } from "../../core/public/nip23";
import type { Nip89Handler } from "../../core/public/nip89";
import type { AuthorProfile } from "../../core/public/authorProfile";

export type PublicViewState =
  | { phase: "loading" }
  | { phase: "success"; result: PublicDocumentSuccess }
  | { phase: "failure"; failure: PublicDocumentFailure };

function formatDate(seconds: number): string {
  const date = new Date(seconds * 1000);
  if (Number.isNaN(date.getTime())) return "unknown";
  try {
    return date.toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" });
  } catch {
    return date.toISOString().slice(0, 10);
  }
}

function isoDate(seconds: number): string {
  const date = new Date(seconds * 1000);
  if (Number.isNaN(date.getTime())) return "";
  try {
    return date.toISOString();
  } catch {
    return "";
  }
}

function failureHeading(code: PublicDocumentFailure["code"]): string {
  switch (code) {
    case "invalid-target":
      return "That link isn't valid";
    case "not-found":
      return "Document not found";
    case "all-relays-failed":
      return "Couldn't reach any relay";
    default:
      return "Couldn't load this document";
  }
}

function FailurePanel({
  failure,
  onRetry,
  handlers,
  handlersLoading,
}: {
  failure: PublicDocumentFailure;
  onRetry: () => void;
  handlers: Nip89Handler[];
  handlersLoading: boolean;
}) {
  const relays = failure.relaysTried ?? [];
  return (
    <div className="public-state public-failure" data-failure-code={failure.code} role="alert">
      <h1>{failureHeading(failure.code)}</h1>
      <p className="public-failure-message">{failure.message}</p>
      {failure.code === "not-found" && handlersLoading ? (
        <p className="hint public-nip89-loading" role="status">
          Looking for other apps that can open this article…
        </p>
      ) : null}
      {failure.code === "not-found" && handlers.length > 0 ? (
        <section className="public-nip89" aria-label="Open in another app">
          <h2>Open in another app</h2>
          <ul className="public-nip89-list">
            {handlers.map((handler) => (
              <li key={handler.url}>
                <a
                  className="btn btn-small"
                  href={handler.url}
                  target="_blank"
                  rel="noopener noreferrer"
                  data-nip89-handler={handler.eventId}
                  title={handler.about || undefined}
                >
                  Open in {handler.name}
                </a>
                {handler.recommended ? <span className="badge public-nip89-recommended">recommended</span> : null}
              </li>
            ))}
          </ul>
          <p className="hint">These apps are external services suggested by Nostr users. Markdown City does not run them.</p>
        </section>
      ) : null}
      {relays.length > 0 ? (
        <div className="public-relays">
          <h2>Relays tried</h2>
          <ul className="public-relay-list">
            {relays.map((relay) => (
              <li key={relay}>
                <code>{relay}</code>
              </li>
            ))}
          </ul>
        </div>
      ) : null}
      <div className="public-actions">
        {failure.code !== "invalid-target" ? (
          <button type="button" className="btn btn-small" onClick={onRetry}>
            Retry
          </button>
        ) : null}
        <a className="btn btn-small" href="#/">
          Open Markdown City
        </a>
      </div>
    </div>
  );
}

function DocumentView({ result, profile }: { result: PublicDocumentSuccess; profile?: AuthorProfile | null }) {
  const { doc, provenance, eventJson } = result;
  const [copyStatus, setCopyStatus] = useState("");
  const [showRaw, setShowRaw] = useState(false);
  const published = provenance.publishedAt ?? provenance.createdAt;
  const showUpdated = provenance.publishedAt !== null && provenance.createdAt !== provenance.publishedAt;
  const authorNpub = provenance.authorNpub;
  const hints = (provenance.relaysWithDoc.length > 0 ? provenance.relaysWithDoc : provenance.relaysTried).slice(0, 4);
  const naddr = encodeNaddr({ identifier: doc.d, pubkey: doc.authorHex, kind: NIP23_KIND, relays: hints });
  const nostrUri = naddr ? "nostr:" + naddr : "";
  let shareUrl = "";
  if (naddr) {
    try {
      shareUrl = new URL("#/a/" + naddr, window.location.href).toString();
    } catch {
      shareUrl = "#/a/" + naddr;
    }
  }
  const markdownName = ((doc.d || "document").replace(/[^a-zA-Z0-9_-]/g, "-") || "document") + ".md";

  const copy = async (label: string, value: string) => {
    if (!value) return;
    try {
      await navigator.clipboard.writeText(value);
      setCopyStatus(label + " copied to clipboard.");
    } catch {
      setCopyStatus("Copy failed — select the text and copy manually.");
    }
  };

  const download = (filename: string, content: string, mime: string) => {
    const blob = new Blob([content], { type: mime });
    const url = URL.createObjectURL(blob);
    const anchor = document.createElement("a");
    anchor.href = url;
    anchor.download = filename;
    anchor.rel = "noopener";
    document.body.appendChild(anchor);
    anchor.click();
    anchor.remove();
    window.setTimeout(() => {
      try {
        URL.revokeObjectURL(url);
      } catch {
        /* ignore */
      }
    }, 1000);
  };

  return (
    <article className="public-document">
      <header className="public-doc-header">
        <h1 className="public-title">{doc.title}</h1>
        {doc.summary ? <p className="public-summary">{doc.summary}</p> : null}
        <div className="public-meta">
          <span className="public-author">
            by{" "}
            {profile?.displayName ? (
              <>
                <span className="public-display-name">{profile.displayName}</span>{" "}
                <span className="badge public-name-badge">
                  {profile.nip05Verified ? "NIP-05 verified" : "unverified profile"}
                </span>{" "}
              </>
            ) : null}
            <code className="public-npub">{authorNpub}</code>
            {profile?.nip05 ? (
              <span className="public-nip05">
                {" "}
                · {profile.nip05} {profile.nip05Verified ? "✓" : "(unverified)"}
              </span>
            ) : null}
          </span>
          <span className="public-date">
            Published <time dateTime={isoDate(published)}>{formatDate(published)}</time>
          </span>
          {showUpdated ? (
            <span className="public-date">
              Updated <time dateTime={isoDate(provenance.createdAt)}>{formatDate(provenance.createdAt)}</time>
            </span>
          ) : null}
          {doc.language ? (
            <span className="public-language">
              Language: <code>{doc.language}</code>
            </span>
          ) : null}
          {doc.tags.length > 0 ? (
            <span className="public-tags">
              {doc.tags.map((tag) => (
                <span className="public-tag" key={tag}>
                  #{tag}
                </span>
              ))}
            </span>
          ) : null}
        </div>
        {doc.image ? (
          <BlossomImageView
            src={doc.image}
            alt={doc.title}
            authorPubkey={provenance.authorHex}
            discoveryRelays={provenance.relaysTried}
            className="public-cover"
          />
        ) : null}
      </header>
      <MarkdownView
        source={doc.body}
        variant="public"
        media={{ authorPubkey: provenance.authorHex, discoveryRelays: provenance.relaysTried }}
      />
      <section className="public-interop" aria-label="Document tools">
        <h2>Read and verify</h2>
        {naddr ? (
          <div className="public-interop-row">
            <label htmlFor="public-naddr">naddr</label>
            <code id="public-naddr" className="public-naddr">
              {naddr}
            </code>
            <div className="button-row">
              <button type="button" className="btn btn-small" onClick={() => void copy("naddr", naddr)}>
                Copy naddr
              </button>
              <button type="button" className="btn btn-small" onClick={() => void copy("nostr URI", nostrUri)}>
                Copy nostr URI
              </button>
              {shareUrl ? (
                <button type="button" className="btn btn-small" onClick={() => void copy("Share link", shareUrl)}>
                  Copy share link
                </button>
              ) : null}
            </div>
            {nostrUri ? <p className="meta-line public-nostr-uri">{nostrUri}</p> : null}
          </div>
        ) : null}
        <div className="button-row">
          <button type="button" className="btn btn-small" onClick={() => void copy("Markdown", doc.body)}>
            Copy Markdown
          </button>
          <button
            type="button"
            className="btn btn-small"
            onClick={() => download(markdownName, doc.body, "text/markdown;charset=utf-8")}
          >
            Download .md
          </button>
          <button type="button" className="btn btn-small" onClick={() => void copy("Raw event JSON", eventJson)}>
            Copy raw event JSON
          </button>
          <button
            type="button"
            className="btn btn-small"
            onClick={() => download("event-" + provenance.eventId.slice(0, 12) + ".json", eventJson, "application/json")}
          >
            Download event JSON
          </button>
          <button type="button" className="btn btn-small" onClick={() => setShowRaw((v) => !v)}>
            {showRaw ? "Hide raw event JSON" : "Show raw event JSON"}
          </button>
        </div>
        {copyStatus ? (
          <p className="hint public-copy-status" role="status">
            {copyStatus}
          </p>
        ) : null}
        {showRaw ? (
          <pre className="public-raw-event" data-raw-event="true">
            {eventJson}
          </pre>
        ) : null}
      </section>
      <footer className="public-provenance">
        <span>
          Found on {provenance.relaysWithDoc.length} of {provenance.relaysTried.length} relays
        </span>
        <span>
          event <code className="public-event-id">{provenance.eventId}</code>
        </span>
      </footer>
    </article>
  );
}

export function PublicDocumentView({
  state,
  onRefresh,
  handlers = [],
  handlersLoading = false,
  profile = null,
}: {
  state: PublicViewState;
  onRefresh: () => void;
  handlers?: Nip89Handler[];
  handlersLoading?: boolean;
  profile?: AuthorProfile | null;
}) {
  return (
    <div className="public-screen" data-public-state={state.phase}>
      <header className="public-header">
        <a className="public-brand" href="#/">
          {APP_NAME}
        </a>
        {state.phase !== "loading" ? (
          <button type="button" className="btn btn-small" onClick={onRefresh}>
            Refresh
          </button>
        ) : null}
      </header>
      <main className="public-main">
        {state.phase === "loading" ? (
          <div className="public-state public-loading" role="status" aria-live="polite">
            <span className="spinner spinner-large" aria-hidden="true" />
            <h1>Looking for this document on relays…</h1>
          </div>
        ) : null}
        {state.phase === "failure" ? (
          <FailurePanel failure={state.failure} onRetry={onRefresh} handlers={handlers} handlersLoading={handlersLoading} />
        ) : null}
        {state.phase === "success" ? <DocumentView result={state.result} profile={profile} /> : null}
      </main>
      <footer className="public-footer">
        <p>
          Reading this page connected to public relays and, when the article includes Blossom images, to the image
          servers that hold them. Those servers can see your IP address. No identity is created and nothing is signed.
        </p>
        <a href="#/">Open Markdown City</a>
      </footer>
    </div>
  );
}
