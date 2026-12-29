import { useCallback, useEffect, useState } from "react";
import type { ChangeEvent, FormEvent } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import { formatBytes, getStorageStatus, requestPersist, type StorageStatus } from "../storage";
import type { WorkerClient } from "../../worker/client";
import { ConfirmDialog } from "./ConfirmDialog";
import { Modal } from "./Modal";

interface StorageSettingsProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  onStatus: (message: string, isError?: boolean) => void;
}

interface BackupImportResult {
  importedOps: number;
  importedMeta: number;
  importedOutbox: number;
  backupHadIdentity: boolean;
  identityRestored: boolean;
  identityReplaced: boolean;
}

export function StorageSettings({ client, snapshot, onStatus }: StorageSettingsProps) {
  const [storage, setStorage] = useState<StorageStatus | null>(null);
  const [persistNote, setPersistNote] = useState("");
  const [storageError, setStorageError] = useState("");

  const [backupPass, setBackupPass] = useState("");
  const [backupConfirm, setBackupConfirm] = useState("");
  const [includeIdentity, setIncludeIdentity] = useState(false);
  const [exportBusy, setExportBusy] = useState(false);
  const [exportError, setExportError] = useState("");
  const [exportStatus, setExportStatus] = useState("");

  const [importContent, setImportContent] = useState("");
  const [importPass, setImportPass] = useState("");
  const [restoreIdentity, setRestoreIdentity] = useState(false);
  const [importBusy, setImportBusy] = useState(false);
  const [importError, setImportError] = useState("");
  const [importStatus, setImportStatus] = useState("");
  const [confirmImport, setConfirmImport] = useState(false);

  const [clearOpen, setClearOpen] = useState(false);
  const [clearText, setClearText] = useState("");
  const [clearBusy, setClearBusy] = useState(false);
  const [clearError, setClearError] = useState("");

  const refreshStorage = useCallback(async () => {
    try {
      const status = await getStorageStatus();
      setStorage(status);
    } catch {
      setStorage(null);
    }
  }, []);

  useEffect(() => {
    void refreshStorage();
  }, [refreshStorage]);

  const askPersist = async () => {
    setStorageError("");
    try {
      const result = await requestPersist();
      await refreshStorage();
      if (result === null) setPersistNote("Persistent storage is not supported in this browser.");
      else if (result) setPersistNote("Persistent storage granted for this site.");
      else setPersistNote("Persistent storage was not granted. The browser may evict local data under storage pressure — keep backups.");
    } catch {
      setStorageError("Could not request persistent storage.");
    }
  };

  const exportBackup = async (event: FormEvent) => {
    event.preventDefault();
    setExportError("");
    setExportStatus("");
    if (backupPass.length < 8) {
      setExportError("Use a backup passphrase of at least 8 characters.");
      return;
    }
    if (backupPass !== backupConfirm) {
      setExportError("Backup passphrases do not match.");
      return;
    }
    setExportBusy(true);
    try {
      const result = await client.call<{ fileName: string; content: string }>("exportBackup", {
        passphrase: backupPass,
        includeIdentity,
      });
      const blob = new Blob([result.content], { type: "application/json" });
      const url = URL.createObjectURL(blob);
      const link = document.createElement("a");
      link.href = url;
      link.download = result.fileName;
      link.rel = "noopener";
      document.body.appendChild(link);
      link.click();
      link.remove();
      window.setTimeout(() => URL.revokeObjectURL(url), 2000);
      setBackupPass("");
      setBackupConfirm("");
      setExportStatus("Backup exported as " + result.fileName + ".");
      onStatus("Encrypted backup exported.");
    } catch (err) {
      const message = errorMessage(err);
      setExportError(message);
      onStatus(message, true);
    } finally {
      setExportBusy(false);
    }
  };

  const onFileChange = async (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files && event.target.files[0];
    if (!file) return;
    setImportError("");
    try {
      const text = await file.text();
      setImportContent(text);
    } catch {
      setImportError("Could not read the selected backup file.");
    }
  };

  const requestImport = (event: FormEvent) => {
    event.preventDefault();
    setImportError("");
    setImportStatus("");
    if (!importContent.trim()) {
      setImportError("Choose a backup file or paste the backup content.");
      return;
    }
    if (!importPass) {
      setImportError("Enter the backup passphrase.");
      return;
    }
    setConfirmImport(true);
  };

  const doImport = async () => {
    setImportBusy(true);
    setImportError("");
    try {
      const result = await client.call<BackupImportResult>("importBackup", {
        content: importContent,
        passphrase: importPass,
        restoreIdentity,
      });
      let message =
        "Imported " +
        result.importedOps +
        " operations, " +
        result.importedMeta +
        " metadata rows, and " +
        result.importedOutbox +
        " pending wraps.";
      if (result.backupHadIdentity) {
        if (result.identityRestored) {
          message += result.identityReplaced
            ? " Identity restored from backup and replaced the previous identity."
            : " Identity restored from backup.";
        } else {
          message += " The backup included an identity key, but it was not restored (enable the restore option to restore it).";
        }
      }
      setImportStatus(message);
      setImportPass("");
      setImportContent("");
      setConfirmImport(false);
      onStatus(message);
    } catch (err) {
      const message = errorMessage(err);
      setImportError(message);
      onStatus(message, true);
    } finally {
      setImportBusy(false);
    }
  };

  const doClear = async () => {
    if (clearText !== "DELETE") return;
    setClearBusy(true);
    setClearError("");
    try {
      await client.call("clearLocalData");
      setClearOpen(false);
      setClearText("");
      onStatus("All local data cleared. A new identity and sample note were created in this browser.");
    } catch (err) {
      const message = errorMessage(err);
      setClearError(message);
    } finally {
      setClearBusy(false);
    }
  };

  return (
    <section className="settings-section" aria-label="Storage and backup">
      <h2>Storage &amp; backup</h2>
      <p className="hint">
        Notes, history, settings, and the identity key live in this browser's IndexedDB. Clearing site data erases
        local notes and the identity. Only notes that were published as encrypted wraps can be recovered from relays
        with the same secret key; unpublished notes need an exported backup. Installed home-screen apps on iOS keep
        storage separate from Safari tabs — pick one and stay in it.
      </p>

      <div className="storage-block">
        <h3>Browser storage</h3>
        {storage ? (
          <p className="meta-line">
            Persistent storage:{" "}
            {storage.persistSupported
              ? storage.persisted
                ? "granted"
                : "not granted"
              : "not supported"}
            {storage.usage !== null && storage.quota !== null
              ? " · using " + formatBytes(storage.usage) + " of " + formatBytes(storage.quota) + " available"
              : storage.usage !== null
                ? " · using " + formatBytes(storage.usage)
                : ""}
          </p>
        ) : (
          <p className="meta-line">Storage estimate unavailable in this browser.</p>
        )}
        <div className="button-row">
          <button type="button" className="btn" onClick={() => void askPersist()}>
            Request persistent storage
          </button>
        </div>
        {persistNote && (
          <p className="hint" role="status" aria-live="polite">
            {persistNote}
          </p>
        )}
        {storageError && (
          <p className="error" role="alert">
            {storageError}
          </p>
        )}
      </div>

      <form className="storage-block" onSubmit={exportBackup}>
        <h3>Export encrypted backup</h3>
        <p className="hint">
          Anyone with the backup file and passphrase can read all notes in it. Including the identity secret key is
          optional and riskier — it lets the backup restore your identity too.
        </p>
        <label htmlFor="backup-pass">Backup passphrase (at least 8 characters)</label>
        <input
          id="backup-pass"
          type="password"
          autoComplete="new-password"
          value={backupPass}
          onChange={(ev) => setBackupPass(ev.target.value)}
        />
        <label htmlFor="backup-pass-confirm">Confirm backup passphrase</label>
        <input
          id="backup-pass-confirm"
          type="password"
          autoComplete="new-password"
          value={backupConfirm}
          onChange={(ev) => setBackupConfirm(ev.target.value)}
        />
        <label className="checkbox-row">
          <input
            type="checkbox"
            checked={includeIdentity}
            onChange={(ev) => setIncludeIdentity(ev.target.checked)}
          />
          <span>Include my identity secret key in the backup (riskier)</span>
        </label>
        <div className="button-row">
          <button type="submit" className="btn btn-primary" disabled={exportBusy}>
            {exportBusy ? "Exporting…" : "Export backup"}
          </button>
        </div>
        {exportError && (
          <p className="error" role="alert">
            {exportError}
          </p>
        )}
        {exportStatus && (
          <p className="hint" role="status">
            {exportStatus}
          </p>
        )}
      </form>

      <form className="storage-block" onSubmit={requestImport}>
        <h3>Import encrypted backup</h3>
        <p className="hint">
          Importing merges operations from the backup into local data using last-write-wins; local versions can be
          replaced. The file is decrypted only inside the background worker.
        </p>
        <label htmlFor="backup-file">Backup file</label>
        <input id="backup-file" type="file" accept="application/json,.json" onChange={(ev) => void onFileChange(ev)} />
        <label htmlFor="backup-content">Or paste backup content</label>
        <textarea
          id="backup-content"
          rows={3}
          value={importContent}
          onChange={(ev) => setImportContent(ev.target.value)}
          spellCheck={false}
        />
        <label htmlFor="import-backup-pass">Backup passphrase</label>
        <input
          id="import-backup-pass"
          type="password"
          autoComplete="current-password"
          value={importPass}
          onChange={(ev) => setImportPass(ev.target.value)}
        />
        <label className="checkbox-row">
          <input
            type="checkbox"
            checked={restoreIdentity}
            onChange={(ev) => setRestoreIdentity(ev.target.checked)}
          />
          <span>Restore identity from this backup (requires passphrase lock to be disabled)</span>
        </label>
        <div className="button-row">
          <button type="submit" className="btn btn-primary" disabled={importBusy}>
            {importBusy ? "Importing…" : "Import backup"}
          </button>
        </div>
        {importError && (
          <p className="error" role="alert">
            {importError}
          </p>
        )}
        {importStatus && (
          <p className="hint" role="status">
            {importStatus}
          </p>
        )}
      </form>

      <div className="storage-block danger-zone">
        <h3>Clear local data</h3>
        <p className="hint">
          Permanently deletes all local notes, history, pending wraps, relay settings, and the identity key from this
          browser. This cannot be undone unless you exported the secret key or a backup, or your notes were published
          and can be recovered from relays with the same secret key.
        </p>
        <div className="button-row">
          <button type="button" className="btn btn-danger" onClick={() => setClearOpen(true)}>
            Clear local data
          </button>
        </div>
      </div>

      {confirmImport && (
        <ConfirmDialog
          title="Import backup?"
          confirmLabel="Import backup"
          busy={importBusy}
          onCancel={() => {
            if (!importBusy) setConfirmImport(false);
          }}
          onConfirm={() => void doImport()}
        >
          <p>
            Importing merges the backup's operations, metadata, and pending wraps into this browser. Existing local
            versions can be replaced according to last-write-wins ordering.
            {restoreIdentity ? " The backup identity will replace the current identity if the backup contains one." : ""}
          </p>
          {importError && (
            <p className="error" role="alert">
              {importError}
            </p>
          )}
        </ConfirmDialog>
      )}

      {clearOpen && (
        <Modal
          title="Clear local data"
          onClose={() => {
            if (!clearBusy) setClearOpen(false);
          }}
        >
          <p className="warning-text">
            This permanently deletes every note, version history, pending wrap, relay list setting, backup setting, and
            the identity secret key from this browser. {snapshot.notes.length} note
            {snapshot.notes.length === 1 ? "" : "s"} and {snapshot.pendingCount} pending wrap
            {snapshot.pendingCount === 1 ? "" : "s"} will be lost locally.
          </p>
          <p className="hint">
            Recovery is only possible with your exported secret key or a backup that includes it, and only notes that
            were published to relays can be fetched again.
          </p>
          <label htmlFor="clear-confirm-input">Type DELETE to confirm</label>
          <input
            id="clear-confirm-input"
            value={clearText}
            onChange={(ev) => setClearText(ev.target.value)}
            autoComplete="off"
            spellCheck={false}
          />
          {clearError && (
            <p className="error" role="alert">
              {clearError}
            </p>
          )}
          <div className="button-row modal-actions">
            <button type="button" className="btn" onClick={() => setClearOpen(false)} disabled={clearBusy}>
              Cancel
            </button>
            <button
              type="button"
              className="btn btn-danger"
              onClick={() => void doClear()}
              disabled={clearText !== "DELETE" || clearBusy}
            >
              {clearBusy ? "Clearing…" : "Clear local data"}
            </button>
          </div>
        </Modal>
      )}
    </section>
  );
}
