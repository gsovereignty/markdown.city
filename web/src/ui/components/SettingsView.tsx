import { useEffect, useState } from "react";
import type { AppSnapshot } from "../../core/app/types";
import { errorMessage } from "../../core/errors";
import type { ThemePref } from "../theme";
import { isIosSafari, promptInstall, useInstallState } from "../install";
import type { WorkerClient } from "../../worker/client";
import { IdentitySettings } from "./IdentitySettings";
import { MediaSettings } from "./MediaSettings";
import { RelaySettings } from "./RelaySettings";
import { StorageSettings } from "./StorageSettings";
import { VaultSettings } from "./VaultSettings";

interface SettingsViewProps {
  client: WorkerClient;
  snapshot: AppSnapshot;
  themePref: ThemePref;
  onThemeChange: (pref: ThemePref) => void;
  onBack: () => void;
  onStatus: (message: string, isError?: boolean) => void;
  onOpenSyncDetails: () => void;
  onIdentityImported: (snapshot: AppSnapshot) => void;
  onImportingChange: (importing: boolean) => void;
}

export function SettingsView({
  client,
  snapshot,
  themePref,
  onThemeChange,
  onBack,
  onStatus,
  onOpenSyncDetails,
  onIdentityImported,
  onImportingChange,
}: SettingsViewProps) {
  const install = useInstallState();
  const [metaBusy, setMetaBusy] = useState(false);
  const [metaChecked, setMetaChecked] = useState(snapshot.metaSharingEnabled);
  const [metaError, setMetaError] = useState("");
  const [installNote, setInstallNote] = useState("");

  useEffect(() => {
    setMetaChecked(snapshot.metaSharingEnabled);
  }, [snapshot.metaSharingEnabled]);

  const toggleMeta = async (enabled: boolean) => {
    setMetaChecked(enabled);
    setMetaBusy(true);
    setMetaError("");
    try {
      await client.call<AppSnapshot>("setMetaSharing", { enabled });
      onStatus(enabled ? "Metadata sharing enabled." : "Metadata sharing disabled.");
    } catch (err) {
      const message = errorMessage(err);
      setMetaChecked(!enabled);
      setMetaError(message);
      onStatus(message, true);
    } finally {
      setMetaBusy(false);
    }
  };

  const onInstall = async () => {
    const result = await promptInstall();
    if (result === "unavailable") {
      setInstallNote("Install prompt is not available in this browser. Use the browser menu's Install or Add to Home Screen option.");
    } else if (result === "dismissed") {
      setInstallNote("Install was dismissed. You can install later from the browser menu.");
    }
  };

  return (
    <section className="settings-screen" aria-label="Settings">
      <div className="note-topbar settings-topbar">
        <button type="button" className="btn" onClick={onBack} aria-label="Back from settings">
          ← Back
        </button>
        <h2>Settings</h2>
        <div className="button-row">
          <button type="button" className="btn" onClick={onOpenSyncDetails}>
            Sync details
          </button>
        </div>
      </div>

      <div className="settings-scroll">
        <IdentitySettings
          client={client}
          snapshot={snapshot}
          onStatus={onStatus}
          onImported={onIdentityImported}
          onImportingChange={onImportingChange}
        />

        <RelaySettings client={client} snapshot={snapshot} onStatus={onStatus} />

        <MediaSettings client={client} snapshot={snapshot} onStatus={onStatus} />

        <section className="settings-section" aria-label="Metadata sharing">
          <h2>AI metadata sharing (Note Summary Sidecars)</h2>
          <label className="checkbox-row">
            <input
              type="checkbox"
              checked={metaChecked}
              disabled={metaBusy}
              onChange={(ev) => void toggleMeta(ev.target.checked)}
            />
            <span>Allow publishing AI metadata sidecars (Note Summary Sidecars) during Sync</span>
          </label>
          <p className="hint">
            Off by default. Markdown City Web only displays and syncs sidecars; it never generates AI summaries or
            keywords itself. Displayed summaries are labelled machine-generated and shown as plain text.
          </p>
          {metaError && (
            <p className="error" role="alert">
              {metaError}
            </p>
          )}
        </section>

        <section className="settings-section" aria-label="Appearance and install">
          <h2>Appearance &amp; install</h2>
          <div className="form-stack">
            <label htmlFor="theme-select">Theme</label>
            <select id="theme-select" value={themePref} onChange={(ev) => onThemeChange(ev.target.value as ThemePref)}>
              <option value="system">System</option>
              <option value="light">Light</option>
              <option value="dark">Dark</option>
              <option value="eink">E-ink (high contrast)</option>
            </select>
          </div>
          <div className="install-block">
            <h3>Install app</h3>
            {install.installed ? (
              <p className="hint">Markdown City Web is running as an installed app.</p>
            ) : install.canInstall ? (
              <>
                <p className="hint">Install Markdown City Web for an app-like window and offline access.</p>
                <button type="button" className="btn" onClick={() => void onInstall()}>
                  Install app
                </button>
              </>
            ) : isIosSafari() ? (
              <p className="hint">
                On iPhone or iPad Safari, tap Share and choose Add to Home Screen. Installed home-screen apps keep
                storage separate from Safari tabs, so pick one and stay in it.
              </p>
            ) : (
              <p className="hint">
                Use your browser menu's Install app or Add to Home Screen option when available. The app is a static
                site and works offline after the first load.
              </p>
            )}
            {installNote && (
              <p className="hint" role="status">
                {installNote}
              </p>
            )}
          </div>
        </section>

        <StorageSettings client={client} snapshot={snapshot} onStatus={onStatus} />

        <VaultSettings client={client} snapshot={snapshot} onStatus={onStatus} />
      </div>
    </section>
  );
}
