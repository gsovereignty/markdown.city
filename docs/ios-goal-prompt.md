# Goal: Port Markdown City to iOS (v1, feature parity with macOS)

Workspace: `/Volumes/SSD/git/markdown.city-worktrees/ios-app` (worktree on branch `feature/ios-app`, based on `main` @ `92ca69c`).
Canonical plan: `docs/ios-port-plan.md` in this worktree — read it first and follow it.
Reference implementations: `macos/` (Swift/SwiftUI app + `MarkdownCityCore`), `android/` (Kotlin/Compose), `docs/SYNC_SPEC.md` (normative wire format), `shared/vectors/vectors.json`, `relay/`, `scripts/`, `evidence/`.

## Objective

Ship an iOS 17+ SwiftUI app in `ios/` that is feature-parity with the current macOS app and interoperates with macOS and Android over the existing Note Operation sync format (wire id `mc1`):

- Local-first notes in SQLite: create, read, edit, delete, list, search (title/body/tags), tags, derived titles from markdown heading.
- Reading mode with markdown blocks and GFM pipe tables; editing mode for body/tags; Save/Discard/Cancel unsaved-changes guard; draft-safe reconciliation of open notes after sync/selection.
- Explicit Sync (never background): publish pending outbox wraps, fetch `#p` kind-1059 wraps, dedupe/validate/decrypt/apply, deterministic LWW conflict rule, resurrected-title reporting, per-relay status, persisted last sync, Retry, pending count.
- Settings: npub display, nsec reveal/copy/import (`nsec1…` or 64-hex) with replacement warning when local notes/outbox exist, relay editor with validation + reset to the 10 default relays, device id.
- Shared identity with macOS/Android via nsec import; all local data persists across relaunch; fully usable offline.

## Confirmed decisions (binding — see plan §6)

- **D1:** Vendor libsecp256k1 **0.6.0** official C source (MIT, pinned source + checksum + LICENSE) as a SwiftPM C target named `CSecp256k1`; compile ECDH + extrakeys + schnorrsig modules. Do not link the macOS-only Homebrew archive; remove `/opt/homebrew` paths and `unsafeFlags`. XCFramework is only an M0 fallback if vendored compilation is blocked. Keep `Crypto/Secp256k1.swift` public API unchanged.
- **D2:** Extract shared logic: `AppModel` (injected clipboard closure, `@MainActor`) and the markdown block parser move into shared code used by both macOS and iOS. Keep the macOS app compiling and behaviorally unchanged.
- **D3:** Bundle id `city.markdown.ios`, display name "Markdown City", minimum iOS 17.0, universal iPhone + iPad, Swift 5 language mode.
- **D4:** V1 deliverable is an unsigned **simulator** build at `dist/ios/MarkdownCity.app` (`CODE_SIGNING_ALLOWED=NO`). Physical-device/archive signing is out of scope (a follow-up).
- **D5:** Checked-in hand-authored minimal `ios/MarkdownCity.xcodeproj` (project.pbxproj committed). No XcodeGen/Tuist dependency.
- Baseline: identity stays in sandbox SQLite (not Keychain in v1); Swift 5 language mode + `@MainActor` model, sync off the main thread; keep `macos/Package.swift` as the multiplatform package path.

## Out of scope

CLI on iOS, Android e-ink mode, background/periodic sync, App Store/TestFlight/IPA distribution, Keychain migration, any change to `docs/SYNC_SPEC.md`/`shared/vectors/vectors.json`/wire format/encryption, changing the 10 default relays, editing other worktrees.

## Toolchain / environment

- Xcode 26.5 (17F42), Swift 6.3.2, iOS 26.5 SDK; simulators include iPhone 17 / 17 Pro / 17e.
- Use `/Volumes/SSD/DerivedData/markdown-city-ios` for Xcode derived data.
- No xcodegen/tuist installed; no git remote. `APPLE_TEAM_ID` is present but device signing is not part of acceptance.
- Fetching libsecp256k1 source needs a one-time network download; pin the downloaded source/hash and commit LICENSE.

## Tasks (in order; M0 is a risk gate)

### M0 — Multiplatform package + crypto
1. Vendor libsecp256k1 0.6.0 source under `macos/Sources/CSecp256k1/vendor` (LICENSE included, upstream version/hash pinned).
2. Convert `CSecp256k1` from systemLibrary to a SwiftPM C target (compile `src/secp256k1.c`, `src/precomputed_ecmult*.c`, modules; defines `ENABLE_MODULE_ECDH=1`, `ENABLE_MODULE_EXTRAKEYS=1`, `ENABLE_MODULE_SCHNORRSIG=1`; local public headers; `shim.h` uses relative includes and keeps `mc_ecdh_x` helper).
3. Remove `unsafeFlags` and Homebrew paths; link SQLite safely (`.linkedLibrary("sqlite3")` or small systemLibrary target).
4. Add `.iOS(.v17)` to `macos/Package.swift`.
5. Verify `(cd macos && swift test)` passes on macOS, and run the core XCTest suite on iOS Simulator with `xcodebuild test` (e.g. `-scheme MarkdownCityCore -destination 'platform=iOS Simulator,name=iPhone 17'`).

Acceptance: both macOS and iOS-simulator runs execute the shared-vector/crypto/wrap/conflict/leak-canary tests successfully.

