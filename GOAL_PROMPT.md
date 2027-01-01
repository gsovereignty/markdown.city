# Goal: Complete the selected open UX improvements in Markdown City

Workspace: `/Users/gareth/git/markdown.city` (symlink to `/Volumes/SSD/git/markdown.city`).

Implement the following remaining UX proposals from `evidence/ux-audit/ux-improvements.md` on both platforms (macOS SwiftUI + Swift core, Android Kotlin + Compose, and CLI where the behavior lives in core). Implement only the items listed below; leave all other proposals out of scope.

## Scope

### P0 — do next
1. **Sync transparency (#1)** — Add an expandable "Sync details" view listing each relay with status icon, publish/fetch outcome and error text. Show "Last synced: time" and "N notes pending". Put a "Retry" action in the details view and in the failure status. Keep the existing one-line summary. Status persists after relaunch.
   - Acceptance: with one unreachable relay among several, the details identify it and Retry republishes pending wraps; status persists after relaunch.
2. **Optional background/periodic sync (#2)** — Add a user-toggleable periodic sync while foregrounded plus an explicit background WorkManager/scheduled task with a clear setting, keeping local edits non-blocking. Reuse the existing draft-safe reconciliation: clean drafts reload on remote updates, dirty drafts are preserved, remote tombstones use existing messaging. Show "Synced · time" subtly.
   - Acceptance: user can enable/disable periodic sync; remote changes appear without manual Sync; clean open note reloads while dirty draft is never lost; offline edits remain local and queued.
3. **Conflict/delete feedback and undo (#4)** — After sync, show a short change summary (e.g. "1 note updated, 1 deleted") and list changed note titles when non-zero. Add a time-limited "Undo" snackbar/banner for local deletes before sync (creating a newer restore op) and a "Restore" action for recent tombstones. Keep tombstone semantics.
   - Acceptance: deleting a note offers time-limited Undo; syncing reports counts and titles of applied changes; restoring creates a normal put op.

### P1 — important follow-up
4. **Search polish (#5)** — Add a visible clear (×) button inside the Android search field, debounce input, add a "Searching: title, body, tags" scope hint and match highlight; consider recent/hashtag suggestions. Preserve the escaped SQLite LIKE ASCII fast path and the Unicode fallback; keep tests updated.
   - Acceptance: clearing search restores the full list in one tap on Android; search scope is visible; existing tag/Unicode search behavior unchanged.
5. **Large-font layout polish (#6)** — Fix remaining Android footer crowding at 150% font (status and date wrapping; move secondary actions into an overflow menu or icon buttons with content descriptions where needed); test at 200% and with long localized strings.
   - Acceptance: no truncated primary title or text collision at 150–200% font scale; all actions remain reachable.
6. **Dates and localization (#7)** — Use locale-aware date formatting on both platforms; include the year on Android when the note is not from the current year; show relative time for recent edits with a full timestamp tooltip/accessibility label; keep the list compact and consistent across platforms.
   - Acceptance: the same note shows a consistent, localized timestamp on both platforms; screen-reader label includes full date/time.
7. **Persistent unsynced indicator (#9)** — Add an "Unsynced" dot/badge on note cards (or a pending count next to the Sync button) derived from outbox rows; clear after successful publish; keep the "queued for sync" wording in the save confirmation.
   - Acceptance: a note created offline shows the badge until Sync publishes it; badge clears on both platforms after sync.
8. **Relay management and health (#11)** — Add a "Test relays" action showing connect/fetch latency and errors per URL; convert the editor to a list with add/remove rows and per-row validation; keep Reset defaults behind a confirmation and display the default preset name; optionally allow disabling a relay without deleting it.
   - Acceptance: user can add/edit/remove/test relays individually; invalid/duplicate handling remains clear; reset restores the exact 10 defaults.

### P2 — polish
9. **Android Settings layout and field behavior (#12)** — Scroll the relays editor into view on focus, show a character/line count, use a snackbar for copy confirmations in addition to the pinned status, and make the import field show/hide as password-like with a paste button.
10. **Onboarding and first-run trust (#13)** — Add a brief first-run card explaining: notes stay on this device first; Sync publishes end-to-end encrypted (NIP-44/NIP-59) events to the configured relays; the identity key is what links devices. On macOS, show a hint for the toolbar icons or keyboard shortcuts.
11. **Export/import and sharing (#15)** — Add "Copy as Markdown", "Export note…", "Share" (Android share sheet), and "Import from file/clipboard"; show a clear warning when exporting because exported files are plaintext. Imports create normal put ops.
12. **Tag interaction (#16)** — Make each tag chip tappable to filter/search by that tag and add a tag detail view or full-tag tooltip for `+N` ("show all N tags").
13. **Sync progress/cancellation (#17)** — Show a visible progress indicator during sync with per-phase step text ("Publishing 2… Fetching…") and allow canceling a long sync; cancel keeps pending outbox rows intact.

## Guardrails
- Do not regress B1–B18: keep the Save/Discard/Cancel guard, baseline dirty tracking, ViewModel retention, and open-note reconciliation (clean reload, dirty preserved, remote tombstone messaging) intact, including under any new periodic sync.
- Do not change the Note Operation wire format (`mc1`) or encryption (`docs/SYNC_SPEC.md`); all published events remain NIP-44 v2 / NIP-59 gift wraps with zero plaintext leaks; outbox republish-on-next-sync model unchanged.
- Keep the 10 default relays as-is; validation rules from decision 19 remain authoritative.
- Keep local-first behavior: edits write SQLite immediately; sync stays off the UI thread and never blocks local edits.
- Keep both platforms behaviorally consistent and update shared logic in core rather than UI-only where possible.

## Verification and delivery
- Run Swift tests (`cd macos && swift test`), Android JVM tests (`./scripts/test-android.sh`), and Android instrumentation tests when an emulator is available; add tests for new logic and search/draft/outbox invariants.
- Rebuild release artifacts with `./scripts/build-macos-app.sh` and `./scripts/build-android-apk.sh`; verify both apps live (create/edit/delete/search/preview/sync, background sync toggle, undo/restore, export/import, relay test, pending badges).
- Update `evidence/ux-audit/ux-improvements.md` (mark delivered items and summarize closed parts), `DECISIONS.md`, `PLAN.md`, `REPORT.md` (new caveats/verification), and evidence screenshots/captures as appropriate.
- Report honestly: what shipped, what was tested, and any caveats.