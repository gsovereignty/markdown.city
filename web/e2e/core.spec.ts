import { test, expect } from "./fixtures";
import { createIdentity, createNote, deleteOpenNote, editNote, expectEditorSource, newNoteButton, openNote } from "./helpers";

test("auto identity with sample note, notes CRUD, markdown reading, search, reload, history, delete", async ({
  page,
  staticServer,
}) => {
  const consoleMessages: string[] = [];
  page.on("console", (msg) => consoleMessages.push(msg.text()));
  const { nsec } = await createIdentity(page, staticServer.url, { reveal: true });
  expect(nsec).toMatch(/^nsec1/);

  // Secret hygiene: nsec only lives in IndexedDB secrets, not web storage/URLs/console/body.
  const storageCheck = await page.evaluate(() => ({
    local: JSON.stringify(localStorage),
    session: JSON.stringify(sessionStorage),
    href: location.href,
    body: document.body.innerText,
  }));
  expect(storageCheck.local).not.toContain(nsec!);
  expect(storageCheck.session).not.toContain(nsec!);
  expect(storageCheck.href).not.toContain(nsec!);
  expect(storageCheck.body).not.toContain(nsec!);
  expect(consoleMessages.join("\n")).not.toContain(nsec!);

  // A fresh browser has an auto-generated key and a sample Markdown note to experiment with.
  const sampleItem = page.locator(".sidebar .note-item", { hasText: "Welcome to Markdown City" });
  await expect(sampleItem).toBeVisible();
  await expect(page.locator(".sidebar .note-item", { hasText: "#sample" })).toBeVisible();
  await openNote(page, "Welcome to Markdown City");
  const sampleReader = page.locator(".reader .markdown-body");
  await expect(sampleReader.locator("h1")).toHaveText("Welcome to Markdown City");
  await expect(sampleReader.locator("h2", { hasText: "Formatting examples" })).toBeVisible();
  await expect(sampleReader.locator("pre code")).toContainText("greet('Markdown City')");
  await expect(sampleReader.locator("table")).toBeVisible();
  await expect(sampleReader.locator(".md-image-inert")).toContainText("Sample image");

  const body = "# First Note\n\nHello **world** and `code`.";
  await createNote(page, body, "alpha, beta");
  await expect(page.locator(".sidebar .note-item", { hasText: "First Note" })).toBeVisible();
  await expect(page.locator(".sidebar .note-item", { hasText: "#alpha" })).toBeVisible();

  // New note opens in edit mode; switch to Reading mode and verify markdown rendering.
  await expect(page.getByRole("button", { name: "Reading mode" })).toBeVisible();
  await page.getByRole("button", { name: "Reading mode" }).click();
  const reader = page.locator(".reader .markdown-body");
  await expect(reader.locator("h1")).toHaveText("First Note");
  await expect(reader.locator("strong")).toHaveText("world");
  await expect(reader.locator("code")).toHaveText("code");

  // Reload persistence.
  await page.reload();
  await page.locator(".sidebar .brand").waitFor();
  await expect(page.locator(".sidebar .note-item", { hasText: "First Note" })).toBeVisible();
  await openNote(page, "First Note");
  await expect(page.locator(".reader .markdown-body h1")).toHaveText("First Note");

  // Search by title, body, tag, and no-match.
  const search = page.locator("#note-search");
  await search.fill("alpha");
  await expect(page.locator(".sidebar .note-item", { hasText: "First Note" })).toBeVisible();
  await search.fill("#beta");
  await expect(page.locator(".sidebar .note-item", { hasText: "First Note" })).toBeVisible();
  await search.fill("Hello");
  await expect(page.locator(".sidebar .note-item", { hasText: "First Note" })).toBeVisible();
  await search.fill("does-not-exist");
  await expect(page.getByText("No notes match your search.")).toBeVisible();
  await search.fill("");

  // History: create a second version, then restore the earlier one as a new edit.
  await editNote(page, "# First Note\n\nSecond **version**.");
  await expect(page.locator(".sidebar .note-item", { hasText: "First Note" })).toBeVisible();
  await page.getByRole("button", { name: "History" }).click();
  const history = page.getByRole("dialog", { name: "Note history" });
  await expect(history).toBeVisible();
  await expect(history.locator(".history-version")).toHaveCount(3);
  await history.locator('[data-testid="history-version-1"]').getByRole("button", { name: "Restore" }).click();
  await expect(page.getByRole("dialog", { name: "Note history" })).toHaveCount(0);
  await expect(page.locator(".global-notice")).toContainText("Previous version restored as a new edit.");
  await page.getByRole("button", { name: "Reading mode" }).click();
  // Current draft/content should now be the restored older version.
  const readerAfterRestore = page.locator(".reader .markdown-body");
  await expect(readerAfterRestore).toContainText("Hello");
  await expect(readerAfterRestore).not.toContainText("Second");

  // Delete queues a tombstone and removes from list.
  await deleteOpenNote(page);
  await expect(page.locator(".sidebar .note-item", { hasText: "First Note" })).toHaveCount(0);
  await expect(page.locator(".sidebar")).toContainText("Pending 6");
});

