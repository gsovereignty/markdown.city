import { Modal } from "./Modal";

interface KeepLocalNotesDialogProps {
  noteCount: number;
  busy: boolean;
  error?: string;
  onCancel: () => void;
  onDrop: () => void;
  onKeep: () => void;
}

export function KeepLocalNotesDialog({
  noteCount,
  busy,
  error,
  onCancel,
  onDrop,
  onKeep,
}: KeepLocalNotesDialogProps) {
  const noteWord = noteCount === 1 ? "note" : "notes";
  const theseNotes = noteCount === 1 ? "this note" : "these notes";
  const them = noteCount === 1 ? "it" : "them";
  const their = noteCount === 1 ? "its" : "their";
  return (
    <Modal
      title="Keep local notes?"
      onClose={() => {
        if (!busy) onCancel();
      }}
    >
      <div className="confirm-body">
        <p>
          This browser has {noteCount} local {noteWord} besides the example note. Signing in replaces this browser's
          identity with the new account.
        </p>
        <p>
          Do you want to keep {theseNotes} and send {them} to the new account?
        </p>
        <ul>
          <li>Keep notes: each note is saved as a new note in the new account and queued for sync.</li>
          <li>
            Drop notes: {theseNotes} and {their} unsynced changes are removed from this browser.
          </li>
        </ul>
        {error && (
          <p className="error" role="alert">
            {error}
          </p>
        )}
      </div>
      <div className="button-row modal-actions">
        <button type="button" className="btn" onClick={onCancel} disabled={busy}>
          Cancel
        </button>
        <button type="button" className="btn" onClick={onDrop} disabled={busy}>
          {busy ? "Signing in…" : "Drop notes and sign in"}
        </button>
        <button type="button" className="btn btn-primary" onClick={onKeep} disabled={busy}>
          {busy ? "Signing in…" : "Keep notes and sign in"}
        </button>
      </div>
    </Modal>
  );
}
