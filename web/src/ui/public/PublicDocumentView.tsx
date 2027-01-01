import { useEffect, useRef, useState, type MouseEvent } from "react";
import { MarkdownView } from "../components/MarkdownView";
import { BlossomImageView } from "../components/BlossomImageView";
import { APP_NAME } from "../../core/public/config";
import type { PublicDocumentFailure, PublicDocumentSuccess } from "../../core/public/fetchDocument";
import { encodeNaddr } from "../../core/public/nip19";
import { NIP23_KIND } from "../../core/public/nip23";
import type { Nip89Handler } from "../../core/public/nip89";
import type { AuthorProfile } from "../../core/public/authorProfile";
import { PublicInfoDialog } from "./PublicInfoDialog";
import { PublicMoonIcon, PublicSeal, PublicShareIcon, PublicSunIcon, PublicVerifiedMark } from "./PublicMarks";
import { authorInitial, languageLabel, readingTimeLabel } from "./format";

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
      return "This link doesn't open a document";
    case "not-found":
      return "We couldn't find this document";
    case "all-relays-failed":
      return "We couldn't reach the servers";
    default:
      return "We couldn't load this document";
  }
}

function profileStatusText(profile: AuthorProfile | null | undefined): string {
  if (profile?.nip05Verified) {
    return profile.nip05 ? `Domain verified via ${profile.nip05} (NIP-05).` : "Domain verified (NIP-05).";
  }
  if (profile?.displayName) {
    const base = "Display name is self-declared (not verified).";
    return profile.nip05 ? base + ` Profile claim ${profile.nip05} is not verified.` : base;
  }
  if (profile?.nip05) return `Profile claim ${profile.nip05} is not verified.`;
  return "No public profile was found for this author.";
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
        <section className="public-nip89" aria-label="Open in a Nostr app">
          <h2>Open in a Nostr app</h2>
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
          <p className="hint">These apps are suggested by Nostr users. Markdown City doesn't run them.</p>
        </section>
      ) : null}
      <div className="public-actions">
        {failure.code !== "invalid-target" ? (
          <button type="button" className="btn btn-small" onClick={onRetry}>
            Try again
          </button>
        ) : null}
        <a className="btn btn-small" href="#/">
          Go to Markdown City
        </a>
      </div>
      <details className="public-failure-details">
        <summary>Technical details</summary>
        <div className="public-failure-tech">
          <p className="meta-line">
            Reason code: <code>{failure.code}</code>
          </p>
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
        </div>
      </details>
    </div>
  );
}

