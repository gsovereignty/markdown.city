import { useCallback, useEffect, useRef, useState } from "react";
import type { MutableRefObject } from "react";
import type { Note, Sidecar } from "../../core/types";
import { errorMessage } from "../../core/errors";
import { parseCommaTags } from "../../core/model/search";
import { displayTitle } from "../../core/model/title";
import { MAX_BLOB_BYTES, normalizeImageMime, type AllowedImageMime } from "../../core/public/blossom";
import type { UploadedImage } from "../../core/public/publish";
import type { WorkerClient } from "../../worker/client";
import type { DraftController } from "../types";
import { MarkdownSourceEditor, type MarkdownSourceEditorHandle } from "./MarkdownSourceEditor";
import { MarkdownView } from "./MarkdownView";
import { PublishNoteDialog } from "./PublishNoteDialog";

export interface OpenNoteOptions {
  startInEdit?: boolean;
  skipGuard?: boolean;
}

interface NotePaneProps {
  client: WorkerClient;
  noteId: string;
  note: Note | undefined;
  meta: Sidecar | null | undefined;
  identityNpub: string;
  writeRelays: string[];
  mediaServers: string[];
  startInEdit: boolean;
  onBack: () => void;
  onOpenNote: (id: string, options?: OpenNoteOptions) => void;
  onRequestDelete: () => void;
  onOpenHistory: () => void;
  onDirtyChange: (dirty: boolean) => void;
  controllerRef: MutableRefObject<DraftController | null>;
  onStatus: (message: string, isError?: boolean) => void;
}

function imageMimeForFile(file: File): AllowedImageMime | null {
  const declared = normalizeImageMime(file.type);
  if (declared) return declared;
  const name = file.name.toLowerCase();
  if (name.endsWith(".png")) return "image/png";
  if (name.endsWith(".jpg") || name.endsWith(".jpeg")) return "image/jpeg";
  if (name.endsWith(".webp")) return "image/webp";
  if (name.endsWith(".gif")) return "image/gif";
  if (name.endsWith(".avif")) return "image/avif";
  return null;
}

function altTextForFile(file: File): string {
  const base = (file.name || "image").replace(/\.[^.]+$/, "").replace(/[\[\]\r\n]/g, " ").trim();
  return base || "image";
}

