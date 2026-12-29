import { readFileSync } from "node:fs";
import { test, expect } from "./fixtures";
import { identityFromPrivHex } from "../src/core/identity";
import { encodePairingPayload } from "../src/core/pairing";
import { entriesFromURLs } from "../src/core/relay";
import {
  closeSettings,
  createIdentity,
  createNote,
  deleteOpenNote,
  dumpIdb,
  installSyntheticQrCamera,
  openNote,
  openSettings,
} from "./helpers";

test("identity reveal, pairing QR/paste, relay validation, metadata toggle, theme, and passphrase lock", async ({
  page,
  staticServer,
}) => {
  await createIdentity(page, staticServer.url);
  await openSettings(page);

  const identitySection = page.locator('.settings-section[aria-label="Identity"]');
  await expect(identitySection.getByTestId("settings-masked-secret")).toBeVisible();
  await expect(identitySection).not.toContainText("nsec1");
  await identitySection.getByRole("button", { name: "Reveal", exact: true }).click();
  const secretEl = identitySection.getByTestId("settings-secret");
  await expect(secretEl).toBeVisible();
  const nsec = ((await secretEl.textContent()) ?? "").trim();
  expect(nsec).toMatch(/^nsec1/);
  const storageDump = await page.evaluate(() => JSON.stringify(localStorage) + JSON.stringify(sessionStorage) + location.href);
  expect(storageDump).not.toContain(nsec);
  await identitySection.getByRole("button", { name: "Hide", exact: true }).click();
  await expect(identitySection.getByTestId("settings-masked-secret")).toBeVisible();
  const bodyAfterHide = await page.evaluate(() => document.body.innerText);
  expect(bodyAfterHide).not.toContain(nsec);

  // Pairing QR show warning + rendered data URL image.
  await identitySection.getByRole("button", { name: "Show pairing QR" }).click();
  const qrDialog = page.getByRole("dialog", { name: "Pairing QR" });
  await expect(qrDialog).toBeVisible();
  await expect(qrDialog).toContainText("secret key");
  const qrImg = qrDialog.locator("img.qr-image");
  await expect(qrImg).toBeVisible({ timeout: 15000 });
  await expect(qrImg).toHaveAttribute("src", /^data:image\/png/);
  await qrDialog.getByRole("button", { name: "Close", exact: true }).click();
  await expect(qrDialog).toHaveCount(0);

  // Pairing payload paste import carries relay hints.
  const pairingPayload = encodePairingPayload(entriesFromURLs(["wss://relay.example.com"]), nsec);
  await identitySection.getByRole("button", { name: "Scan pairing QR with camera" }).click();
  const scanDialog = page.getByRole("dialog", { name: "Scan or paste pairing payload" });
  await expect(scanDialog).toBeVisible();
  await page.locator("#scan-paste").fill(pairingPayload);
  await scanDialog.getByRole("button", { name: "Import pairing payload" }).click();
  await expect(scanDialog).toHaveCount(0);
  const confirmReplace = page.getByRole("dialog", { name: "Replace identity?" });
  await expect(confirmReplace).toBeVisible();
  await confirmReplace.getByRole("button", { name: "Import identity", exact: true }).click();
  await expect(confirmReplace).toHaveCount(0);
  await expect(identitySection).toContainText("Identity imported");
  await expect(page.locator("#relay-text")).toHaveValue(/wss:\/\/relay\.example\.com/);
  await expect(identitySection.getByTestId("settings-masked-secret")).toBeVisible();

  // Relay validation errors and reset.
  const relaySection = page.locator('.settings-section[aria-label="Relays"]');
  await page.locator("#relay-text").fill("not-a-url");
  relaySection.getByRole("button", { name: "Save relays" }).click();
  await expect(relaySection.locator(".error")).toContainText("invalid relay URL");
  await page.locator("#relay-text").fill("ws://insecure.example.com");
  relaySection.getByRole("button", { name: "Save relays" }).click();
  await expect(relaySection.locator(".error")).toContainText("insecure ws://");
  await page.locator("#relay-text").fill("wss://relay-a.example.com read\nwss://relay-b.example.org write");
  relaySection.getByRole("button", { name: "Save relays" }).click();
  await expect(page.locator(".global-notice")).toContainText("Relays saved");
  await expect(page.locator("#relay-text")).toHaveValue(/wss:\/\/relay-a\.example\.com read/);
  await relaySection.getByRole("button", { name: "Reset to defaults" }).click();
  await expect(page.locator(".global-notice")).toContainText("Relay list reset to the 10 defaults");
  const resetText = await page.locator("#relay-text").inputValue();
  expect(resetText.split("\n").length).toBe(10);
  expect(resetText).toContain("wss://nostr.middling.mydns.jp");

  // Metadata sharing toggle persists.
  const metaSection = page.locator('.settings-section[aria-label="Metadata sharing"]');
  const metaCheckbox = metaSection.getByRole("checkbox");
  await expect(metaCheckbox).not.toBeChecked();
  await metaCheckbox.check();
  await expect(page.locator(".global-notice")).toContainText("Metadata sharing enabled");
  await page.reload();
  await page.locator(".settings-screen").waitFor();
  await expect(metaSection.getByRole("checkbox")).toBeChecked();

  // Theme switching and persistence.
  await page.locator("#theme-select").selectOption("dark");
  await expect(page.locator("html")).toHaveAttribute("data-theme", "dark");
  await page.reload();
  await page.locator(".settings-screen").waitFor();
  await expect(page.locator("html")).toHaveAttribute("data-theme", "dark");
  await expect(page.locator("#theme-select")).toHaveValue("dark");
  await page.locator("#theme-select").selectOption("eink");
  await expect(page.locator("html")).toHaveAttribute("data-theme", "eink");
  await page.locator("#theme-select").selectOption("light");
  await expect(page.locator("html")).toHaveAttribute("data-theme", "light");

  // Passphrase lock: enable, lock, wrong/correct unlock, disable.
  const vaultSection = page.locator('.settings-section[aria-label="Passphrase lock"]');
  await vaultSection.locator("#enable-vault-pass").fill("vault-pass-123");
  await vaultSection.locator("#enable-vault-confirm").fill("vault-pass-123");
  await vaultSection.getByRole("button", { name: "Enable passphrase lock" }).click();
  await expect(page.locator(".global-notice")).toContainText("Passphrase lock enabled");
  await expect(vaultSection).toContainText("Passphrase lock is enabled.");
  await vaultSection.getByRole("button", { name: "Lock now" }).click();
  await expect(page.getByRole("heading", { name: "Markdown City Web is locked" })).toBeVisible();
  await expect(page.locator(".sidebar")).toHaveCount(0);
  await page.locator("#unlock-passphrase").fill("wrong-passphrase");
  await page.getByRole("button", { name: "Unlock", exact: true }).click();
  await expect(page.locator(".lock-card .error")).toBeVisible();
  await page.locator("#unlock-passphrase").fill("vault-pass-123");
  await page.getByRole("button", { name: "Unlock", exact: true }).click();
  await page.locator(".settings-screen").waitFor();
  const vaultAfter = page.locator('.settings-section[aria-label="Passphrase lock"]');
  await vaultAfter.locator("#disable-vault-pass").fill("vault-pass-123");
  await vaultAfter.getByRole("button", { name: "Disable passphrase lock" }).click();
  await expect(page.locator(".global-notice")).toContainText("Passphrase lock disabled");
  await expect(vaultAfter).toContainText("New passphrase");
});

