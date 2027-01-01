# Markdown City — End-to-End Issue Resolution Plan

Date: 2027-01-01 · Status: implemented and verified (see `REPORT.md` §12 and `evidence/ux-audit/issue-plan/live-checks.md`) · Workspace: `/Volumes/SSD/git/markdown.city`

Source: the Markdown City items in the local `problem log` note. Only issues directed at Markdown City are included; non-Markdown-City items are out of scope.

## 1. Scope

| ID | Issue | Surface |
|---|---|---|
| MC-1 | Edit view doesn't render live Markdown styles | macOS, iOS, Android (standard + e-ink) |
| MC-2 | App doesn't default to edit mode when opening a note | macOS, iOS, Android (standard + e-ink) |
| MC-3 | Save button gives no clear saved/unsaved state and looks unsaved | macOS, iOS, Android (standard + e-ink) |
| MC-4 | Sync button doesn't animate while syncing | macOS/iOS toolbar, Android standard; e-ink uses static state |
| MC-5 | Unclear what happens when editing a note while sync is in progress | shared core + both UIs |
| MC-6 | No auto-sync when closing an edited note | shared core + navigation on both platforms |
| MC-7 | Can't append a todo without opening the note and scrolling to bottom | list/toolbar entry points + shared core |
| MC-8 | Android search has no clear (×) button; clearing doesn't reset to top/default order | Android standard + e-ink |
| MC-9 | Android keyboard covers the note while editing | Android standard + e-ink |

Out of scope: items not directed at Markdown City.

## 2. Resolved decisions (no open questions)

Each decision below was resolved by inspecting the repository and/or authoritative platform documentation.

