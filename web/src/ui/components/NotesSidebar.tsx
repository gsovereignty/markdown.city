import type { RefObject } from "react";
import { useMemo, useState } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import { displayTitle, noteSnippet } from "../../core/model/title";
import { searchNotes } from "../../core/model/search";
import type { SyncSummary } from "../../core/types";
import type { Route } from "../router";
import { relativeTime, summaryMessage } from "../format";
import type { WorkerClient } from "../../worker/client";

interface NotesSidebarProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  route: Route;
  online: boolean;
  searchRef: RefObject<HTMLInputElement | null>;
  onOpenNote: (id: string) => void;
  onNewNote: () => void;
  onOpenSettings: () => void;
  onOpenSyncDetails: () => void;
  onOpenShortcuts: () => void;
  onSignIn: () => void;
  onStatus: (message: string, isError?: boolean) => void;
}

function shortNpub(npub: string): string {
  if (npub.length <= 20) return npub;
  return npub.slice(0, 12) + "…" + npub.slice(-6);
}

export function NotesSidebar({
  client,
  snapshot,
  route,
  online,
  searchRef,
  onOpenNote,
  onNewNote,
  onOpenSettings,
  onOpenSyncDetails,
  onOpenShortcuts,
  onSignIn,
  onStatus,
}: NotesSidebarProps) {
  const [query, setQuery] = useState("");
  const [syncing, setSyncing] = useState(false);
  const [syncError, setSyncError] = useState("");

  const sortedNotes = useMemo(
    () => [...snapshot.notes].sort((a, b) => b.updated_at - a.updated_at || a.id.localeCompare(b.id)),
    [snapshot.notes],
  );
  const filtered = useMemo(() => searchNotes(sortedNotes, query), [sortedNotes, query]);
  const selectedId = route.kind === "note" ? route.id : null;

  const syncNow = async () => {
    if (syncing) return;
    setSyncing(true);
    setSyncError("");
    try {
      const summary = await client.call<SyncSummary>("syncNow");
      onStatus(summaryMessage(summary), false);
    } catch (err) {
      const message = errorMessage(err);
      setSyncError(message);
      onStatus(message, true);
    } finally {
      setSyncing(false);
    }
  };

  return (
    <aside className="sidebar" aria-label="Notes">
      <div className="sidebar-top">
        <div className="brand-row">
          <h1 className="brand">Markdown City Web</h1>
          <button
            type="button"
            className="icon-button"
            aria-label="Keyboard shortcuts"
            title="Keyboard shortcuts"
            onClick={onOpenShortcuts}
          >
            ?
          </button>
        </div>
        <div className="identity-row">
          <p className="npub-line" title={snapshot.npub}>
            <span className="label-inline">Identity</span> <code>{shortNpub(snapshot.npub)}</code>
          </p>
          <button type="button" className="btn btn-small" onClick={onSignIn}>
            Sign in
          </button>
        </div>
        <div className="search-row">
          <label htmlFor="note-search" className="visually-hidden">
            Search notes
          </label>
          <input
            id="note-search"
            ref={searchRef}
            type="search"
            className="search-input"
            placeholder="Search notes"
            value={query}
            onChange={(ev) => setQuery(ev.target.value)}
            autoComplete="off"
          />
          {query && (
            <button type="button" className="btn btn-small" onClick={() => setQuery("")} aria-label="Clear search">
              Clear
            </button>
          )}
        </div>
        <div className="button-row sidebar-actions">
          <button type="button" className="btn btn-primary grow" onClick={onNewNote}>
            New note
          </button>
        </div>
        <div className="sync-strip">
          <div className="sync-controls">
            <button
              type="button"
              className="btn btn-primary"
              onClick={syncNow}
              disabled={syncing}
              aria-busy={syncing}
            >
              {syncing ? (
                <>
                  <span className="spinner" aria-hidden="true" /> Syncing…
                </>
              ) : (
                "Sync"
              )}
            </button>
            <span className="badge" aria-label={"Pending wraps: " + snapshot.pendingCount}>
              Pending {snapshot.pendingCount}
            </span>
            <span className={"badge " + (online ? "badge-ok" : "badge-warn")}>{online ? "Online" : "Offline"}</span>
          </div>
          {!online && (
            <p className="hint">Offline — notes stay local and sync only when you press Sync with a connection.</p>
          )}
          {snapshot.pendingPreviousIdentityCount > 0 && (
            <p className="warning-text">
              {snapshot.pendingPreviousIdentityCount} pending wrap
              {snapshot.pendingPreviousIdentityCount === 1 ? "" : "s"} for previous identity
            </p>
          )}
          <p className="sync-summary" role="status" aria-live="polite">
            {snapshot.lastSync
              ? summaryMessage(snapshot.lastSync) + " · " + relativeTime(snapshot.lastSync.finishedAt)
              : "Not synced yet"}
          </p>
          {syncError && (
            <p className="error" role="alert">
              {syncError}
            </p>
          )}
          <div className="button-row">
            <button type="button" className="btn btn-small" onClick={onOpenSyncDetails}>
              Sync details
            </button>
            <button type="button" className="btn btn-small" onClick={onOpenSettings}>
              Settings
            </button>
          </div>
        </div>
      </div>

      <div className="notes-list-wrap">
        {sortedNotes.length === 0 ? (
          <div className="empty-list">
            <p>No notes yet. Create your first note — it stays in this browser until you press Sync.</p>
            <button type="button" className="btn btn-primary" onClick={onNewNote}>
              New note
            </button>
          </div>
        ) : filtered.length === 0 ? (
          <div className="empty-list">
            <p>No notes match your search.</p>
          </div>
        ) : (
          <ul className="notes-list" aria-label="Notes list">
            {filtered.map((note) => {
              const title = displayTitle(note.body, note.title);
              const snippet = noteSnippet(note.body);
              const selected = note.id === selectedId;
              return (
                <li key={note.id}>
                  <button
                    type="button"
                    className={"note-item" + (selected ? " selected" : "")}
                    aria-current={selected ? "true" : undefined}
                    onClick={() => onOpenNote(note.id)}
                  >
                    <span className="note-item-title">{title}</span>
                    {snippet && <span className="note-item-snippet">{snippet}</span>}
                    <span className="note-item-meta">
                      {note.tags.length > 0 && (
                        <span className="tag-list">
                          {note.tags.slice(0, 4).map((tag) => (
                            <span key={tag} className="tag">
                              #{tag}
                            </span>
                          ))}
                        </span>
                      )}
                      <span className="note-item-time">{relativeTime(note.updated_at)}</span>
                    </span>
                  </button>
                </li>
              );
            })}
          </ul>
        )}
      </div>
    </aside>
  );
}