function sameTags(a: string[], b: string[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

export function NotePane({
  client,
  noteId,
  note,
  meta,
  identityNpub,
  writeRelays,
  mediaServers,
  startInEdit,
  onBack,
  onOpenNote,
  onRequestDelete,
  onOpenHistory,
  onDirtyChange,
  controllerRef,
  onStatus,
}: NotePaneProps) {
  const everHadNote = useRef(!!note);
  if (note) everHadNote.current = true;

  const [body, setBody] = useState(note?.body ?? "");
  const [tagsText, setTagsText] = useState(note ? note.tags.join(", ") : "");
  const [base, setBase] = useState<{ body: string; tags: string[] }>(() => ({
    body: note?.body ?? "",
    tags: note?.tags ?? [],
  }));
  const [mode, setMode] = useState<"read" | "edit">(() => (startInEdit || !note ? "edit" : "read"));
  const [showPreview, setShowPreview] = useState(false);
  const [showPublish, setShowPublish] = useState(false);
  const [saving, setSaving] = useState(false);
  const [uploading, setUploading] = useState(false);
  const [status, setStatus] = useState("");
  const [error, setError] = useState("");
  const editorRef = useRef<MarkdownSourceEditorHandle>(null);
  const fileInputRef = useRef<HTMLInputElement>(null);
  const uploadingRef = useRef(false);
  const shouldFocusRef = useRef(startInEdit);

  const parsedTags = parseCommaTags(tagsText);
  const dirty = body !== base.body || !sameTags(parsedTags, base.tags);
  const dirtyRef = useRef(dirty);
  dirtyRef.current = dirty;

  const noteMissing = !note;
  const remoteChanged = dirty && !!note && (note.body !== base.body || !sameTags(note.tags, base.tags));
  const remoteDeleted = dirty && noteMissing;

  useEffect(() => {
    onDirtyChange(dirty);
  }, [dirty, onDirtyChange]);

  // Keep the draft in sync with remote changes only while it is clean. Skip the
  // initial mount run so a fast keystroke right after opening a note can never
  // be overwritten by the initial note state.
  const didMountSyncRef = useRef(false);
  useEffect(() => {
    if (!didMountSyncRef.current) {
      didMountSyncRef.current = true;
      return;
    }
    if (!note || dirtyRef.current) return;
    setBody(note.body);
    setTagsText(note.tags.join(", "));
    setBase({ body: note.body, tags: [...note.tags] });
  }, [note?.updated_at, note?.body, note?.tags]);

  useEffect(() => {
    if (mode !== "edit") return;
    if (!shouldFocusRef.current) return;
    shouldFocusRef.current = false;
    const editor = editorRef.current;
    if (editor) editor.focusEnd();
  }, [mode]);

  const resetFromNote = useCallback(() => {
    if (!note) {
      setStatus("");
      setError("");
      return;
    }
    setBody(note.body);
    setTagsText(note.tags.join(", "));
    setBase({ body: note.body, tags: [...note.tags] });
    setError("");
    setStatus("Draft discarded. Loaded the latest saved version.");
  }, [note]);

  const discard = useCallback(() => {
    if (note) {
      resetFromNote();
    } else {
      onDirtyChange(false);
    }
  }, [note, resetFromNote, onDirtyChange]);

  const save = useCallback(async (): Promise<boolean> => {
    if (saving) return false;
    if (!body.trim() && !note && parsedTags.length === 0) {
      // Still allow saving an empty draft as new only if user explicitly asks; saveNote on existing works.
    }
    setSaving(true);
    setStatus("");
    setError("");
    try {
      const tags = parseCommaTags(tagsText);
      const currentBody = body;
      if (!note) {
        const created = await client.call<Note>("saveDraftAsNew", { body: currentBody, tags });
        setBody(created.body);
        setTagsText(created.tags.join(", "));
        setBase({ body: created.body, tags: [...created.tags] });
        setStatus("Saved as a new note — queued for sync.");
        onStatus("Saved as a new note — queued for sync.");
        onDirtyChange(false);
        onOpenNote(created.id, { startInEdit: true, skipGuard: true });
        return true;
      }
      const saved = await client.call<Note>("saveNote", { id: note.id, body: currentBody, tags });
      setBody(saved.body);
      setTagsText(saved.tags.join(", "));
      setBase({ body: saved.body, tags: [...saved.tags] });
      setStatus("Saved locally — queued for sync.");
      onStatus("Saved locally — queued for sync.");
      onDirtyChange(false);
      return true;
    } catch (err) {
      const message = errorMessage(err);
      setError(message);
      onStatus(message, true);
      return false;
    } finally {
      setSaving(false);
    }
  }, [body, tagsText, note, saving, client, onStatus, onDirtyChange, onOpenNote]);

  const uploadImage = useCallback(
    async (file: File) => {
      if (uploadingRef.current) return;
      if (mediaServers.length === 0) {
        const message = "Add a Blossom server in Settings → Media servers before uploading images.";
        setError(message);
        setStatus("");
        onStatus(message, true);
        return;
      }
      const mime = imageMimeForFile(file);
      if (!mime) {
        const message = "Unsupported image type. Use PNG, JPEG, WebP, GIF, or AVIF.";
        setError(message);
        setStatus("");
        onStatus(message, true);
        return;
      }
      if (file.size === 0) {
        const message = "The image file is empty.";
        setError(message);
        setStatus("");
        onStatus(message, true);
        return;
      }
      if (file.size > MAX_BLOB_BYTES) {
        const message = "The image is larger than the 20 MiB limit.";
        setError(message);
        setStatus("");
        onStatus(message, true);
        return;
      }
      uploadingRef.current = true;
      setUploading(true);
      setError("");
      setStatus("Uploading image…");
      try {
        const bytes = new Uint8Array(await file.arrayBuffer());
        const uploaded = await client.call<UploadedImage>("uploadPublicImage", {
          bytes,
          mime,
          filename: file.name || undefined,
        });
        const markdown = "![" + altTextForFile(file) + "](" + uploaded.url + ")";
        editorRef.current?.insertText(markdown);
        const message = "Image uploaded to " + uploaded.server + " and inserted into the draft.";
        setStatus(message);
        onStatus(message, false);
      } catch (err) {
        const message = errorMessage(err);
        setError(message);
        setStatus("");
        onStatus(message, true);
      } finally {
        uploadingRef.current = false;
        setUploading(false);
      }
    },
    [client, mediaServers.length, onStatus],
  );

  const openPublish = useCallback(() => {
    if (!note || saving) return;
    if (dirty) {
      const message = "Save your changes before publishing.";
      setError(message);
      setStatus("");
      onStatus(message, true);
      return;
    }
    setError("");
    setStatus("");
    setShowPublish(true);
  }, [note, saving, dirty, onStatus]);

  const toggleMode = useCallback(() => {
    setMode((m) => {
      if (m === "read") shouldFocusRef.current = true;
      return m === "read" ? "edit" : "read";
    });
  }, []);

  useEffect(() => {
    controllerRef.current = {
      save,
      discard,
      toggleMode,
      isDirty: () => dirtyRef.current,
    };
  });

  useEffect(() => {
    return () => {
      controllerRef.current = null;
      onDirtyChange(false);
    };
  }, [controllerRef, onDirtyChange, noteId]);

  const onBannerDiscard = () => {
    if (note) {
      resetFromNote();
    } else {
      onDirtyChange(false);
      onBack();
    }
  };

  if (!everHadNote.current && !note) {
    return (
      <section className="note-pane" aria-label="Note">
        <div className="note-topbar">
          <button type="button" className="btn mobile-only" onClick={onBack}>
            ← Notes
          </button>
          <h2>Note</h2>
        </div>
        <div className="empty-pane">
          <p>This note could not be found. It may have been deleted.</p>
          <button type="button" className="btn btn-primary" onClick={onBack}>
            Back to notes
          </button>
        </div>
      </section>
    );
  }

  if (!note && !dirty) {
    return (
      <section className="note-pane" aria-label="Note">
        <div className="note-topbar">
          <button type="button" className="btn mobile-only" onClick={onBack}>
            ← Notes
          </button>
          <h2>Note deleted</h2>
        </div>
        <div className="empty-pane">
          <p>This note was deleted. You can create a new note to keep writing.</p>
          <button type="button" className="btn btn-primary" onClick={onBack}>
            Back to notes
          </button>
        </div>
      </section>
    );
  }

  const title = displayTitle(body, note?.title ?? "");

  return (
    <section className="note-pane" aria-label="Note">
      <div className="note-topbar">
        <button type="button" className="btn mobile-only" onClick={onBack} aria-label="Back to notes">
          ← Notes
        </button>
        <h2 className="note-heading">{title}</h2>
        <div className="note-actions">
          <button type="button" className="btn" onClick={toggleMode} aria-label={mode === "read" ? "Edit note" : "Reading mode"}>
            {mode === "read" ? "Edit" : "Reading"}
          </button>
          <button
            type="button"
            className="btn btn-primary"
            onClick={() => void save()}
            disabled={!dirty || saving}
            aria-label="Save note"
          >
            {saving ? "Saving…" : "Save"}
          </button>
          {note && (
            <>
              <button
                type="button"
                className="btn"
                onClick={openPublish}
                disabled={saving}
                aria-label="Publish note publicly"
                title="Publish this note publicly"
              >
                Publish…
              </button>
              <button type="button" className="btn" onClick={onOpenHistory}>
                History
              </button>
              <button type="button" className="btn btn-danger" onClick={onRequestDelete}>
                Delete
              </button>
            </>
          )}
        </div>
      </div>

      <div className="note-subbar">
        {dirty ? (
          <span className="dirty-indicator" role="status">
            ● Unsaved changes
          </span>
        ) : (
          <span className="saved-indicator" role="status">
            Saved locally
          </span>
        )}
        {note && <span className="meta-line">Updated {relativeTime(note.updated_at)}</span>}
      </div>

      {remoteChanged && (
        <div className="banner warn" role="status">
          <div>
            <strong>This note changed on another device or browser while you were editing.</strong>
            <p>Your draft has not been overwritten. Save your draft as a newer edit, or discard it and reload the other device's version.</p>
          </div>
          <div className="button-row">
            <button type="button" className="btn btn-primary" onClick={() => void save()} disabled={saving}>
              Save draft
            </button>
            <button type="button" className="btn" onClick={onBannerDiscard}>
              Discard draft
            </button>
          </div>
        </div>
      )}

      {remoteDeleted && (
        <div className="banner danger" role="status">
          <div>
            <strong>This note was deleted on another device or browser while you were editing.</strong>
            <p>Your draft is still here. Save it as a new note, or discard it.</p>
          </div>
          <div className="button-row">
            <button type="button" className="btn btn-primary" onClick={() => void save()} disabled={saving}>
              Save as new note
            </button>
            <button type="button" className="btn" onClick={onBannerDiscard}>
              Discard draft
            </button>
          </div>
        </div>
      )}

      {(error || status) && (
        <div className="pane-messages" aria-live="polite">
          {error && (
            <p className="error" role="alert">
              {error}
            </p>
          )}
          {status && !error && <p className="hint">{status}</p>}
        </div>
      )}

      {mode === "edit" ? (
        <div className="editor">
          <MarkdownSourceEditor
            id="note-body"
            ref={editorRef}
            value={body}
            onChange={setBody}
            ariaLabel="Markdown body"
            placeholder="Write in Markdown…"
            onImageFile={(file) => void uploadImage(file)}
          />
          <div className="editor-meta">
            <label htmlFor="note-tags">Tags (comma separated)</label>
            <input
              id="note-tags"
              className="tags-input"
              aria-label="Tags (comma separated)"
              placeholder="e.g. work, ideas"
              value={tagsText}
              onChange={(ev) => setTagsText(ev.target.value)}
            />
          </div>
          <div className="button-row editor-image-bar">
            <input
              ref={fileInputRef}
              type="file"
              accept="image/png,image/jpeg,image/webp,image/gif,image/avif"
              className="visually-hidden"
              onChange={(ev) => {
                const file = ev.target.files?.[0];
                ev.target.value = "";
                if (file) void uploadImage(file);
              }}
              tabIndex={-1}
              aria-hidden="true"
            />
            <button
              type="button"
              className="btn btn-small"
              onClick={() => fileInputRef.current?.click()}
              disabled={uploading || mediaServers.length === 0}
              title={mediaServers.length === 0 ? "Add a Blossom server in Settings first" : "Upload an image and insert Markdown"}
            >
              {uploading ? "Uploading…" : "Insert image"}
            </button>
            <button type="button" className="btn btn-small" onClick={() => setShowPreview((v) => !v)}>
              {showPreview ? "Hide preview" : "Preview draft"}
            </button>
            <span className="hint">
              {mediaServers.length === 0
                ? "Add a Blossom server in Settings → Media servers to upload images."
                : "PNG, JPEG, WebP, GIF, or AVIF up to 20 MiB. Paste or drop an image into the editor."}
            </span>
          </div>
          {showPreview && (
            <section className="draft-preview" aria-label="Draft preview">
              <h3>Preview</h3>
              <MarkdownView source={body} />
            </section>
          )}
        </div>
      ) : (
        <div className="reader">
          {body.trim() ? <MarkdownView source={body} /> : <p className="hint">(Empty note)</p>}
        </div>
      )}

      {meta && note && (
        <aside className="sidecar-card" aria-label="AI generated metadata">
          <h3>AI summary <span className="badge">machine-generated</span></h3>
          <p className="sidecar-summary">{meta.summary}</p>
          <h3>AI keywords <span className="badge">machine-generated</span></h3>
          <p className="sidecar-keywords">{meta.keywords.length > 0 ? meta.keywords.join(", ") : "(none)"}</p>
          <p className="meta-line">
            Model: {meta.model || "unknown"} · generated {relativeTime(meta.generated_at)}
          </p>
        </aside>
      )}

      {showPublish && note && (
        <PublishNoteDialog
          client={client}
          note={note}
          identityNpub={identityNpub}
          writeRelays={writeRelays}
          mediaServers={mediaServers}
          onClose={() => setShowPublish(false)}
          onStatus={(message, isError = false) => {
            onStatus(message, isError);
            if (isError) {
              setError(message);
            } else {
              setError("");
              setStatus(message);
            }
          }}
          onLoadPublished={(publishedBody, publishedTags) => {
            setBody(publishedBody);
            setTagsText(publishedTags.join(", "));
            setMode("edit");
            setShowPublish(false);
            setError("");
            const message = "Loaded the published version into the draft — save to keep it.";
            setStatus(message);
            onStatus(message, false);
          }}
        />
      )}
    </section>
  );
}

function relativeTime(timestamp: number): string {
  const diff = Math.max(0, Date.now() - timestamp);
  const sec = Math.floor(diff / 1000);
  if (sec < 60) return "just now";
  const min = Math.floor(sec / 60);
  if (min < 60) return min + "m ago";
  const hr = Math.floor(min / 60);
  if (hr < 24) return hr + "h ago";
  const day = Math.floor(hr / 24);
  if (day < 30) return day + "d ago";
  return new Date(timestamp).toLocaleDateString();
}