| # | Question | Decision | Basis |
|---|---|---|---|
| D1 | How to implement live-styled source editing across platforms? | Implement a lossless Markdown source tokenizer in Swift (`MarkdownCityCore`) and Kotlin (Android core) matching the existing Markdown City web tokenizer (`web/src/core/model/sourceTokens.ts`): ATX headings, bold, italic, inline code; fenced code blocks stay plain; raw Markdown markers stay visible and editable; raw text round-trips exactly. macOS/iOS use bridged `NSTextView` (`NSViewRepresentable`) / `UITextView` (`UIViewRepresentable`) applying attributed styling; Android standard uses `OutlinedTextField` with `VisualTransformation` returning `AnnotatedString` + `OffsetMapping.Identity`; e-ink uses `BasicTextField` with the same transformation. | The repo targets macOS 13 / iOS 17 (`macos/Package.swift:52`). SwiftUI's `TextEditor(text: Binding<AttributedString>)` is iOS 26+/macOS 26+ only (Apple docs). Android resolves Material3 1.3.2 / foundation 1.8.2 / ui-text 1.8.2 (Gradle cache + `javap` on the AARs); Material3 1.3.2 `OutlinedTextField` only exposes value-based overloads with `VisualTransformation`, and foundation 1.8.2 supports `VisualTransformation` on `BasicTextField`. `OffsetMapping.Identity` is the documented mapping for transformations that don't change character count (Android reference). |
| D2 | Which default open mode, and what about e-ink? | Default **Edit** on all surfaces including e-ink. Add a per-device local setting `ui_open_notes_in_edit` (default `"1"`) in the existing SQLite `settings` table; new notes always open in Edit; the Edit/Reading picker remains and the setting persists across relaunch. Reading-first users opt out in Settings. | The reported issue asks for Edit-first; there is no repo rule requiring reading-first. E-ink design rules constrain refresh/animation, not edit-first behavior. Local settings storage already exists (`SQLiteStore.getSetting/setSetting`, `settings` table) on both platforms. |
| D3 | What is the source of truth for saved/unsaved state? | Model exposes a derived save state: dirty → `Unsaved changes`; clean → `Saved ✓`, with outbox context `queued for sync` when a pending outbox row exists for the selected note, otherwise `synced`. Add a store query `hasPendingOutbox(noteId)` (SQLite: `SELECT 1 FROM outbox WHERE note_id=? AND published=0 LIMIT 1`) on Swift and Kotlin stores. Save control is enabled/primary only when dirty; clean shows a disabled checkmark label; a persistent editor status chip shows the save state and is separate from the transient sync summary. | Current save state is only a transient status message (`AppModel.saveDraft`, `AppViewModel.saveDraft`), overwritten by later statuses; buttons are always active (`Views.swift:190-195`, `Screens.kt:1163`, `EinkScreens.kt:751`, `NoteDetailView.swift:159`). Outbox rows already carry `note_id` and `published` on both platforms (`SQLiteStore.pendingOutbox`, `outboxPendingCount`). |
| D4 | Which sync animation APIs are available? | macOS: use `ProgressView` / explicit rotation animation (macOS 13-compatible); iOS 17: `ProgressView` or rotation; Android standard: reuse the existing rotating refresh-icon pattern (`Screens.kt:913-922`) across list toolbar, editor top bar and drawer; e-ink: **no animation** — show a static `Syncing…` label/disabled state per `docs/e-ink-ux-design-rules.md` R16 (remove spinners/animation on e-ink; acknowledge via static state changes). | `symbolEffect` availability is iOS 17+/macOS 14+ (Apple docs), while `Package.swift` targets macOS 13. Android already implements rotation in `ListScreen` but editor/drawer/e-ink only switch text. Repo e-ink rules explicitly ban spinners/animation (R16) and require static state feedback. |
| D5 | What happens when editing during sync, and is the store safe? | **Behavior:** editing stays allowed; saving writes a local Note Operation + encrypted outbox row immediately. Sync snapshots pending outbox once at the start of phase 1 (`SyncEngine.swift:1440`, `SyncEngine.kt:1022`); an edit saved after that snapshot is not published by the in-flight sync, remains in the outbox, and publishes on the next sync. The final summary's `pendingRemaining` includes it. UI shows `Saved ✓ · queued for sync` and, when a save occurs while `syncing`, reports that it will publish next sync; on completion append a suffix describing the edit saved during sync. LWW conflict semantics are unchanged. **Thread safety:** add an `NSRecursiveLock` to Swift `SQLiteStore` guarding every public method and every transaction (BEGIN/COMMIT/ROLLBACK) because the Swift store currently has no lock/queue around its single sqlite3 connection while `SyncEngine.sync` (nonisolated async) can run off the main actor concurrently with `@MainActor` saves; never hold the lock across network awaits. Android `SQLiteStore` methods are already `@Synchronized` and sync runs on `Dispatchers.IO`, so no store lock change is needed; add a concurrency test to lock in the guarantee. | Code inspection of both sync engines and stores: Swift `SQLiteStore.swift:279-289` starts transactions with no lock; Android methods are `@Synchronized` (`SQLiteStore.kt:168-...`). Phase-1 outbox snapshot confirmed in both engines. |
| D6 | Auto-sync on close vs. explicit-sync decision #12 | Add local setting `ui_auto_sync_on_close` (default `"1"`). Trigger foreground sync when the user closes/leaves a note after that open session created any local Note Operation for it (new note, save, or delete). If the note is dirty, the existing Save/Discard/Cancel dialog still runs; **Save** performs the save and then triggers auto-sync, **Discard** does not. If a sync is already running, set a deferred flag and start the auto-sync when the current sync finishes. Offline/failure outcomes keep existing queued-status behavior; no timed retry loop. No periodic/background timer is added. Update `DECISIONS.md` #12/#27 to record this user-facing exception; wire format/outbox rules unchanged. | Sync is currently explicit (DECISIONS #12/#27) and close paths (`AppModel.requestSelection`/`selectionChanged`/`performPending`, Android `goToList`/`openNote`/`performPending`) do not sync. A user-toggleable foreground setting satisfies the issue without adding background execution or changing sync protocol semantics. |
| D7 | Quick-append todo format, target, and open-dirty handling | Format `- [ ] <text>`. Shared helper appends the line with one newline separator (no trailing newline added when none existed; CRLF normalized at the boundary; text trimmed, newlines collapsed to spaces, empty input rejected). Target resolution in order: (1) note whose stored or derived display title equals `todo` case-insensitively, newest updated; (2) note tagged `todo`, newest updated; (3) create a new note titled `todo` with `# todo` body (queued op). If the target is the currently open note: clean draft → write new put op from stored body + append line and reload; dirty draft → append the line to `draftBody`, then call `saveDraft()` so the user's draft and the todo are saved together as one normal put op; report failure without discarding the draft. Entry points: macOS toolbar/menu command ⌘⇧T with small sheet; iOS toolbar action with alert/sheet; Android drawer/menu action + e-ink menu action opening a dialog. Render `- [ ]`/`- [x]` as ☐/☑ in preview/live rendering. | No quick-add exists today; saves are full `put` snapshots via `engine.updateNote` (`AppModel.saveDraft`, `AppViewModel.saveDraft`). Using an existing `put` keeps wire format/outbox/sync unchanged; saving an open dirty draft with the appended line preserves B1 draft-safety guarantees. |
| D8 | Android search clear/reset and default order | Add a trailing clear (`×`) `IconButton` to the standard search field when the query is non-empty (`contentDescription="Clear search"`, testTag `search-clear`), and a visible clear control/button on the e-ink search row. Add `AppViewModel.clearSearch()` / search-change reset: set text empty, `listPage = 0`, increment `searchResetTick`, call `refresh()`. Standard list hoists `rememberLazyListState()`, passes it to `LazyColumn`, and scrolls to index 0 on query/clear changes when non-empty. No store sort change is needed: both search and empty-query paths already order `updated_at DESC, id ASC` (`SQLiteStore.kt:224-262`); the defect is retained scroll position, plus missing clear control. Existing ASCII LIKE fast path and Unicode fallback are preserved. | Code inspection: `Screens.kt:937-943` search field has no trailing icon; e-ink search row (`EinkScreens.kt:145-152`) has only field + menu; `LazyColumn` in `ListScreen` has no hoisted state; store ordering already matches default order for search and non-search. |
| D9 | Android keyboard/IME fix | Call `enableEdgeToEdge()` in `MainActivity.onCreate` before `setContent` (androidx.activity 1.9.3 is present); keep manifest `android:windowSoftInputMode="adjustResize"` (do not use deprecated programmatic `SOFT_INPUT_ADJUST_RESIZE`). On editor screens apply the documented Scaffold IME pattern: `Scaffold { inner -> Column(Modifier.fillMaxSize().padding(inner).consumeWindowInsets(inner).imePadding().padding(12.dp)) { ... } }` (imePadding before any verticalScroll) for `EditorScreen` and `EinkEditorScreen`; apply `imePadding()`/appropriate insets to list search + footer and settings text fields where the keyboard can overlap. Ensure focused fields stay visible with `BringIntoViewRequester` on focus/IME. Update `applySystemBars`/appearance handling for edge-to-edge (status/nav bar color properties are deprecated under edge-to-edge; keep light/dark icon flags and e-ink white background). Do not add `imePadding()` where `contentWindowInsets` already includes IME (avoid double padding). | `android/app/build.gradle.kts` compile/targetSdk 36; manifest already has `adjustResize`; code search found no `imePadding`/`enableEdgeToEdge` usage. Android edge-to-edge guidance (developer.android.com): targetSdk ≥35 requires edge-to-edge; call `enableEdgeToEdge`; keep manifest `adjustResize`; Scaffold default `contentWindowInsets` does not contain IME, so apply `imePadding()` to content after inner padding/consume; don't use `SOFT_INPUT_ADJUST_RESIZE`. |