### M1 — Shared logic extraction
1. Replace AppModel's `NSPasteboard` use with an injected clipboard closure/protocol; reuse for `UIPasteboard` on iOS and `NSPasteboard` on macOS.
2. Move `AppModel` (`@MainActor`) and markdown block parser/inline rendering into shared code; update macOS app imports; keep existing macOS UI behavior and accessibility ids intact.
3. Keep/add tests for moved logic; `cd macos && swift test` green.

### M2 — iOS project + build plumbing
1. Create `ios/MarkdownCity.xcodeproj` (app target `MarkdownCity`, local package dependency on `../macos` product `MarkdownCityCore`, deployment target iOS 17.0, iPhone + iPad, Swift 5 mode, Info.plist generation settings, launch screen, scene manifest, AppIcon asset catalog 1024 PNG from existing icon art, AccentColor). No `--cli` path in iOS entry.
2. iOS DB path: `Application Support/MarkdownCity/markdowncity.sqlite` in the app sandbox.
3. Debug-only ATS local-networking exception for `ws://127.0.0.1:7777` local relay tests (public relays remain `wss://`).
4. Add `scripts/build-ios-app.sh` (xcodebuild simulator build with `CODE_SIGNING_ALLOWED=NO`, derived data on SSD, copy `.app` to `dist/ios/`) and `scripts/test-ios.sh` (simulator core tests + optional UI tests).
5. Accept: app launches on iPhone 17 simulator, creates DB in sandbox, generates identity on first run, shows empty note list.

### M3 — iOS UI (SwiftUI)
Implement the screens in plan §3 using the shared model/core:
- NavigationStack note list (searchable, rows with title/snippet/date/tags, status line with last sync/pending, toolbar New/Sync/Settings, Sync details entry; optional NavigationSplitView regular-width iPad).
- Reader-first note detail (existing notes open in Reading mode; new notes open in Edit), markdown rendering incl. GFM tables (horizontally scrollable on phone), tags editing, Save/Edit/Delete with confirmation dialog, unsaved-changes handling before switching/new note, draft-safe reconciliation.
- Settings sheet: identity card (npub, Reveal/Hide, Copy, Import + replacement warning alert), relay TextEditor with Save/Reset defaults/errors, device id, status message.
- Sync details sheet: Last synced, pending count, summary, per-relay status rows with icon/outcome/errors, Retry; progress while syncing.
- Mirror existing accessibility identifiers (`note-tags`, `settings-status`, `relay-status-N`, `sync-details-*`) and add iOS ids where needed for XCUITest.

Acceptance: drive all flows on simulator with screenshots: create/edit/save/read/delete/search/tags/preview/tables, settings identity reveal/copy/import warning, relay save/reset/validation, sync summary/details/retry, relaunch persistence.

### M4 — End-to-end verification
1. Run local relay (`node relay/relay.js --port 7777 --capture ...`) and capture JSONL; pair iOS simulator with macOS CLI (or a second simulator/db path) using the same nsec; create/edit/delete from each side; confirm convergence, tombstones, duplicate/order-independent apply, pending outbox retry after failed relay, and no plaintext canary in the capture (reuse existing analysis scripts).
2. Verify offline edits + relaunch + pending count, then sync with local relay.
3. Add XCUITest coverage for main flows; save screenshots/evidence under `evidence/ios/`.

### M5 — Documentation and artifacts
1. Update `README.md` (iOS requirements, build/test/run, DB path, simctl + local relay from simulator), `DECISIONS.md` (vendored secp256k1, iOS target/bundle id, shared model, identity in sandbox SQLite, simulator deliverable), `PLAN.md`/`REPORT.md`, `evidence/README.md` (iOS section).
2. Keep `docs/ios-port-plan.md` accurate if implementation details change.
3. Report what shipped, what was tested, exact commands/results, and caveats honestly (physical device signing not done, relay caveats inherited, etc.).

## Guardrails

- Do not change `docs/SYNC_SPEC.md`, `shared/vectors/vectors.json`, the Note Operation wire format (`mc1`), NIP-44/NIP-59 layering, or conflict rule.
- Keep all published events ciphertext-only NIP-44 v2 / NIP-59 gift wraps; no plaintext leaks in logs/captures.
- Keep local-first behavior and the 10 default relays.
- Do not regress existing macOS behavior/tests or the Android app; do not modify other worktrees.
- No hardcoded secrets; do not commit libsecp256k1 license-unaware copies or remove attribution.
- Keep edits scoped to this worktree; avoid destructive git operations.

## Verification commands (minimum)

```bash
# macOS regression
(cd /Volumes/SSD/git/markdown.city-worktrees/ios-app/macos && swift test)

# iOS simulator core tests
xcodebuild test -project ios/MarkdownCity.xcodeproj -scheme MarkdownCity -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath /Volumes/SSD/DerivedData/markdown-city-ios

# Build simulator app
./scripts/build-ios-app.sh

# Local relay E2E (example)
node relay/relay.js --port 7777 --capture /Volumes/SSD/git/markdown.city-worktrees/ios-app/relay/capture/ios-e2e.jsonl
```

Deliverables: working `ios/` app project, updated multiplatform Swift package, build/test scripts, simulator app under `dist/ios/`, tests + evidence under `evidence/ios/`, updated docs. Do not claim completion without running the verification above.
