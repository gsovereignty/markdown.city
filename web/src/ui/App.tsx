import { useCallback, useEffect, useRef, useState, useSyncExternalStore } from "react";
import type { ReactNode, RefObject } from "react";
import type { AppSnapshot } from "../core/app/types";
import type { Note, SyncSummary } from "../core/types";
import { errorMessage } from "../core/errors";
import { displayTitle } from "../core/model/title";
import { useAppSnapshot, useClient } from "./context";
import { leavesNote, parseHash, routeToHash, sameRoute, type Route } from "./router";
import { summaryMessage } from "./format";
import { applyResolvedTheme, loadThemePref, resolveTheme, saveThemePref, type ThemePref } from "./theme";
import { dismissUpdate, getPwaState, reloadForUpdate, subscribePwa } from "./pwa";
import { requestPersist } from "./storage";
import type { DraftController } from "./types";
import { ConfirmDialog } from "./components/ConfirmDialog";
import { HistoryDialog } from "./components/HistoryDialog";
import { LockScreen } from "./components/LockScreen";
import { Modal } from "./components/Modal";
import { NotePane } from "./components/NotePane";
import type { OpenNoteOptions } from "./components/NotePane";
import { NotesSidebar } from "./components/NotesSidebar";
import { SettingsView } from "./components/SettingsView";
import { SignInDialog } from "./components/SignInDialog";
import { SyncDetails } from "./components/SyncDetails";

type GuardAction = { type: "navigate"; target: Route } | { type: "new" };

interface Notice {
  message: string;
  isError: boolean;
}

function SyncingPane({ desktopOnly = false }: { desktopOnly?: boolean }) {
  return (
    <div className={"empty-pane syncing-pane" + (desktopOnly ? " desktop-only" : "")} role="status" aria-live="polite">
      <span className="spinner spinner-large" aria-hidden="true" />
      <h2>Syncing…</h2>
      <p>Loading notes from your relays.</p>
    </div>
  );
}