## 3. Workstreams

### WS-1 — Live-styled edit view (MC-1)

Current: plain `TextEditor` at `macos/Sources/MarkdownCity/Views.swift:90` and `ios/MarkdownCity/NoteDetailView.swift:53`; plain `OutlinedTextField` at `android/app/src/main/java/city/markdown/ui/Screens.kt:1234` and `BasicTextField` at `EinkScreens.kt:806`. Reference implementation in repo: `web/src/core/model/sourceTokens.ts` + `web/src/ui/components/MarkdownSourceEditor.tsx`.

Implementation:
1. Add `MarkdownSourceToken`/`MarkdownSourceLine`/`tokenizeMarkdownSource` in Swift `MarkdownCityCore` (`macos/Sources/MarkdownCityCore/Model/MarkdownSourceTokens.swift`) and Kotlin (`android/app/src/main/java/city/markdown/core/MarkdownSourceTokens.kt`) with identical rules: fenced block detection (backtick/tilde fences, 0–3 leading spaces), ATX heading marker+level, inline backslash escapes, code spans (matching delimiter run), `**`/`__` bold, `*`/`_` italic, `mark` markers; lossless join equals input. Include checkbox token/rendering support for `- [ ]`/`- [x]`.
2. macOS: add `MarkdownSourceTextView` (`NSViewRepresentable` wrapping `NSTextView`) used by `EditorView`; iOS: `UIViewRepresentable` wrapping `UITextView` used by `NoteDetailView`. Apply attributes from tokens (heading font sizes/weights, bold, italic, monospace+background for inline code, muted marker color, monospace plain for fenced code). Preserve selection/scroll, typing attributes, undo manager, marked-text IME by skipping restyling while `hasMarkedText()`, and paste/drop image handling; update text binding only for real text changes (never rewrite characters during styling). Keep raw Markdown source as the binding value.
3. Android full-featured editor and e-ink editor: build a `VisualTransformation` (e.g., `MarkdownSourceVisualTransformation`) returning `TransformedText(annotatedString, OffsetMapping.Identity)` from the Kotlin tokenizer; apply to `OutlinedTextField` (`Screens.kt`) and `BasicTextField` (`EinkScreens.kt:806`). Use `SpanStyle` only (no text length changes); cache last text/token result to avoid repeated tokenization; e-ink colors stay black/white via `LocalEinkMode`/theme. Keep transformation isolated so a future Compose upgrade can migrate to `TextFieldState` + `OutputTransformation`.
4. Update Markdown preview/list renderers to show `- [ ]`/`- [x]` as ☐/☑ on all platforms.
5. Spike first (timeboxed): validate macOS `NSTextView`/iOS `UITextView` wrapper with typing, selection, undo, IME, paste/drop, and large notes before wiring into both platforms. Fallback: keep plain editor but add an explicit live-preview split/overlay; however bridging is the chosen path because native attributed `TextEditor` is unavailable at the project's deployment targets.

Acceptance:
- In Edit mode, typing `# Heading`, `**bold**`, `*italic*`, `` `code` ``, and checkboxes shows styles in place while raw markers remain visible and editable; fenced code blocks render plain.
- Round-trip property holds for all inputs (including escapes, CJK, combining characters, CRLF, empty lines) in Swift and Kotlin unit tests; snapshot/widget/live screenshots confirm styles.
- Preview/Reading mode unchanged; B1–B18 draft guards pass.

Tests: new Swift `MarkdownCityIssuePlanTests.swift`, Android JVM `MarkdownSourceTokenTest.kt`, Compose/instrumentation styling smoke test, live macOS/iOS/Android screenshots under `evidence/ux-audit/`.

### WS-2 — Default edit mode (MC-2)

Current: `AppModel.readingMode` default `true` (`AppModel.swift:13`), forced `true` on select (`:225`, `:309`); Android `openNote()` sets `readingMode = true` (`AppViewModel.kt:347`); iOS uses shared `AppModel` + own picker (`NoteDetailView.swift:43`).

Implementation:
1. Add local setting key `ui_open_notes_in_edit` (default true) via existing `store.getSetting/setSetting` on Swift and Android (per-device SQLite settings; not synced). Expose on `AppModel`/`AppViewModel` (`openNotesInEditMode`), with setters and Settings UI toggles on macOS/iOS/Android standard/e-ink.
2. On opening an existing note (macOS `requestSelection`/`performPending` select; iOS navigation selection; Android `openNote`) set `readingMode = !openNotesInEditMode` (i.e., Edit by default). New note always `readingMode = false`. Initial launch selection follows the same setting. History preview/restore behavior remains as currently designed unless it opens a note normally; state explicitly in settings copy.
3. Keep Reading/Edit picker and dirty guard behavior; toggling mode does not discard drafts.

Acceptance: opening existing notes lands in Edit by default on all surfaces including e-ink; setting off opens Reading; setting persists across relaunch; new notes open Edit; tests updated (`AppModelTests` expectations for selection now false; add setting persistence test; Android JVM/Compose test).

### WS-3 — Save button UX (MC-3)

Current: Save always enabled; transient `Saved ✓ (queued for sync)` / `No changes to save` statuses; UI buttons listed in D3.