test("encrypted backup export, clear local data, and import restore with identity", async ({
  page,
  staticServer,
}) => {
  const { nsec } = await createIdentity(page, staticServer.url, { reveal: true });
  expect(nsec).toMatch(/^nsec1/);
  const body = "# Backup Note\n\nbackup canary body 4d2e";
  await createNote(page, body);
  await openSettings(page);

  const identitySection = page.locator('.settings-section[aria-label="Identity"]');
  const originalNpub = ((await identitySection.locator(".key-block").first().locator("code").textContent()) ?? "").trim();
  expect(originalNpub).toMatch(/^npub1/);

  // Storage persistence request reports a status.
  const storageSection = page.locator('.settings-section[aria-label="Storage and backup"]');
  await storageSection.getByRole("button", { name: "Request persistent storage" }).click();
  await expect(storageSection.locator(".storage-block").first().locator('[role="status"], .meta-line').first()).toBeVisible();
  await expect(storageSection).toContainText("Clearing site data erases local notes");

  // Export encrypted backup including identity.
  await page.locator("#backup-pass").fill("backup-pass-123");
  await page.locator("#backup-pass-confirm").fill("backup-pass-123");
  await storageSection.getByRole("checkbox", { name: /Include my identity secret key/ }).check();
  const downloadPromise = page.waitForEvent("download");
  await storageSection.getByRole("button", { name: "Export backup" }).click();
  const download = await downloadPromise;
  const backupPath = await download.path();
  expect(backupPath).toBeTruthy();
  const backupContent = readFileSync(backupPath!, "utf8");
  const envelope = JSON.parse(backupContent) as Record<string, unknown>;
  expect(envelope.format).toBe("markdown-city-web-backup");
  expect(envelope.includesIdentity).toBe(true);
  expect(typeof envelope.ciphertext).toBe("string");
  expect(backupContent).not.toContain("backup canary body 4d2e");
  expect(backupContent).not.toContain(nsec!);
  expect(backupContent).not.toContain(originalNpub);
  await expect(storageSection).toContainText("Backup exported as ");

  // Clear local data: typed confirmation wipes old storage and auto-generates a fresh identity + sample note.
  await storageSection.locator(".danger-zone").getByRole("button", { name: "Clear local data" }).click();
  const clearDialog = page.getByRole("dialog", { name: "Clear local data" });
  await expect(clearDialog).toBeVisible();
  const clearConfirm = clearDialog.getByRole("button", { name: "Clear local data" });
  await expect(clearConfirm).toBeDisabled();
  await clearDialog.locator("#clear-confirm-input").fill("DELETE");
  await expect(clearConfirm).toBeEnabled();
  await clearConfirm.click();
  await expect(page.locator(".global-notice")).toContainText("All local data cleared", { timeout: 15000 });
  const afterClear = await page.evaluate(() => ({
    local: JSON.stringify(localStorage),
    session: JSON.stringify(sessionStorage),
    href: location.href,
  }));
  expect(afterClear.local).not.toContain(nsec!);
  expect(afterClear.session).not.toContain(nsec!);
  const clearedDb = await dumpIdb(page);
  expect(clearedDb.notes.length).toBe(1);
  expect(clearedDb.secrets.length).toBe(1);
  expect(clearedDb.secrets[0].key).toBe("identity_nsec");
  expect(clearedDb.secrets[0].value).not.toBe(nsec!);
  expect(clearedDb.settings.some((s) => s.key === "identity_nsec")).toBe(false);
  expect(clearedDb.settings.some((s) => s.key === "sample_note_seeded")).toBe(true);

  // Create a fresh identity, then import the old backup and restore its identity.
  const fresh = await createIdentity(page, staticServer.url, { reveal: true });
  expect(fresh.nsec).toMatch(/^nsec1/);
  expect(fresh.nsec).not.toBe(nsec);
  await openSettings(page);

  await page.locator("#backup-file").setInputFiles(backupPath!);
  await expect(page.locator("#backup-content")).not.toHaveValue("", { timeout: 10000 });
  await page.locator("#import-backup-pass").fill("backup-pass-123");
  await page.getByRole("checkbox", { name: /Restore identity from this backup/ }).check();
  const storageSection2 = page.locator('.settings-section[aria-label="Storage and backup"]');
  await storageSection2.getByRole("button", { name: "Import backup" }).click();
  const importDialog = page.getByRole("dialog", { name: "Import backup?" });
  await expect(importDialog).toBeVisible();
  await importDialog.getByRole("button", { name: "Import backup" }).click();
  await expect(importDialog).toHaveCount(0);
  await expect(storageSection2).toContainText("Identity restored from backup and replaced the previous identity.");
  await expect(storageSection2).toContainText("Imported 3 operations");
  const restoredNpub = ((await page.locator('.settings-section[aria-label="Identity"] .key-block').first().locator("code").textContent()) ?? "").trim();
  expect(restoredNpub).toBe(originalNpub);

  await closeSettings(page);
  await expect(page.locator(".sidebar .note-item", { hasText: "Backup Note" })).toBeVisible();
  await openNote(page, "Backup Note");
  await expect(page.locator(".reader .markdown-body")).toContainText("backup canary body 4d2e");
  await expect(page.locator(".sidebar")).toContainText("Pending 4");
  await deleteOpenNote(page);
});