function DocumentView({
  result,
  profile,
  onRefresh,
  onOpenInfo,
}: {
  result: PublicDocumentSuccess;
  profile?: AuthorProfile | null;
  onRefresh: () => void;
  onOpenInfo: (event: MouseEvent<HTMLButtonElement>) => void;
}) {
  const { doc, provenance, eventJson } = result;
  const [copyStatus, setCopyStatus] = useState("");
  const [showRaw, setShowRaw] = useState(false);
  const progressRef = useRef<HTMLDivElement | null>(null);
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
  const authorDisplayName = profile?.displayName ?? null;
  const initial = authorInitial(authorDisplayName);
  const readingTime = readingTimeLabel(doc.body);
  const language = doc.language ? languageLabel(doc.language) : "";
  const foundRelays = new Set(provenance.relaysWithDoc);

  useEffect(() => {
    const bar = progressRef.current;
    if (!bar) return;
    let frame = 0;
    const update = () => {
      frame = 0;
      const scrollable = document.documentElement.scrollHeight - window.innerHeight;
      const ratio = scrollable > 0 ? Math.min(1, Math.max(0, window.scrollY / scrollable)) : 0;
      bar.style.setProperty("--public-progress", ratio.toFixed(4));
    };
    const onScroll = () => {
      if (frame) return;
      frame = window.requestAnimationFrame(update);
    };
    update();
    window.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("resize", onScroll, { passive: true });
    return () => {
      window.removeEventListener("scroll", onScroll);
      window.removeEventListener("resize", onScroll);
      if (frame) window.cancelAnimationFrame(frame);
    };
  }, [doc.body]);

  useEffect(() => {
    if (!copyStatus) return;
    const timer = window.setTimeout(() => setCopyStatus(""), 3000);
    return () => window.clearTimeout(timer);
  }, [copyStatus]);

  const copy = async (label: string, value: string) => {
    if (!value) return;
    try {
      await navigator.clipboard.writeText(value);
      setCopyStatus(label + " copied to clipboard.");
    } catch {
      setCopyStatus("Copy failed — select the text and copy manually.");
    }
  };

  const share = async () => {
    if (!shareUrl) return;
    const nav = navigator as Navigator & {
      share?: (data: { title?: string; text?: string; url?: string }) => Promise<void>;
    };
    if (typeof nav.share === "function") {
      try {
        await nav.share({ title: doc.title, text: doc.summary || doc.title, url: shareUrl });
        return;
      } catch (err) {
        const name = err && typeof err === "object" && "name" in err ? String((err as { name?: unknown }).name) : "";
        if (name === "AbortError") return;
      }
    }
    await copy("Link", shareUrl);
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
    <>
      <div className="public-progress" ref={progressRef} aria-hidden="true" />
      <article className="public-document">
        <header className="public-doc-header">
          <p className="public-eyebrow">Published openly on Markdown City</p>
          <h1 className="public-title">{doc.title}</h1>
          {doc.summary ? <p className="public-summary">{doc.summary}</p> : null}
          <div className="public-byline">
            <span className="public-author-mark" aria-hidden="true">
              {initial ?? <PublicSeal />}
            </span>
            <div className="public-byline-text">
              <div className="public-author">
                by{" "}
                {authorDisplayName ? (
                  <span className="public-display-name">{authorDisplayName}</span>
                ) : (
                  "an independent writer"
                )}
                {profile?.nip05Verified ? (
                  <>
                    {" "}
                    <span
                      className="public-verified-mark"
                      role="img"
                      aria-label="Domain-verified author"
                      title="Verified by the author's domain (NIP-05)"
                    >
                      <PublicVerifiedMark />
                    </span>
                  </>
                ) : null}
              </div>
              <div className="public-meta">
                <span className="public-date">
                  Published <time dateTime={isoDate(published)}>{formatDate(published)}</time>
                </span>
                {showUpdated ? (
                  <span className="public-date">
                    Updated <time dateTime={isoDate(provenance.createdAt)}>{formatDate(provenance.createdAt)}</time>
                  </span>
                ) : null}
                {readingTime ? <span className="public-reading-time">{readingTime}</span> : null}
              </div>
            </div>
          </div>
          {doc.tags.length > 0 ? (
            <span className="public-tags">
              {doc.tags.map((tag) => (
                <span className="public-tag" key={tag}>
                  #{tag}
                </span>
              ))}
            </span>
          ) : null}
          {shareUrl ? (
            <div className="public-title-actions">
              <button
                type="button"
                className="btn btn-small public-share-button"
                aria-label="Share this document"
                onClick={() => void share()}
              >
                <PublicShareIcon />
                <span>Share</span>
              </button>
            </div>
          ) : null}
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
        <section className="public-endcard" aria-labelledby="public-endcard-title">
          <div className="public-endcard-mark" aria-hidden="true">
            <PublicSeal />
          </div>
          <div className="public-endcard-copy">
            <h2 id="public-endcard-title">Published with Markdown City</h2>
            <p>A calm place to write in Markdown and publish openly. Your words stay yours.</p>
          </div>
          <div className="public-endcard-actions">
            <a className="btn btn-primary" href="#/">
              Start writing
            </a>
            <button type="button" className="btn" onClick={onOpenInfo}>
              What is Markdown City?
            </button>
          </div>
        </section>
        <details className="public-colophon public-interop">
          <summary className="public-colophon-summary">About this document</summary>
          <div className="public-colophon-body">
            <section className="public-colophon-section" aria-labelledby="public-colophon-author">
              <h2 id="public-colophon-author">Author &amp; verification</h2>
              <div className="public-interop-row">
                <span className="public-field-label">Public key (npub)</span>
                <code className="public-npub">{authorNpub}</code>
                <p className="public-profile-status">{profileStatusText(profile)}</p>
                {profile?.nip05 ? (
                  <p className="public-nip05 meta-line">
                    NIP-05: <code>{profile.nip05}</code>
                  </p>
                ) : null}
              </div>
            </section>
            <section className="public-colophon-section" aria-labelledby="public-colophon-address">
              <h2 id="public-colophon-address">Document address</h2>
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
              {doc.language ? <p className="public-language meta-line">Language: {language}</p> : null}
            </section>
            <section className="public-colophon-section" aria-labelledby="public-colophon-found">
              <h2 id="public-colophon-found">Where it was found</h2>
              <footer className="public-provenance">
                <span>
                  Found on {provenance.relaysWithDoc.length} of {provenance.relaysTried.length} relays
                </span>
                <span>
                  event <code className="public-event-id">{provenance.eventId}</code>
                </span>
              </footer>
              {provenance.relaysTried.length > 0 ? (
                <ul className="public-relay-list">
                  {provenance.relaysTried.map((relay) => (
                    <li key={relay}>
                      <code>{relay}</code>
                      {foundRelays.has(relay) ? <span className="public-relay-found">returned this copy</span> : null}
                    </li>
                  ))}
                </ul>
              ) : null}
            </section>
            <section className="public-colophon-section" aria-labelledby="public-colophon-export">
              <h2 id="public-colophon-export">Copy &amp; export</h2>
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
                <button type="button" className="btn btn-small" onClick={onRefresh}>
                  Refresh document
                </button>
              </div>
              {showRaw ? (
                <pre className="public-raw-event" data-raw-event="true">
                  {eventJson}
                </pre>
              ) : null}
            </section>
          </div>
        </details>
      </article>
      {copyStatus ? (
        <p className="public-copy-status" role="status" aria-live="polite">
          {copyStatus}
        </p>
      ) : null}
    </>
  );
}