Implementation:
1. Add `hasPendingOutbox(noteId)` to Swift `SQLiteStore` and Kotlin `SQLiteStore` interface/impl; add model derived properties (e.g., `saveState` / `isSaved`, `selectedHasPendingOutbox`) refreshed after save, refresh, sync, deletion, and selection changes.
2. UI: Save button becomes disabled with checkmark/`Saved ✓` label when `!isDirty`, enabled/primary `Save` when dirty; while input changes, switch immediately to dirty state; keep ⌘S/keyboard shortcut behavior (call saveDraft only when dirty; no-op/disabled otherwise). Persistent editor chip shows `Unsaved changes` / `Saved ✓ · queued for sync` / `Saved ✓ · synced` (use existing wording style), separate from sync status message. Brief checkmark confirmation is state change, not a transient replacement of the chip. Keep `saveDraft()` absent-change/status behavior compatible with existing tests, but disable the control so it is not invoked. Apply macOS editor, iOS detail, Android editor top bar/footer, e-ink editor; add accessibility identifiers/testTags (`save-button`, `save-state-label`, e-ink equivalent).
3. After a successful sync, refresh per-note pending state so `queued for sync` becomes `synced` when the outbox row is published; pending count continues to work.

Acceptance: after Save the control and chip clearly show Saved ✓ and clean state persists until next edit; next edit flips to Unsaved changes and re-enables Save; offline saved note shows `queued for sync`; after successful sync shows `synced`; live + unit tests on both platforms.

### WS-4 — Sync animation and edit-during-sync (MC-4, MC-5)

MC-4 animation:
- Add a shared SwiftUI sync-state view/label: toolbar sync button shows `ProgressView` (or rotating `arrow.triangle.2.circlepath` via `rotationEffect`/`TimelineView`, macOS 13-compatible) and accessibility label `Syncing…` while `syncing`; apply to macOS `ContentView` toolbar (`Views.swift:1839-1842`) and iOS `NotesListView` toolbar (`NotesListView.swift:93-97`), and ensure the sidebar/footer indicators remain. Do not use macOS 14-only `symbolEffect`.
- Android standard: extract the existing rotation animation into a reusable composable and use it on list toolbar, editor top bar (replace text-only `Syncing…` with icon+label), and drawer menu (currently alpha only); keep buttons disabled while syncing. E-ink: add explicit static `Syncing…` label/disabled state on editor/list/menu buttons per e-ink rules; no spinner/animation.
- Acceptance: during a slow/stub sync every standard surface visibly animates/indicates progress; duplicate taps remain disabled; state clears on success/failure; e-ink shows static Syncing state.

MC-5 edit during sync:
1. Add Swift `SQLiteStore` `NSRecursiveLock` around all public entry points and transaction blocks (applyOperation, storeLocalOperation, settings, search/list/get, outbox, sidecar/client-state methods, migrations in init); use `defer { lock.unlock() }`; verify no lock is held across awaits/network (sync engine calls store methods synchronously around awaits). Add unit test concurrency: run `updateNote`/`applyOperation` concurrently from multiple threads/tasks on one store, assert no errors/corruption and convergence.
2. In shared `AppModel` and Android `AppViewModel`: when `saveDraft()` creates a local op while `syncing`, record `savedDuringSync = true` (or count) and show immediate status `Saved ✓ · queued for sync (sync in progress — publishes on next sync)`; prevent sync completion from overwriting the save-state chip (separate fields). On sync completion, if `savedDuringSync`, append `· N edit saved during sync queued for next sync` (or equivalent) to summary status and reset flag; keep `pendingRemaining` from summary. Android sync `finally` updates. If sync is triggered on close while syncing, handle deferred flag (D6).
3. Verify no draft loss: `reconcileSelection` keeps dirty draft; clean draft reloads remote winner; local save op remains in history even if a newer remote op wins LWW. Add tests with a controllable slow `RelayTransport` stub that pauses during publish/fetch: start sync, edit + save, complete sync, assert local op/outbox present, next sync publishes it, draft intact, status suffix present, pending count includes it; existing reconciliation tests still pass.
4. Acceptance: documented behavior is visible and testable; no store errors/races; next sync publishes edit; tests + live slow-relay capture.

### WS-5 — Auto-sync on close (MC-6)

