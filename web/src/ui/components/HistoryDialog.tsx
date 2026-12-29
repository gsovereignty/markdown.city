import { useEffect, useState } from "react";
import type { Note, NoteVersion } from "../../core/types";
import { errorMessage } from "../../core/errors";
import type { WorkerClient } from "../../worker/client";
import { formatDateTime } from "../format";
import { displayTitle } from "../../core/model/title";
import { MarkdownView } from "./MarkdownView";
import { Modal } from "./Modal";

interface HistoryDialogProps {
  client: WorkerClient;
  noteId: string;
  canRestore: boolean;
  onClose: () => void;
  onRestored: (note: Note) => void;
}

export function HistoryDialog({ client, noteId, canRestore, onClose, onRestored }: HistoryDialogProps) {
  const [versions, setVersions] = useState<NoteVersion[] | null>(null);
  const [error, setError] = useState("");
  const [restoring, setRestoring] = useState<string | null>(null);
  const [status, setStatus] = useState("");

  useEffect(() => {
    let cancelled = false;
    setVersions(null);
    setError("");
    client
      .call<NoteVersion[]>("getHistory", { noteId })
      .then((rows) => {
        if (cancelled) return;
        const sorted = [...rows].sort((a, b) => b.timestamp - a.timestamp);
        setVersions(sorted);
      })
      .catch((err) => {
        if (!cancelled) setError(errorMessage(err));
      });
    return () => {
      cancelled = true;
    };
  }, [client, noteId]);

  const restore = async (version: NoteVersion, index: number) => {
    setRestoring(version.op_id);
    setError("");
    setStatus("");
    try {
      const note = await client.call<Note>("restoreHistory", {
        noteId,
        title: version.title,
        body: version.body,
        tags: version.tags,
      });
      onRestored(note);
      onClose();
    } catch (err) {
      setError(errorMessage(err));
    } finally {
      setRestoring(null);
    }
  };

  return (
    <Modal title="Note history" onClose={onClose} wide>
      {!canRestore && (
        <p className="hint" role="status">
          Save or discard your current draft before restoring an older version.
        </p>
      )}
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      {status && (
        <p className="hint" role="status">
          {status}
        </p>
      )}
      {versions === null && !error && <p className="hint">Loading history…</p>}
      {versions !== null && versions.length === 0 && <p className="hint">No history versions found for this note.</p>}
      {versions !== null && versions.length > 0 && (
        <ol className="history-list">
          {versions.map((version, index) => (
            <li key={version.op_id} className="history-version" data-testid={"history-version-" + index}>
              <div className="history-header">
                <div>
                  <strong>{displayTitle(version.body, version.title)}</strong>
                  <p className="meta-line">
                    {formatDateTime(version.timestamp)} · device {version.device.slice(0, 8)}
                  </p>
                </div>
                <button
                  type="button"
                  className="btn btn-primary"
                  disabled={!canRestore || restoring !== null}
                  onClick={() => restore(version, index)}
                >
                  {restoring === version.op_id ? "Restoring…" : "Restore"}
                </button>
              </div>
              <div className="history-preview">
                {version.body.trim() ? (
                  <MarkdownView source={version.body} />
                ) : (
                  <p className="hint">(Empty note body)</p>
                )}
              </div>
              {version.tags.length > 0 && (
                <p className="meta-line">Tags: {version.tags.join(", ")}</p>
              )}
            </li>
          ))}
        </ol>
      )}
      <div className="button-row modal-actions">
        <button type="button" className="btn" onClick={onClose}>
          Close
        </button>
      </div>
    </Modal>
  );
}