export function App() {
  const client = useClient();
  const snapshot = useAppSnapshot();
  const pwa = useSyncExternalStore(subscribePwa, getPwaState, getPwaState);
  const searchRef: RefObject<HTMLInputElement | null> = useRef<HTMLInputElement | null>(null);

  const [route, setRoute] = useState<Route>(() => parseHash(window.location.hash));
  const routeRef = useRef<Route>(route);
  const dirtyRef = useRef(false);
  const controllerRef = useRef<DraftController | null>(null);
  const settingsReturnRef = useRef<Route>({ kind: "list" });
  const snapshotRef = useRef(snapshot);
  snapshotRef.current = snapshot;

  const [draftDirty, setDraftDirty] = useState(false);
  const [startEditId, setStartEditId] = useState<string | null>(null);
  const [guard, setGuard] = useState<GuardAction | null>(null);
  const [guardBusy, setGuardBusy] = useState(false);
  const [deleteTargetId, setDeleteTargetId] = useState<string | null>(null);
  const [deleting, setDeleting] = useState(false);
  const [historyNoteId, setHistoryNoteId] = useState<string | null>(null);
  const [syncDetailsOpen, setSyncDetailsOpen] = useState(false);
  const [shortcutsOpen, setShortcutsOpen] = useState(false);
  const [signInOpen, setSignInOpen] = useState(false);
  const [notice, setNotice] = useState<Notice | null>(null);
  const [online, setOnline] = useState(() => navigator.onLine);
  const [syncing, setSyncing] = useState(false);
  const [syncError, setSyncError] = useState("");
  const [identityChanging, setIdentityChanging] = useState(false);
  const syncBusyRef = useRef(false);

  const [themePref, setThemePrefState] = useState<ThemePref>(() => loadThemePref());
  const [systemDark, setSystemDark] = useState(() => {
    try {
      return window.matchMedia("(prefers-color-scheme: dark)").matches;
    } catch {
      return false;
    }
  });

  const resolvedTheme = resolveTheme(themePref, systemDark);

  useEffect(() => {
    applyResolvedTheme(resolvedTheme);
  }, [resolvedTheme]);

  useEffect(() => {
    void requestPersist();
  }, []);

  useEffect(() => {
    let mq: MediaQueryList | null = null;
    try {
      mq = window.matchMedia("(prefers-color-scheme: dark)");
    } catch {
      return;
    }
    const handler = () => setSystemDark(mq!.matches);
    mq.addEventListener?.("change", handler);
    return () => mq?.removeEventListener?.("change", handler);
  }, []);

  const handleThemeChange = useCallback((pref: ThemePref) => {
    setThemePrefState(pref);
    saveThemePref(pref);
  }, []);

  useEffect(() => {
    const onOnline = () => setOnline(true);
    const onOffline = () => setOnline(false);
    window.addEventListener("online", onOnline);
    window.addEventListener("offline", onOffline);
    return () => {
      window.removeEventListener("online", onOnline);
      window.removeEventListener("offline", onOffline);
    };
  }, []);

  useEffect(() => {
    if (!notice || notice.isError) return;
    const timer = window.setTimeout(() => setNotice(null), 6000);
    return () => window.clearTimeout(timer);
  }, [notice]);

  const onStatus = useCallback((message: string, isError: boolean = false) => {
    setNotice({ message, isError });
  }, []);

  const startSync = useCallback(async () => {
    if (syncBusyRef.current) return;
    syncBusyRef.current = true;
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
      syncBusyRef.current = false;
      setSyncing(false);
    }
  }, [client, onStatus]);

  const onDraftDirty = useCallback((dirty: boolean) => {
    dirtyRef.current = dirty;
    setDraftDirty(dirty);
  }, []);

  const applyRoute = useCallback((target: Route, replace: boolean = false) => {
    const hash = routeToHash(target);
    if (window.location.hash !== hash) {
      if (replace) window.history.replaceState(null, "", hash);
      else window.location.hash = hash;
    }
    routeRef.current = target;
    setRoute(target);
  }, []);

  useEffect(() => {
    const onHashChange = () => {
      const target = parseHash(window.location.hash);
      if (sameRoute(target, routeRef.current)) return;
      if (dirtyRef.current && leavesNote(routeRef.current, target)) {
        const currentHash = routeToHash(routeRef.current);
        window.history.replaceState(null, "", currentHash);
        setGuard({ type: "navigate", target });
        return;
      }
      setStartEditId(null);
      routeRef.current = target;
      setRoute(target);
    };
    window.addEventListener("hashchange", onHashChange);
    return () => window.removeEventListener("hashchange", onHashChange);
  }, []);

  useEffect(() => {
    const onBeforeUnload = (event: BeforeUnloadEvent) => {
      if (!dirtyRef.current) return;
      event.preventDefault();
      event.returnValue = "";
    };
    window.addEventListener("beforeunload", onBeforeUnload);
    return () => window.removeEventListener("beforeunload", onBeforeUnload);
  }, []);

  const go = useCallback(
    (target: Route, options?: { skipGuard?: boolean }) => {
      if (sameRoute(routeRef.current, target)) return;
      if (!options?.skipGuard && dirtyRef.current && leavesNote(routeRef.current, target)) {
        setGuard({ type: "navigate", target });
        return;
      }
      setStartEditId(null);
      applyRoute(target);
    },
    [applyRoute],
  );

  const openSettings = useCallback(() => {
    const target: Route = { kind: "settings" };
    if (sameRoute(routeRef.current, target)) return;
    if (routeRef.current.kind !== "settings") settingsReturnRef.current = routeRef.current;
    if (dirtyRef.current && leavesNote(routeRef.current, target)) {
      setGuard({ type: "navigate", target });
      return;
    }
    setStartEditId(null);
    applyRoute(target);
  }, [applyRoute]);

  const handleImportStateChange = useCallback((importing: boolean) => {
    setIdentityChanging(importing);
  }, []);

  const handleIdentityImported = useCallback(
    (imported: AppSnapshot) => {
      setIdentityChanging(false);
      if (routeRef.current.kind === "note") {
        const id = routeRef.current.id;
        if (!imported.notes.some((n) => n.id === id)) {
          dirtyRef.current = false;
          setDraftDirty(false);
          setStartEditId(null);
          applyRoute({ kind: "list" }, true);
        }
      }
      void startSync();
    },
    [applyRoute, startSync],
  );

  const handleOpenNote = useCallback(
    (id: string, options?: OpenNoteOptions) => {
      const target: Route = { kind: "note", id };
      if (options?.skipGuard) {
        dirtyRef.current = false;
        setDraftDirty(false);
        setStartEditId(options.startInEdit ? id : null);
        applyRoute(target);
        return;
      }
      if (sameRoute(routeRef.current, target)) return;
      if (dirtyRef.current && leavesNote(routeRef.current, target)) {
        setGuard({ type: "navigate", target });
        return;
      }
      setStartEditId(options?.startInEdit ? id : null);
      applyRoute(target);
    },
    [applyRoute],
  );

  const createNewNote = useCallback(async () => {
    try {
      const note = await client.call<Note>("createNote");
      setStartEditId(note.id);
      applyRoute({ kind: "note", id: note.id });
      setNotice({ message: "New note created — queued for sync.", isError: false });
    } catch (err) {
      setNotice({ message: errorMessage(err), isError: true });
    }
  }, [client, applyRoute]);

  const handleNewNote = useCallback(() => {
    if (dirtyRef.current) {
      setGuard({ type: "new" });
      return;
    }
    void createNewNote();
  }, [createNewNote]);

  const performGuardAction = (action: GuardAction) => {
    if (action.type === "navigate") {
      setStartEditId(null);
      applyRoute(action.target);
    } else {
      void createNewNote();
    }
  };

  const handleGuardSave = async () => {
    if (!guard || guardBusy) return;
    setGuardBusy(true);
    try {
      const ok = controllerRef.current ? await controllerRef.current.save() : true;
      if (!ok) return;
      dirtyRef.current = false;
      setDraftDirty(false);
      const action = guard;
      setGuard(null);
      performGuardAction(action);
    } finally {
      setGuardBusy(false);
    }
  };

  const handleGuardDiscard = () => {
    if (!guard) return;
    controllerRef.current?.discard();
    dirtyRef.current = false;
    setDraftDirty(false);
    const action = guard;
    setGuard(null);
    performGuardAction(action);
  };

  const deleteTargetNote = deleteTargetId ? snapshot.notes.find((n) => n.id === deleteTargetId) : undefined;
  const deleteTargetTitle = deleteTargetNote
    ? displayTitle(deleteTargetNote.body, deleteTargetNote.title)
    : "this note";

  const confirmDelete = async () => {
    if (!deleteTargetId || deleting) return;
    const id = deleteTargetId;
    setDeleting(true);
    try {
      await client.call("deleteNote", { id });
      setDeleteTargetId(null);
      dirtyRef.current = false;
      setDraftDirty(false);
      if (routeRef.current.kind === "note" && routeRef.current.id === id) {
        applyRoute({ kind: "list" });
      }
      setNotice({ message: "Note deleted — deletion queued for sync.", isError: false });
    } catch (err) {
      setNotice({ message: errorMessage(err), isError: true });
    } finally {
      setDeleting(false);
    }
  };

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      const mod = event.metaKey || event.ctrlKey;
      const dialogOpen = document.querySelector('[role="dialog"]') !== null;
      if (mod && !event.altKey && event.key.toLowerCase() === "s") {
        if (routeRef.current.kind === "note" && controllerRef.current && !dialogOpen) {
          event.preventDefault();
          if (controllerRef.current.isDirty()) void controllerRef.current.save();
        }
        return;
      }
      if (mod && event.key === "Enter") {
        if (routeRef.current.kind === "note" && controllerRef.current && !dialogOpen) {
          event.preventDefault();
          controllerRef.current.toggleMode();
        }
        return;
      }
      if (event.key === "/" && !mod && !event.altKey) {
        if (dialogOpen) return;
        const active = document.activeElement as HTMLElement | null;
        if (active) {
          const tag = active.tagName;
          if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || active.isContentEditable) return;
        }
        const search = document.getElementById("note-search") as HTMLInputElement | null;
        if (search && search.offsetParent !== null) {
          event.preventDefault();
          search.focus();
          search.select();
        }
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, []);

  const routeNote = snapshot.notes.find((n) => route.kind === "note" && n.id === route.id);
  const routeMeta = route.kind === "note" ? snapshot.metaByNote[route.id] ?? null : null;

  let content: ReactNode;
  if (!snapshot.ready) {
    content = (
      <div className="centered-screen">
        <p role="status">Loading Markdown City Web…</p>
      </div>
    );
  } else if (snapshot.locked) {
    content = <LockScreen client={client} snapshot={snapshot} />;
  } else if (!snapshot.hasIdentity) {
    content = (
      <div className="centered-screen">
        <p role="status">Preparing your identity…</p>
      </div>
    );
  } else {
    const routeClass =
      route.kind === "note" ? "route-note" : route.kind === "settings" ? "route-settings" : "route-list";
    content = (
      <div className={"app-shell " + routeClass}>
        <NotesSidebar
          snapshot={snapshot}
          route={route}
          online={online}
          syncing={syncing}
          syncError={syncError}
          onSync={() => void startSync()}
          searchRef={searchRef}
          onOpenNote={(id) => handleOpenNote(id)}
          onNewNote={handleNewNote}
          onOpenSettings={openSettings}
          onOpenSyncDetails={() => setSyncDetailsOpen(true)}
          onOpenShortcuts={() => setShortcutsOpen(true)}
          onSignIn={() => setSignInOpen(true)}
        />
        <main className="main-pane" id="main-pane" aria-busy={syncing || undefined}>
          {route.kind === "note" &&
            (!routeNote && identityChanging ? (
              <section className="note-pane" aria-label="Note">
                <SyncingPane />
              </section>
            ) : (
              <NotePane
                key={route.id}
                client={client}
                noteId={route.id}
                note={routeNote}
                meta={routeMeta}
                identityNpub={snapshot.npub}
                writeRelays={snapshot.relayEntries.filter((entry) => entry.write).map((entry) => entry.url)}
                mediaServers={snapshot.mediaServers}
                startInEdit={startEditId === route.id}
                onBack={() => go({ kind: "list" })}
                onOpenNote={handleOpenNote}
                onRequestDelete={() => setDeleteTargetId(route.id)}
                onOpenHistory={() => setHistoryNoteId(route.id)}
                onDirtyChange={onDraftDirty}
                controllerRef={controllerRef}
                onStatus={onStatus}
              />
            ))}
          {route.kind === "settings" && (
            <SettingsView
              client={client}
              snapshot={snapshot}
              themePref={themePref}
              onThemeChange={handleThemeChange}
              onOpenSyncDetails={() => setSyncDetailsOpen(true)}
              onStatus={onStatus}
              onIdentityImported={handleIdentityImported}
              onImportingChange={handleImportStateChange}
              onBack={() => {
                const target = settingsReturnRef.current;
                if (target.kind === "note" && !snapshotRef.current.notes.some((n) => n.id === target.id)) {
                  go({ kind: "list" });
                } else {
                  go(target);
                }
              }}
            />
          )}
          {route.kind === "list" &&
            (syncing ? (
              <SyncingPane desktopOnly />
            ) : (
              <div className="empty-pane desktop-only">
                <h2>Select a note</h2>
                <p>
                  Choose a note from the list or create a new one. Everything is stored locally until you press Sync.
                </p>
              </div>
            ))}
        </main>

        {syncDetailsOpen && <SyncDetails client={client} snapshot={snapshot} onClose={() => setSyncDetailsOpen(false)} />}

        {signInOpen && (
          <SignInDialog
            client={client}
            snapshot={snapshot}
            onClose={() => setSignInOpen(false)}
            onStatus={onStatus}
            onImported={handleIdentityImported}
            onImportingChange={handleImportStateChange}
          />
        )}

        {shortcutsOpen && (
          <Modal title="Keyboard shortcuts" onClose={() => setShortcutsOpen(false)}>
            <ul className="shortcut-list">
              <li>
                <kbd>/</kbd> Focus search (when not typing in a field)
              </li>
              <li>
                <kbd>Ctrl</kbd> / <kbd>Cmd</kbd> + <kbd>S</kbd> Save draft
              </li>
              <li>
                <kbd>Ctrl</kbd> / <kbd>Cmd</kbd> + <kbd>Enter</kbd> Toggle Reading / Edit
              </li>
            </ul>
            <div className="button-row modal-actions">
              <button type="button" className="btn" onClick={() => setShortcutsOpen(false)}>
                Close
              </button>
            </div>
          </Modal>
        )}

        {historyNoteId && (
          <HistoryDialog
            client={client}
            noteId={historyNoteId}
            canRestore={!draftDirty}
            onClose={() => setHistoryNoteId(null)}
            onRestored={() => setNotice({ message: "Previous version restored as a new edit.", isError: false })}
          />
        )}

        {deleteTargetId && (
          <ConfirmDialog
            title="Delete note?"
            confirmLabel="Delete note"
            danger
            busy={deleting}
            onCancel={() => {
              if (!deleting) setDeleteTargetId(null);
            }}
            onConfirm={() => void confirmDelete()}
          >
            <p>
              Delete “{deleteTargetTitle}”? This queues a deletion (tombstone) that removes the note on your other
              browsers or devices after they Sync. It cannot be undone in the web app.
            </p>
            {draftDirty && <p className="warning-text">Your unsaved changes to this note will be lost.</p>}
          </ConfirmDialog>
        )}

        {guard && (
          <Modal
            title="Unsaved changes"
            onClose={() => {
              if (!guardBusy) setGuard(null);
            }}
          >
            <p>
              {guard.type === "new"
                ? "You have unsaved changes. Save them before creating a new note?"
                : "You have unsaved changes. Save them before leaving this note?"}
            </p>
            <div className="button-row modal-actions">
              <button type="button" className="btn" onClick={() => setGuard(null)} disabled={guardBusy}>
                Cancel
              </button>
              <button type="button" className="btn" onClick={handleGuardDiscard} disabled={guardBusy}>
                Discard changes
              </button>
              <button
                type="button"
                className="btn btn-primary"
                onClick={() => void handleGuardSave()}
                disabled={guardBusy}
              >
                {guardBusy ? "Saving…" : "Save changes"}
              </button>
            </div>
          </Modal>
        )}
      </div>
    );
  }

  return (
    <div className="app-root">
      {pwa.needRefresh && (
        <div className="pwa-banner" role="status" aria-live="polite">
          <span>New version available — Reload to update.</span>
          <div className="button-row">
            <button type="button" className="btn btn-primary btn-small" onClick={() => void reloadForUpdate()}>
              Reload
            </button>
            <button type="button" className="btn btn-small" onClick={dismissUpdate}>
              Later
            </button>
          </div>
        </div>
      )}
      {notice && (
        <div
          className={"global-notice" + (notice.isError ? " notice-error" : "")}
          role={notice.isError ? "alert" : "status"}
          aria-live={notice.isError ? "assertive" : "polite"}
        >
          {notice.message}
        </div>
      )}
      {content}
    </div>
  );
}