Implementation:
1. Add local setting `ui_auto_sync_on_close` default true; expose toggles in macOS/iOS/Android standard/e-ink Settings.
2. Shared Swift `AppModel`: add `sessionLocalChangeNoteId: String?` (or set/flag) set whenever `newNote()`, `saveDraft()` (when it actually writes an op), or `deleteSelected()` creates a local Note Operation for the active note; reset when leaving/opening another note. Centralize note-closing paths: `requestSelection` (when switching/clearing and draft clean), `performPending` after Save/select/new, `deleteSelected`, and iOS back (`requestSelection(nil)`); call `maybeAutoSyncAfterClose(closedId)` after state updates; if setting enabled, closed note had a session local change, and `!syncing` → call `syncNow()`; if syncing → set `autoSyncDeferred = true`, and in `syncNow` completion if deferred start another `syncNow()` (guard against loops; reset flags appropriately). Do not trigger for unedited open/close or Discard. If the note was dirty and user chose Save, save first then close/auto-sync. Ensure navigation is not blocked (sync async; existing Task pattern).
3. Android `AppViewModel`: analogous `sessionLocalChangeNoteId`, `maybeAutoSyncAfterClose()` called in `goToList()`, `openNote()` when switching, `deleteSelected()`, `performPending()` paths, and `handleSystemBack`; use existing `updateScope`/`syncNow(scope)` to launch when setting enabled; add deferred flag handled in `syncNow`'s `finally`/completion. Include e-ink navigation paths (they share ViewModel).
4. Update `DECISIONS.md` (#12/#27 amendment/new decision) and README caveat text (`sync is explicit` becomes configurable close-triggered auto-sync; no background timer). Do not change `docs/SYNC_SPEC.md` wire/outbox semantics.
5. Tests: Swift `AppModelTests` with stub transport assert auto-sync called after edited close/save-dialog-Save/delete, not on unedited close or Discard, setting off manual-only, sync-while-syncing deferred; Android JVM/Compose/instrumentation equivalent (e.g., inject stub RelayTransport or test ViewModel helper); local-relay E2E: edit/save note → Back/close → pending drains automatically and capture shows published wrap.

Acceptance: closing an edited (saved) note automatically starts sync on all surfaces when setting enabled; spinner/animation shows and summary updates; pending clears when reachable; unedited close/discard/setting-off do not sync; docs updated.

### WS-6 — Quick-append todo (MC-7)

Implementation:
1. Shared core helpers: Swift `MarkdownCityCore/Model/TodoAppend.swift` and Kotlin `core/TodoAppend.kt`: `appendTodo(body:text:)` and checkbox render constants; unit tests for empty body, existing trailing newline, no trailing newline, CRLF, multiline input collapse, empty/whitespace rejection, repeated appends.
2. Target resolution helper in shared model/engine or AppModel: list notes (store listNotes order), prefer derived/stored title `todo` case-insensitive, then tag `todo`, else create note titled `todo` with body `# todo`; return target id/title. Add tests for each branch and multiple-candidate tie-break (newest updated first).
3. Write path: `AppModel.quickAppendTodo(text:)` / `AppViewModel.quickAppendTodo(text:)`: resolve target; if target == selectedId and dirty: append to `draftBody`, call `saveDraft()`, keep draft preserved on failure; else load stored target (fresh from store to avoid clobbering remote edits), append, derive title same as saveDraft, call `engine.updateNote(...)`, refresh list/selection; if selected target was clean reload draft. Set status `Added todo to <title> (queued for sync)` (or error). Use existing put/outbox path only.
4. UI entry points:
   - macOS `ContentView` toolbar item (and optional app menu command ⌘⇧T) opening a compact sheet with TextField + Add/Cancel (`todo-quick-add-field`, `todo-quick-add-confirm`).
   - iOS `NotesListView` toolbar button opening alert/sheet with TextField + Add/Cancel; accessibility ids.
   - Android standard: drawer/menu item + dialog with OutlinedTextField + Add/Cancel (`todo-quick-add-field`, `todo-quick-add-confirm`); e-ink: menu screen item + `EinkDialogScreen`/input dialog with matching test tags; also consider list header affordance if space permits.
5. Checkbox rendering in preview/editor (from WS-1/D7); list snippet/title unaffected.
6. Live checks: from list, add todo without opening note; verify target note body gains `- [ ] text`, note bumped in updated order, outbox pending increments, sync publishes, preview shows ☐; test existing note missing → created; test open dirty target preserves draft; test empty input disabled/rejected.

Acceptance: append works from non-editor entry point without scrolling/opening target; target resolution deterministic; wire/sync unchanged; draft-safe; tests + live evidence.

### WS-7 — Android search clear + reset (MC-8)

Implementation:
1. ViewModel: add `searchResetTick` state, `clearSearch()` (set `searchText=""`, `listPage=0`, increment tick, `refresh()`); in `searchChanged(q)` set `listPage=0`, increment tick, refresh (keep existing behavior plus tick). Expose tick to Compose.
2. Standard `ListScreen`: `OutlinedTextField` trailing icon when `vm.searchText.isNotEmpty()`: `IconButton(onClick = { vm.clearSearch() }, modifier = Modifier.testTag("search-clear")) { Icon(Icons.Filled.Close, contentDescription = "Clear search") }`; keep value/onValueChange. Hoist `val listState = rememberLazyListState()`; `LazyColumn(state = listState, ...)`; `LaunchedEffect(vm.searchResetTick, vm.notes) { if (vm.notes.isNotEmpty()) listState.scrollToItem(0) }` (scroll on every query change/clear; verify no crash when empty). Keep focus behavior and keyboard handling.
3. E-ink `EinkListMain`: add clear button/control next to `EinkTextField` when query non-empty (EinkButton `Clear`, testTag `search-clear`, contentDescription/visible label); `clearSearch()` resets listPage 0 and page/scroll; verify key navigation/page after search.
4. Keep store search unchanged (already default order); add regression test/assertion: after clearing, `notes` equals `listNotes()` default order and e-ink page is 0; test clearSearch method in JVM/instrumentation + live adb (type query, tap ×, screenshot top of list and first item; also Unicode/tag search still pass).

Acceptance: one tap clears query and restores full list at top in default order on standard + e-ink; no stale filtered results; existing search tests green.

### WS-8 — Android keyboard/IME (MC-9)

Implementation:
1. `MainActivity.kt`: call `enableEdgeToEdge()` before `setContent` (from `androidx.activity.enableEdgeToEdge`); update `applySystemBars` to stop relying on deprecated `statusBarColor`/`navigationBarColor` under edge-to-edge while preserving dark/light icon appearance and e-ink white background (use `WindowCompat.getInsetsController(...).isAppearanceLightStatusBars/NavigationBars` and appropriate system bar style); keep manifest `android:windowSoftInputMode="adjustResize"` (already present; do not call `SOFT_INPUT_ADJUST_RESIZE` in code).
2. Apply IME insets per Android guidance: in `EditorScreen` (Scaffold default contentWindowInsets doesn't include IME): `Column(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding().padding(12.dp))` (imePadding before any scroll). In `EinkEditorScreen`: wrap its content container with `.imePadding()`/`windowInsetsPadding(WindowInsets.ime)` as appropriate for its `EinkScreen` column; inspect/verify no double padding. Apply `imePadding()`/contentWindowInsets to `ListScreen` search/footer and `SettingsScreen`/e-ink settings so keyboard doesn't cover active fields; keep `Scaffold` padding consumed correctly.
3. Focus visibility: add `BringIntoViewRequester` + `onFocusChanged`/`LaunchedEffect` or `bringIntoViewRequester.bringIntoView()` for body/tags fields on focus and IME show; ensure editor body keeps weight and can scroll when small height; footer actions remain reachable or collapse secondary actions while keyboard open.
4. Verify on API 34 emulator (`mc_api34`) and Pixel 7a (Android 15/16) with soft keyboard shown: editor body, cursor, tags visible; footer reachable; rotation/font scale; draft retention (B1) still passes; e-ink layout checked on emulator e-ink mode; screenshots evidence.

Acceptance: keyboard no longer covers the note being edited; cursor/active field visible and content shrinks above IME; no double padding/cut-off on standard/e-ink; tests/live screenshots pass.

## 4. File touch map

| Area | Swift (macOS/iOS shared + views) | Kotlin/Android |
|---|---|---|
| Live styling tokenizer | `macos/Sources/MarkdownCityCore/Model/MarkdownSourceTokens.swift` (new), tests `MarkdownSourceTokenTests.swift` | `android/.../core/MarkdownSourceTokens.kt` (new), tests `MarkdownSourceTokenTest.kt` |
| Live-styled editors | `macos/Sources/MarkdownCity/Views.swift`, new `MarkdownSourceTextView.swift` (macOS), `ios/MarkdownCity/NoteDetailView.swift`, new wrapper file | `ui/Screens.kt`, `ui/EinkScreens.kt`, new `ui/MarkdownSourceTransformation.kt`, `ui/MarkdownView.kt` checkbox rendering |
| Default edit mode/settings | `AppModel.swift`, `Views.swift` SettingsView, `ios/MarkdownCity/SettingsView.swift` | `ui/AppViewModel.kt`, `ui/Screens.kt` SettingsScreen, `ui/EinkScreens.kt` EinkSettingsScreen |
| Save state | `AppModel.swift`, `SQLiteStore.swift`, both editor views/Settings | `ui/AppViewModel.kt`, `core/SQLiteStore.kt`, `ui/Screens.kt`, `ui/EinkScreens.kt` |
| Sync animation/edit-during-sync | `AppModel.swift`, `Views.swift`, `ios/MarkdownCity/NotesListView.swift`, `SQLiteStore.swift` lock, tests | `ui/AppViewModel.kt`, `ui/Screens.kt`, `ui/EinkScreens.kt`, `core/SQLiteStore.kt`, injection tests |
| Auto-sync on close | `AppModel.swift` shared close/session logic, settings views, `AppModelTests.swift` | `ui/AppViewModel.kt` (`goToList/openNote/delete/back/performPending`), settings, tests |
| Quick append todo | `MarkdownCityCore/Model/TodoAppend.swift` (new), `AppModel.swift`, `Views.swift`, `ios/MarkdownCity/NoteDetailView.swift`/`NotesListView.swift`, `MarkdownPreview` checkbox | `core/TodoAppend.kt` (new), `ui/AppViewModel.kt`, `ui/Screens.kt`, `ui/EinkScreens.kt`, `ui/MarkdownView.kt` |
| Android search/IME | — | `ui/AppViewModel.kt`, `ui/Screens.kt`, `ui/EinkScreens.kt`, `MainActivity.kt`, manifest unchanged (verify) |

## 5. Phases and sequencing

| Phase | Work | Exit criteria |
|---|---|---|
| 0 | Confirm plan; add decisions to `DECISIONS.md`/`PLAN.md`; spike macOS/iOS bridged text views (timeboxed) | Decisions recorded; spike validates typing/selection/IME/undo |
| 1 | Shared core foundations: Swift/Kotlin tokenizer + checkbox tokens; TodoAppend helpers; `hasPendingOutbox`; local settings keys; Swift `SQLiteStore` lock + concurrency test | Swift unit tests (`swift test`) and Android JVM tests green |
| 2 | Sync workstream: WS-4 (animation + edit-during-sync messaging/stub tests), WS-5 (auto-sync on close + settings + docs) | Swift/Kotlin tests + local-relay E2E; no data races |
| 3 | Editor workstream: WS-1 (macOS/iOS/Android live styling), WS-2 (default Edit), WS-3 (save state), WS-6 (quick-append todo + checkboxes) | Unit/widget tests + live screenshots on macOS, iOS, Android standard/e-ink |
| 4 | Android specifics: WS-7 (search clear/reset), WS-8 (IME/edge-to-edge) | Emulator `mc_api34` + Pixel 7a verification, screenshots |
| 5 | Full regression, evidence, docs, rebuilds | All verification gates below pass; evidence committed; artifacts rebuilt |

## 6. Verification plan

Automated:
- Swift: `(cd macos && swift test)` — existing `AppModelTests`, `SyncAndCryptoFlowTests`, plus new tokenizer, todo helper, settings/persistence, save-state, auto-sync-on-close, edit-during-sync/concurrency tests. Optionally run `swift test --sanitize=thread` for the concurrency test.
- Android JVM: `./scripts/test-android.sh` — new `MarkdownSourceTokenTest`, `TodoAppendTest`, ViewModel/search helper tests; preserve existing `VectorTest`, `MarkdownInlineTest`, `EinkTest`, etc.
- Android instrumentation: `(cd android && ./gradlew connectedDebugAndroidTest --console=plain)` on booted emulator + Pixel 7a where available — Compose UI tests for save-state, quick-add, search clear/reset, sync-progress state, editor IME screenshots; rerun existing agent-tooling/roster UI suites.
- iOS: `./scripts/test-ios.sh` (and `RUN_UI_TESTS=1` for XCUITests) — shared core tests, app unit tests, simulator build.
- Local-relay E2E: reuse/extend `scripts/e2e-ios-local-relay.sh` / local relay on `ws://127.0.0.1:7777` with capture: auto-sync on close publishes pending wrap; edit-during-sync save stays pending then publishes on next sync; outbox capture ciphertext-only (grep canaries/title/body/UUIDs outside ciphertext = 0); op projections converge; run `scripts/e2e-agent-tooling-local-relay.sh` if shared store/sync changes affect it.

Live/manual:
- Rebuild: `./scripts/build-macos-app.sh`, `./scripts/build-android-apk.sh`, `./scripts/build-ios-app.sh`, `./scripts/package-macos-dmg.sh`.
- Drive macOS with accessibility helper/AX tree + screenshots; Android with `scripts/adb_ui.py` (dump/tap/type/key/wait/screenshot) + `adb shell input` soft keyboard; iOS simulator XCUITests/screenshots.
- Capture evidence under `evidence/ux-audit/` (new subfolder e.g. `evidence/ux-audit/issue-plan/`) with `live-checks.md`, screenshots, relay capture analysis, DB state dumps.

Per-issue acceptance: each MC-1…MC-9 maps to at least one automated test and one live check in the evidence document.

## 7. Documentation updates

- `DECISIONS.md`: add decisions for D1–D9; amend #12/#27 for configurable close-triggered auto-sync (default on) while retaining explicit sync/outbox semantics and no background timer.
- `PLAN.md`: add milestone for this issue pass and verification summary once implemented.
- `README.md`: update sync behavior caveat text if it still says sync is strictly explicit; document new settings, quick-add behavior, live-styled editor, Android IME/edge-to-edge handling.
- `evidence/ux-audit/ux-improvements.md`: record MC-8 closes the Android clear-button part of #5; MC-4/MC-5 partially cover #17 sync progress (no cancellation in scope); MC-3 relates to #9 (unsaved/saved visibility); auto-sync-on-close is narrower than #2 (no periodic/background sync).
- `REPORT.md`: add implementation/verification section after execution; `GOAL_PROMPT.md` if a future implementation pass needs a prompt.

## 8. Risks and mitigations (no unresolved questions)

| Risk | Mitigation |
|---|---|
| Bridged `NSTextView`/`UITextView` regressions (cursor jump, undo, IME, paste/drop) | Timeboxed spike before integration; skip restyling while marked text; preserve selection/scroll; keep image picker/drop handlers; manual + automated tests; fallback overlay only if spike fails. |
| Android `VisualTransformation` deprecated in future Compose (1.13 docs) even though pinned 1.3.2/1.8.2 supports it | Isolate in one class; document migration to `TextFieldState` + `OutputTransformation` for future Compose upgrades; no behavior loss because transformation is style-only. |
| Swift store lock deadlock/perf regression | Use recursive lock; never hold over awaits; test nested calls (applyOperation→recomputeNote→getNote); concurrency + existing test suites. |
| Auto-sync surprises/double syncs | Local setting default on; only after local session change; defer flag avoids overlapping syncs; no timer; tests for edited/unedited/discard/setting-off. |
| Android edge-to-edge visual regressions in e-ink/nav bars | Preserve appearance icon flags and white e-ink background; verify screenshots on emulator + Pixel 7a across light/dark/e-ink; avoid double padding via consumeWindowInsets. |
| Quick-add race with open dirty note/remote edit | Resolve target fresh from store; open dirty note append+save single op; clean reload; unit/integration tests; failure keeps draft. |
| Large notes styling performance | Tokenize per line with cached last text; benchmark large note in spike/live test; defer if needed. |

## 9. Definition of done

- All nine issues implemented on their listed surfaces with tests and live evidence; guardrails preserved (draft safety B1–B18, wire format `mc1`, encrypted outbox, 10 default relays, local-first non-blocking edit).
- `swift test`, `./scripts/test-android.sh`, Android instrumentation, `./scripts/test-ios.sh`, local-relay E2E all pass; rebuilt artifacts installed and live-checked; evidence/docs updated.

## 10. References / research basis

Repository evidence:
- `macos/Package.swift:52` (macOS 13 / iOS 17 deployment targets), `macos/Sources/MarkdownCityCore/Shared/AppModel.swift`, `macos/Sources/MarkdownCity/Views.swift`, `ios/MarkdownCity/NoteDetailView.swift`, `ios/MarkdownCity/NotesListView.swift`.
- `macos/Sources/MarkdownCityCore/Store/SQLiteStore.swift` (single sqlite3 connection, transactions, no lock), `macos/Sources/MarkdownCityCore/Sync/SyncEngine.swift:1422-1549` (sync phase 1 outbox snapshot), `android/app/src/main/java/city/markdown/core/SQLiteStore.kt` (`@Synchronized`, ordering), `.../core/SyncEngine.kt:1022` (outbox snapshot), `.../ui/AppViewModel.kt`, `.../ui/Screens.kt`, `.../ui/EinkScreens.kt`, `.../MainActivity.kt`, `android/app/src/main/AndroidManifest.xml`, `android/app/build.gradle.kts` (compile/targetSdk 36, Compose BOM 2025.05.01).
- `web/src/core/model/sourceTokens.ts`, `web/src/ui/components/MarkdownSourceEditor.tsx`, `web/README.md` (existing live-styled Markdown source editing reference).
- `docs/e-ink-ux-design-rules.md` R16 (no animation/spinners on e-ink), `docs/SYNC_SPEC.md`, `DECISIONS.md` #12/#27, `evidence/ux-audit/ux-improvements.md`, `README.md` test/build commands.
- Resolved library versions checked from `/Volumes/SSD/.gradle` cache: `androidx.compose.material3:material3-android:1.3.2`, `androidx.compose.foundation:foundation-android:1.8.2`, `androidx.compose.ui:ui-text-android:1.8.2` (javap AAR check: Material3 1.3.2 `OutlinedTextField` value-based with `visualTransformation`; foundation 1.8.2 `BasicTextField` supports `VisualTransformation` and state-based `OutputTransformation`).

External sources used:
- Android Developers — Migrate edge-to-edge guide (enableEdgeToEdge, manifest adjustResize, IME `imePadding` with Scaffold): https://developer.android.com/agents/skills/system/edge-to-edge/skill
- Android Developers — VisualTransformation reference (`OffsetMapping.Identity` for same-character-count transforms): https://developer.android.com/reference/kotlin/androidx/compose/ui/text/input/VisualTransformation
- Android Developers — Configure text fields (state-based `TextFieldState`/`OutputTransformation`, Compose 1.13 deprecation note): https://developer.android.com/develop/ui/compose/text/user-input
- Android Developers — OutlinedTextField reference (value overloads deprecated in newer versions; state overload replaces): https://developer.android.com/reference/kotlin/androidx/compose/material3/OutlinedTextField.composable

## 11. Follow-up fixes (2027-01-01)

After MC-1…MC-9, five follow-up issues from the problem log were fixed (the MC-F4 Inbox flow supersedes the quick-todo plan details in §3 WS-6):

| ID | Issue | Implementation |
|---|---|---|
| MC-F1 | CI rebuilds Apple artifacts even when Apple code did not change | `.github/workflows/ci.yml` `changes` job path-filters the `apple` job; always runs on `refs/tags/v*`, `workflow_dispatch`, missing/all-zero base or unavailable base/head, otherwise only when `macos/`, `ios/`, `shared/`, the four macOS/iOS scripts, or the workflow file changed |
| MC-F2 | Edit mode opens at end of file; wrapped heading lines overlap vertically | `AppModel.editorSession` resets macOS/iOS text views to selection 0 + top on document change (IME-safe retry); heading `minimumLineHeight`/`ParagraphStyle(lineHeight=...)` on macOS, iOS, Android |
| MC-F3 | Empty notes saved then deleted | New notes are lazy in-memory drafts (`isNewNoteDraft`); blank new drafts can't save and leave no op/tombstone; existing note can't be saved empty; Save/History/Delete/Publish states updated |
| MC-F4 | No quick inbox capture; quick todo added a checkbox | `InboxAppend` (Swift/Kotlin) appends plain text to newest `inbox` titled/tagged note or creates `# inbox`; UI renamed **Inbox** with placement next to Sync and `+` on all native surfaces incl. e-ink |
| MC-F5 | Android edit page overcrowded; editor not focused/scrolled into view | Standard and e-ink edit mode render only a full-screen `BasicTextField` with keyboard, initial cursor 0, focus/show/imePadding/bring-into-view; reading mode keeps existing chrome |

Automated verification (2027-01-01):
- `cd macos && swift test`: **159 tests, 0 failures**; `swift build`: passed.
- Android JVM (`./gradlew testDebugUnitTest assembleDebug compileDebugAndroidTestKotlin`): passed (includes `InboxAppendTest`, `MarkdownHeadingLineHeightTest`).
- Android instrumentation: `IssuePlanUiTest` **10/10 passed**; `AgentToolingUiTest` + `DevicesRosterUiTest` **9/9 passed** on `emulator-5554` (API 33).
- iOS: full `MarkdownCityUITests` class ran 6 tests — 5 passed, `testOfflineSyncFailureDetailsRetryAndPending` failed on relaunch because the DEBUG `--ui-testing-disable-auto-sync` hook overwrote the restored last-sync failure status; fixed in `MarkdownCityApp.swift` (only write when currently enabled), targeted rerun passed, and `QRAndRelayRoleUITests` passed. `./scripts/test-ios.sh` rerun after the final edits: shared package **159 tests**, app project **137 tests**, simulator build **passed** (`exit=0`), refreshing `dist/ios/MarkdownCity.app`.
- CI YAML parse check passed (`YAML OK`); the inline path-filter shell was simulated in a temp git repo for web-only, Apple-change, version tag, manual dispatch, zero-base, unknown-base, and PR cases (results in `evidence/ux-audit/issue-plan/followup/ci-path-filter.txt`). No GitHub Actions run was performed.
- Live macOS verification with a scratch release build and isolated `/tmp/mc-five-verify.sqlite`: editor opens at top, wrapped heading spacing clean, blank new draft not persisted, toolbar order `+`, Inbox, Sync, Settings, Inbox appended `# inbox\nbuy milk` then `\ncall plumber` as plain text on the same note; screenshots in `evidence/ux-audit/issue-plan/followup/macos/`.
- Live Android verification on the debug build (`city.markdown.debug`) on `emulator-5554`: toolbar order search, Sync, Inbox, `+`; New note opens a full-screen focused edit box with only the keyboard; typed wrapped ATX heading rendered with clean line spacing; saving then reopening the note returned the focused minimal editor at the top; screenshots in `evidence/ux-audit/issue-plan/followup/android/`.

- Apple Developer Documentation — SwiftUI `TextEditor(text:selection:)` with `AttributedString` (iOS 26.0+/macOS 26.0+): https://developer.apple.com/documentation/swiftui/texteditor/init(text:selection:)
- Apple Developer Documentation — `symbolEffect` availability (iOS 17.0+/macOS 14.0+): https://developer.apple.com/documentation/swiftui/contenttransition/symboleffect