test("auto-generates a key with a sample note, and Sign in QR scan replaces it with relay hints", async ({
  page,
  staticServer,
}) => {
  const { nsec } = identityFromPrivHex("11".repeat(32));
  const pairingPayload = encodePairingPayload(entriesFromURLs(["wss://relay.example.com"]), nsec);
  await installSyntheticQrCamera(page, pairingPayload);
  await page.goto(staticServer.url);
  await page.locator(".sidebar .brand").waitFor({ timeout: 15000 });
  await expect(page.getByRole("button", { name: "Create new key", exact: true })).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Scan QR", exact: true })).toHaveCount(0);
  await expect(page.getByLabel("Paste nsec")).toHaveCount(0);
  await expect(page.locator(".sidebar .note-item", { hasText: "Welcome to Markdown City" })).toBeVisible();
  const initial = await dumpIdb(page);
  expect(initial.secrets.length).toBe(1);
  expect(initial.secrets[0].key).toBe("identity_nsec");
  expect(initial.secrets[0].value).toMatch(/^[0-9a-f]{64}$/);
  expect(initial.secrets[0].value).not.toBe("11".repeat(32));
  expect(initial.notes.length).toBe(1);
  expect(initial.settings.some((s) => s.key === "sample_note_seeded")).toBe(true);

  await page.locator(".sidebar").getByRole("button", { name: "Sign in", exact: true }).click();
  const signInDialog = page.getByRole("dialog", { name: "Sign in" });
  await expect(signInDialog).toBeVisible();
  await expect(signInDialog).toContainText("secret key");
  await expect(signInDialog.getByLabel("Identity key or pairing payload")).toBeVisible();
  await signInDialog.getByRole("button", { name: "Start camera" }).click();
  const confirm = page.getByRole("dialog", { name: "Replace identity?" });
  await expect(confirm).toBeVisible({ timeout: 20000 });
  await confirm.getByRole("button", { name: "Sign in", exact: true }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(page.locator(".global-notice")).toContainText("Signed in.");
  const idb = await dumpIdb(page);
  expect(idb.secrets).toEqual([{ key: "identity_nsec", value: "11".repeat(32) }]);
  await openSettings(page);
  await expect(page.locator("#relay-text")).toHaveValue(/wss:\/\/relay\.example\.com/);
});