export function PublicDocumentView({
  state,
  onRefresh,
  handlers = [],
  handlersLoading = false,
  profile = null,
  theme,
  onToggleTheme,
}: {
  state: PublicViewState;
  onRefresh: () => void;
  handlers?: Nip89Handler[];
  handlersLoading?: boolean;
  profile?: AuthorProfile | null;
  theme: "light" | "dark" | "eink";
  onToggleTheme: () => void;
}) {
  const [infoOpen, setInfoOpen] = useState(false);
  const openInfoFrom = (event: MouseEvent<HTMLButtonElement>) => {
    // Safari/WebKit does not focus buttons on mouse click; focus the trigger so the dialog's
    // Modal can restore focus to it on Escape/close.
    event.currentTarget.focus();
    setInfoOpen(true);
  };
  const nextIsDark = theme !== "dark";
  const themeLabel = nextIsDark ? "Dark" : "Light";
  const themeAria = nextIsDark ? "Switch to dark theme" : "Switch to light theme";

  return (
    <div className="public-screen" data-public-state={state.phase}>
      <header className="public-header">
        <span className="public-brand">
          <PublicSeal />
          <span>{APP_NAME}</span>
        </span>
        <div className="public-masthead-actions">
          <button type="button" className="public-info-button" onClick={openInfoFrom}>
            What is this?
          </button>
          <button type="button" className="public-theme-toggle" onClick={onToggleTheme} aria-label={themeAria}>
            {nextIsDark ? <PublicMoonIcon /> : <PublicSunIcon />}
            <span aria-hidden="true">{themeLabel}</span>
          </button>
        </div>
      </header>
      <main className="public-main">
        {state.phase === "loading" ? (
          <div className="public-state public-loading" role="status" aria-live="polite">
            <p className="public-loading-label">Opening this document…</p>
            <div className="public-skeleton" aria-hidden="true">
              <span className="public-skeleton-line public-skeleton-title" />
              <span className="public-skeleton-line public-skeleton-short" />
              <span className="public-skeleton-line" />
              <span className="public-skeleton-line" />
              <span className="public-skeleton-line public-skeleton-short" />
            </div>
          </div>
        ) : null}
        {state.phase === "failure" ? (
          <FailurePanel failure={state.failure} onRetry={onRefresh} handlers={handlers} handlersLoading={handlersLoading} />
        ) : null}
        {state.phase === "success" ? (
          <DocumentView
            result={state.result}
            profile={profile}
            onRefresh={onRefresh}
            onOpenInfo={openInfoFrom}
          />
        ) : null}
      </main>
      <footer className="public-footer">
        <p>
          Reading this page connected to public relays and, when the article includes Blossom images, to the image
          servers that hold them. Those servers can see your IP address. No identity is created and nothing is signed.
        </p>
      </footer>
      <PublicInfoDialog open={infoOpen} onClose={() => setInfoOpen(false)} />
    </div>
  );
}