test("unsaved guard, new note editor-first on mobile, shortcuts, and theme", async ({ page, staticServer }) => {
  await createIdentity(page, staticServer.url);
  await createNote(page, "# Alpha\n\nAlpha body");
  await createNote(page, "# Beta\n\nBeta body");

  // Open Alpha, edit without saving, attempt to switch to Beta.
  await openNote(page, "Alpha");
  await page.getByRole("button", { name: "Edit note" }).click();
  const editor = page.locator("#note-body");
  await editor.fill("# Alpha\n\nAlpha body dirty draft");
  await page.locator(".sidebar .note-item", { hasText: "Beta" }).click();
  const guard = page.getByRole("dialog", { name: "Unsaved changes" });
  await expect(guard).toBeVisible();
  await guard.getByRole("button", { name: "Cancel" }).click();
  await expect(guard).toHaveCount(0);
  await expect(page.locator(".note-heading")).toContainText("Alpha");
  await expectEditorSource(page, "# Alpha\n\nAlpha body dirty draft");

  // Switch again and save changes from the guard.
  await page.locator(".sidebar .note-item", { hasText: "Beta" }).click();
  await guard.getByRole("button", { name: "Save changes" }).click();
  await expect(guard).toHaveCount(0);
  await expect(page.locator(".note-heading")).toContainText("Beta");
  await openNote(page, "Alpha");
  await page.getByRole("button", { name: "Edit note" }).click();
  await expectEditorSource(page, "# Alpha\n\nAlpha body dirty draft");

  // Guard on New note with Discard.
  await page.locator("#note-body").fill("# Alpha\n\nDiscard me");
  await newNoteButton(page).click();
  await expect(guard).toBeVisible();
  await guard.getByRole("button", { name: "Discard changes" }).click();
  await expect(page.locator(".note-heading")).toContainText("Untitled");
  await expectEditorSource(page, "");
  await expect(page.locator(".note-heading")).toContainText("Untitled");

  // Delete guard warns about unsaved changes.
  await page.locator("#note-body").fill("# Untitled\n\nUnsaved");
  await page.locator(".note-pane").getByRole("button", { name: "Delete", exact: true }).click();
  const deleteDialog = page.getByRole("dialog", { name: "Delete note?" });
  await expect(deleteDialog).toContainText("unsaved changes");
  await deleteDialog.getByRole("button", { name: "Cancel" }).click();
  await expect(deleteDialog).toHaveCount(0);

  // Shortcuts: Cmd/Ctrl+S saves draft, Cmd/Ctrl+Enter toggles reading/edit, / focuses search.
  await page.locator("#note-body").fill("# Untitled\n\nShortcut saved");
  await page.locator("#note-body").press("Control+s");
  await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.");
  await page.locator("#note-body").press("Control+Enter");
  await expect(page.locator(".reader .markdown-body")).toContainText("Shortcut saved");
  await page.locator(".reader .markdown-body").click();
  await page.keyboard.press("/");
  await expect(page.locator("#note-search")).toBeFocused();

  // Shortcuts help dialog.
  await page.getByRole("button", { name: "Keyboard shortcuts" }).click();
  const shortcuts = page.getByRole("dialog", { name: "Keyboard shortcuts" });
  await expect(shortcuts).toContainText("Save draft");
  await shortcuts.getByRole("button", { name: "Close", exact: true }).click();

  // Phone layout: one pane at a time, editor-first for new notes, reader-first for existing.
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto(staticServer.url + "#/");
  await expect(page.locator(".sidebar")).toBeVisible();
  await expect(page.locator(".main-pane")).toBeHidden();
  await page.locator(".sidebar .note-item", { hasText: "Alpha" }).click();
  await expect(page.locator(".note-pane")).toBeVisible();
  await expect(page.locator(".sidebar")).toBeHidden();
  await expect(page.getByRole("button", { name: "Back to notes" })).toBeVisible();
  // Existing note opens in reader mode.
  await expect(page.locator(".reader .markdown-body")).toContainText("dirty draft");
  // Back to list, create new note -> editor visible immediately.
  await page.getByRole("button", { name: "Back to notes" }).click();
  await expect(page.locator(".sidebar")).toBeVisible();
  const beforeMobileNew = await page.evaluate(() => location.hash);
  await newNoteButton(page).click();
  await page.waitForFunction((prev) => location.hash !== prev && location.hash.startsWith("#/notes/"), beforeMobileNew);
  await expect(page.locator("#note-body")).toBeVisible();
  await expect(page.locator("#note-body")).toBeFocused();
  await page.getByRole("button", { name: "Back to notes" }).click();
  await expect(page.locator(".sidebar")).toBeVisible();
});


