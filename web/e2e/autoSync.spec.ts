import { test, expect } from "./fixtures";
import { identityFromPrivHex } from "../src/core/identity";
import { configureRelay, createIdentity, openNote, startRelay } from "./helpers";

test("signing in from the sample note starts syncing immediately with a main-view spinner", async ({
  page,
  staticServer,
}) => {
  const relay = await startRelay({ delayMs: 1500 });
  try {
    await createIdentity(page, staticServer.url);
    await configureRelay(page, relay.url);
    await openNote(page, "Welcome to Markdown City");
    await expect(page.locator(".note-heading")).toContainText("Welcome to Markdown City");

    await page.evaluate(() => {
      const w = window as unknown as { __mcSawDeletedPage?: boolean; __mcObserver?: MutationObserver };
      w.__mcSawDeletedPage = false;
      w.__mcObserver?.disconnect();
      const check = () => {
        const text = document.querySelector(".main-pane")?.textContent ?? "";
        if (text.includes("This note was deleted")) w.__mcSawDeletedPage = true;
      };
      const obs = new MutationObserver(check);
      obs.observe(document.body, { childList: true, subtree: true, characterData: true });
      w.__mcObserver = obs;
      check();
    });

    const target = identityFromPrivHex("44".repeat(32));
    await page.locator(".sidebar").getByRole("button", { name: "Sign in", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "Sign in or share account", exact: true });
    await dialog.getByLabel("Identity key or pairing payload").fill(target.nsec);
    await dialog.getByRole("button", { name: "Sign in", exact: true }).click();
    await expect(dialog).toHaveCount(0);

    const main = page.locator(".main-pane");
    const syncingPane = main.locator(".syncing-pane");
    await expect(syncingPane).toBeVisible({ timeout: 10000 });
    await expect(syncingPane.locator(".spinner")).toBeVisible();
    await expect(syncingPane).toContainText("Syncing…");
    await expect.poll(() => page.evaluate(() => location.hash)).toBe("#/");

    // The automatic sync finishes on its own; the spinner clears when it does.
    await expect(page.locator(".sidebar .sync-summary")).toContainText("Synced:", { timeout: 30000 });
    await expect(syncingPane).toHaveCount(0);
    const sawDeleted = await page.evaluate(
      () => (window as unknown as { __mcSawDeletedPage?: boolean }).__mcSawDeletedPage === true,
    );
    expect(sawDeleted).toBe(false);
  } finally {
    await relay.stop();
  }
});