test("edit mode renders live Markdown styling while keeping raw source editable", async ({ page, staticServer }) => {
  await createIdentity(page, staticServer.url);
  const body = "# Heading\n\nSome **bold**, *italic*, and `inline` text.";
  await createNote(page, body);
  await expectEditorSource(page, body);

  // Raw source with syntax artifacts remains visible in the editor.
  const editor = page.locator("#note-body");
  await expect(editor).toContainText("# Heading");
  await expect(editor).toContainText("**bold**");
  await expect(editor).toContainText("*italic*");
  await expect(editor).toContainText("`inline`");

  // Heading line, bold, italic, and inline code carry live style classes.
  await expect(editor.locator(".md-src-line").first()).toHaveText("# Heading");
  await expect(editor.locator(".md-src-h1.md-src-mark")).toHaveText("#");
  await expect(editor.locator(".md-src-h1:not(.md-src-mark)")).toHaveText(" Heading");
  await expect(editor.locator(".md-src-bold")).toHaveText("bold");
  await expect(editor.locator(".md-src-italic")).toHaveText("italic");
  await expect(editor.locator(".md-src-inline-code")).toHaveText("inline");

  // Styling is real: computed metrics differ from surrounding plain text.
  const styles = await editor.evaluate((root) => {
    const read = (selector: string) => {
      const el = root.querySelector(selector) as HTMLElement;
      const cs = getComputedStyle(el);
      return {
        fontSize: parseFloat(cs.fontSize),
        fontWeight: cs.fontWeight,
        fontStyle: cs.fontStyle,
        fontFamily: cs.fontFamily,
      };
    };
    const plain = getComputedStyle(root);
    return {
      bodySize: parseFloat(plain.fontSize),
      bodyFamily: plain.fontFamily,
      h1: read(".md-src-h1:not(.md-src-mark)"),
      bold: read(".md-src-bold"),
      italic: read(".md-src-italic"),
      code: read(".md-src-inline-code"),
    };
  });
  expect(styles.h1.fontSize).toBeGreaterThan(styles.bodySize);
  expect(Number(styles.bold.fontWeight)).toBeGreaterThanOrEqual(700);
  expect(styles.italic.fontStyle).toBe("italic");
  expect(styles.code.fontFamily).not.toBe(styles.bodyFamily);

  // Typing new Markdown updates both the source and the live styles.
  await editor.press("End");
  await editor.press("Enter");
  await editor.pressSequentially("## Next **live**");
  await expectEditorSource(page, body + "\n## Next **live**");
  await expect(editor.locator(".md-src-line").last()).toHaveText("## Next **live**");
  await expect(editor.locator(".md-src-h2:not(.md-src-mark):not(.md-src-bold)")).toHaveText(" Next ");
  await expect(editor.locator(".md-src-h2.md-src-bold")).toHaveText("live");
  await expect(editor.locator(".md-src-bold")).toHaveCount(2);

  // Saving keeps raw Markdown as the source of truth; reading mode renders it.
  await page.getByRole("button", { name: "Save note" }).click();
  await expect(page.locator(".note-pane")).toContainText("Saved locally — queued for sync.");
  await page.getByRole("button", { name: "Reading mode" }).click();
  const reader = page.locator(".reader .markdown-body");
  await expect(reader.locator("h1")).toHaveText("Heading");
  await expect(reader.locator("h2")).toHaveText("Next live");
  await expect(reader.locator("strong")).toHaveText(["bold", "live"]);
});
