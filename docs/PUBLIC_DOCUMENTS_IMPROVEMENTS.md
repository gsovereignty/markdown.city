# Public Document Improvements from bignot.es

Status: implemented across web, macOS/iOS, and Android (P0–P2; see [Implementation status](#implementation-status)). The research decisions are resolved in [Resolved decisions](#resolved-decisions).
Scope: public NIP-23 documents, in-app publishing, Blossom media, and the public web reader.
Related docs: [PUBLIC_DOCUMENTS_SPEC.md](PUBLIC_DOCUMENTS_SPEC.md), [PUBLIC_MARKDOWN_PROPOSAL.md](PUBLIC_MARKDOWN_PROPOSAL.md).

bignot.es is a useful reference because it treats publishing as a durable multi-destination
delivery process, keeps documents verifiable and reusable, and adopts the Nostr long-form media
conventions. Its public documentation describes:

- every article as a signed NIP-23 `kind: 30023` event on `wss://bignot.es`;
- publishing to bignot.es first, then every write relay in the author’s `kind: 10002` list;
- images uploaded to Blossom while writing, then copied on publish to every Blossom server in the
  author’s `kind: 10063` list;
- a missed relay or media server treated as a “gap with Try again”, not a failed publish;
- “Save and Publish know what really changed” (typing and deleting a letter is not a change);
- prebuilt article pages that carry the signed events, Markdown copies (`.md`), Atom feed,
  sitemap, `llms.txt`, Open Graph metadata, and OPDS;
- NIP-19 `naddr` links, NIP-89 app offers for unknown `naddr` articles, and NIP-05 names;
- signer approval only right after an explicit user action, never on a timer or in the background;
- keeping the last five versions with compare/restore/delete and an address that stays stable.

This document lists every improvement worth adopting, in priority order, with the current gap,
proposed behavior, affected code, and test/acceptance expectations.

## Implementation status

| Area | Web | macOS / iOS | Android |
| --- | --- | --- | --- |
| P0-1 lookup failure preserves `published_at` | Implemented + unit/E2E tested | Implemented + tests | Implemented + tests |
| P0-2 partial delivery gaps, exact-event retry | Implemented + unit/E2E tested | Implemented + tests | Implemented + tests |
| P0-3 idempotent unchanged publish | Implemented + unit/E2E tested | Implemented + tests | Implemented + tests |
| P1-1 Blossom core, upload/mirror, kind 10063 settings sync, verified reader media | Implemented; deterministic vectors, unit tests, local mock + E2E | Implemented + core/UI tests | Implemented + core/UI tests |
| P1-2 hint-relay discovery + NIP-65 roles | Implemented + tests | n/a (publish-only) | n/a (publish-only) |
| P1-3 reader interop actions (naddr/nostr/raw/Markdown) | Implemented + E2E | n/a (publish-only) | n/a (publish-only) |
| P1-4 NIP-89 fallback for unknown naddr | Implemented + unit/E2E | n/a (publish-only) | n/a (publish-only) |
| P1-5 metadata (summary/cover/language/refs) | Implemented + tests | Implemented + tests | Implemented + tests |
| P2-1 live publish progress | Implemented (worker progress RPC) + unit/E2E | Implemented + tests | Implemented + tests |
| P2-2 published-vs-local state, diff, restore into draft | Implemented + E2E | Implemented + tests | Implemented + tests |
| P2-3 optional author display names / NIP-05 | Implemented + tests | n/a (publish-only) | n/a (publish-only) |
| P2-4 prebuilt copies/feeds/OG architecture | Documented below; in-app parity (Markdown copy/download, raw event JSON, nostr URI, reading view) implemented; static/edge prebuild intentionally deferred | — | — |
| P2-5 media list reconciliation, privacy docs, SW no media cache | Implemented + tests + README/spec | Implemented + tests | Implemented + tests |

Follow-up review also added Blossom `OPTIONS` capability discovery and NIP-65 `kind 10002`
thin-list protection (thin newer remote lists never drop local entries; merged lists republish on
the same Sync) across web, Apple, and Android.

## Baseline already aligned with bignot.es

- NIP-23 `kind: 30023`, Markdown content, stable `d` = note UUID, `published_at` preserved on
  republish, `created_at` strictly increasing, NIP-19 `naddr` with relay hints.
- NIP-65 write-relay distribution and author `kind: 10002` discovery in the reader.
- Identity key stays in the worker/native core; public reader creates no identity, opens no
  IndexedDB, starts no worker, and signs nothing.
- Explicit confirmation before publish; no local note/outbox mutation during publish; strict CSP,
  raw HTML disabled; cross-platform bounds/sanitization and deterministic vectors.
- Local-first drafts, explicit Save, per-note version history/restore, and dirty-note guard before
  publishing (stronger privacy than server-side drafts).

## Priority summary

| Priority | Improvement | Area |
| --- | --- | --- |
| P0 | Never reset `published_at` when the existing-event lookup fails | Publish correctness |
| P0 | Partial delivery as retryable gaps; retry the exact signed event only on failed relays | Publish delivery |
| P0 | Idempotent publish: detect unchanged title/body/tags and skip redundant events | Publish semantics |
| P1 | Adopt NIP-B7/Blossom media (`kind: 10063`, BUD upload/mirror, verified rendering) | Media |
| P1 | Discover author `kind: 10002`/ `10063` from hint relays and honor read/write roles | Reader discovery |
| P1 | Reader interop actions: copy `naddr`/`nostr:` URI/share link, raw event, Markdown copy/download | Reader interop |
| P1 | NIP-89 handler fallback when an `naddr` cannot be found | Reader interop |
| P1 | Richer NIP-23 metadata: optional `summary`, `image`, language, NIP-27 reference tags | Publish metadata |
| P2 | Live per-relay and per-media progress while sending | Publish UX |
| P2 | Show published-vs-local state, last published event and diff/restore context | Publish UX |
| P2 | Optional author display names (kind 0 / NIP-05) beside the npub | Reader UX |
| P2 | Prebuilt/readable copies, feeds, and link-preview architecture | Distribution/SEO |
| P2 | Blob mirroring gaps + retry in publish results; settings/10063 list reconciliation | Media/UX |

---

## P0-1. Never reset `published_at` when the existing-event lookup fails

**bignot practice:** publishing preserves the article’s original publication timestamp across
edits and only reports missed destinations as gaps.

**Current gap:** in `web/src/core/public/publish.ts` (`fetchExistingDocument`), failed relay
fetches are ignored with `Promise.allSettled`. If every lookup fails, the function returns `null`
and the publish path treats it as a first publication: `published_at = now` and
`created_at = max(now, updatedAt)`. A temporary relay outage can therefore reset
`published_at` or emit an event older than a still-stored remote event, which relays may ignore or
which may lose reader selection. The Swift and Kotlin implementations mirror this behavior.

**Proposed behavior:**

- Distinguish three outcomes: existing event found, no existing event found (at least one relay
  answered), and lookup failed (every relay errored).
- On complete lookup failure, do not publish. Return a retryable failure
  (e.g. `lookup-failed`, “Couldn’t check whether this note was already published. Try again.”).
- When some relays answer and none has an event, proceed. Optionally also check the app’s broader
  read/default relay set for an existing event before concluding this is a first publication.
- Preserve the existing `published_at` and strictly newer `created_at` whenever an existing
  event is found.
- Reflect the same behavior in the publish result codes and UI copy on all platforms.

**Files:** `web/src/core/public/publish.ts`, `macos/Sources/MarkdownCityCore/Sync/PublicDocument.swift`,
`android/app/src/main/java/city/markdown/core/PublicDocument.kt`, publish dialogs/tests.

**Acceptance:** tests where all write-relay lookups reject expect a `lookup-failed` result, no
relay publish calls, and no local mutation; a successful lookup with no event still publishes as a
first publication; republish preserves `published_at`.

## P0-2. Treat partial delivery as retryable gaps

**bignot practice:** “A relay or server that misses it is shown as a gap with Try again, not a
failed publish.”

**Current gap:** we already report per-relay outcomes, but a success result with failed relays only
offers `Close`. The `Try again` action exists only when zero relays acknowledge, and retrying
re-runs the whole publish: it fetches the newly published event, bumps `created_at` again, and
may re-resolve new timestamps/media. Missing relays are not retried individually.

**Proposed behavior:**

- Keep success when at least one relay acknowledges; mark failed relays as gaps.
- Add a **Retry failed relays** action that resends the **exact same signed event JSON** to the
  failed relays only and merges the new outcomes. Do not create a new event/timestamp.
- If relays are retried and succeed, merge the newly acknowledged relays into the relay hint set
  (dedupe, keep the original order first, cap at 4) and re-encode `naddr`. The event JSON, event id,
  `created_at`, `published_at`, and document coordinate (`30023:<pubkey>:<d>`) stay unchanged;
  previously shared `naddr` links remain valid (see [Resolved decisions](#resolved-decisions)).
- Extend the same pattern to Blossom media destinations (see P1-1).
- Retain the existing full retry for total failure.

**Files:** core publish result types/functions in TS/Swift/Kotlin, `PublishNoteDialog.tsx`,
`Views.swift`, `NoteDetailView.swift`, `Screens.kt`, `EinkScreens.kt`, `AppViewModel.kt`,
`AppModel.swift`, E2E selectors.

**Acceptance:** partial failure UI shows relay gap(s) with retry; clicking retry sends only the same
event JSON to failed relays; mock relay succeeds on retry; timestamps/event id do not change;
zero-ack failure still offers full `Try again`.

## P0-3. Idempotent publish / “no real change” detection

**bignot practice:** “Save and Publish know what really changed: typing a letter and deleting it is
not a change.”

**Current gap:** every publish click signs and broadcasts a new event and bumps `created_at`,
even when title, body, and tags are identical to the newest existing event.

**Proposed behavior:**

- After fetching the newest existing event, compare the sanitized title, raw Markdown body, and
  sanitized `t` tags. Ignore transport-only fields (`created_at`, `published_at`, `client`,
  event id/signature).
- If unchanged, return `unchanged: true` with the existing event id, `created_at`,
  `published_at`, `naddr`, and relay hints, without signing/broadcasting a duplicate.
- UI shows “Already published — no changes” with the share link; offer an explicit
  force/republish option only if needed for propagation to new relays (which should otherwise use
  gap retry).
- If content differs, publish a new event with increasing `created_at` and preserved
  `published_at`.
- Update `PUBLIC_DOCUMENTS_SPEC.md` and E2E expectations (currently republish always expects a
  `created_at` bump). Add tests for whitespace/typo edit → no event, real edit → new event,
  first publish → new event.

**Note:** comparing only normalized content/tags avoids false “unchanged” results from metadata
changes and keeps behavior deterministic across TS/Swift/Kotlin.

## P1-1. Adopt NIP-B7 / Blossom media

**bignot practice:** images are uploaded to a Blossom server while writing, copied on publish to
every server in the author’s `kind: 10063` list, rendered on article pages, and missing servers
are retryable gaps.

**Standards and exact wire behavior:**

- **NIP-B7**: clients SHOULD fetch author `kind: 10063` server lists and fall back across servers
  by SHA-256 when a blob URL is unavailable; verify SHA-256 of downloaded bytes.
- **BUD-03**: replaceable `kind: 10063` with empty content and ordered
  `["server", "https://…"]` tags (at least one tag; order = priority). On upload, use at least
  the first server; optionally upload/mirror to all.
- **BUD-01**: endpoints at server root; CORS `Access-Control-Allow-Origin: *`,
  `Access-Control-Allow-Headers: Authorization, *`; `GET/HEAD /<sha256>[.ext]`;
  `OPTIONS` advertises `Allow` and `Access-Control-Allow-Methods`; `X-Reason` diagnostics.
- **BUD-13** (preferred): `PUT /<sha256>` direct upload; `POST /<sha256>` mirror with plain-text
  source references one per line. **BUD-02** `PUT /upload` and **BUD-04** `PUT /mirror` are
  legacy fallbacks. Clients should discover capabilities with `OPTIONS`.
- **BUD-11**: authorization token is a signed Nostr event `kind: 24242` with readable
  `content`, future `expiration` tag, `t` = `upload`, optional `x` blob hashes and
  `server` domain names; sent as `Authorization: Nostr <base64url-no-padding>`.
- **BUD-06**: optional `HEAD /upload` preflight with `X-SHA-256`, `X-Content-Type`,
  `X-Content-Length`.

**Proposed behavior:**

1. **Shared core Blossom module** in TS, Swift, Kotlin with identical:
   - server URL validation (HTTPS, no credentials, bounded length/count; loopback HTTP for tests);
   - BUD-03 “last 64-hex occurrence” hash extraction;
   - `kind 10063` parse/build/validation;
   - `kind 24242` auth-token build/sign (key stays in worker/core) with short expiration and
     `x`/`server` scoping;
   - Blob Descriptor parsing and validation (`url`, `sha256`, `size`, `type`, `uploaded`);
   - upload: `OPTIONS` → `PUT /<sha256>` → legacy `PUT /upload`;
   - mirror: `POST /<sha256>` (BUD-13) → verified fetch + `PUT` fallback;
   - MIME allowlist (PNG/JPEG/WebP/GIF/AVIF), reject and never inline SVG or non-image types,
     maximum blob size 20 MiB per file, validate declared MIME plus magic bytes, SHA-256
     verification of bytes/responses, status-specific errors (`401`, `402`, `413`, `415`, `429`,
     hash mismatch) with `X-Reason`.

2. **Blossom server settings + `kind 10063` sync**
   - New **Media servers (Blossom)** settings section on web/macOS/iOS/Android: ordered HTTPS
     URLs, add/remove/reorder, validation.
   - Store in app settings, not note bodies or IndexedDB blobs.
   - Manage `kind 10063` with the same explicit-Sync lifecycle as the NIP-65 relay list:
     track last-published timestamp, fetch newest remote list, reconcile without letting a thin
     list silently overwrite a fuller remote list, and publish the local list on the next Sync.
   - No default third-party Blossom server baked into the apps; upload is disabled with guidance
     until the user configures one. (Headless web uploads need user/event-supplied URLs anyway
     because `check-dist.mjs` forbids literal `http(s)://` in `web/src`.)

3. **Editor image upload**
   - Web: image button plus paste/drop in the editor; bytes pass to the worker via RPC so hashing,
     auth signing, and HTTPS upload stay inside worker/core; insert Markdown `![alt](url)` at the
     cursor with progress/error reporting.
   - macOS/iOS: picker/paste/drop affordance, upload through native core, insert Markdown into the
     draft.
   - Android: picker in editor (e-ink behavior to decide), upload through core, insert Markdown.
   - Private note reading can remain inert initially; public reader renders verified Blossom images.
     If the editor inserts images, define whether the private reading view should render them too
     (recommended: keep private reading inert to preserve the no-remote-fetch guarantee, and rely
     on public preview/share to see them).

4. **Reader verified media rendering**
   - Replace inert image rendering in public documents (and render the NIP-23 `image` cover tag)
     with a `BlossomImage` component.
   - For URLs with a 64-hex hash: auto-load by fetching the original URL and verifying SHA-256;
     on failure, try each server in the author’s newest `kind 10063` list at `/<hash><ext>`,
     verifying every response before display. Fetch only over HTTPS (loopback HTTP only in
     dev/test), cap response bytes at 20 MiB, and validate the response MIME against the
     allowlist.
   - Fetch with `credentials: "omit"`, `referrerPolicy: "no-referrer"`, `cache: "no-store"`, and
     a bounded timeout; never send the document URL or any identity.
   - Display verified bytes through object URLs (revoke on unmount); show loading, source, and
     “Image unavailable” with retry. Keep SVG and other non-allowlisted types out of inline
     display.
   - Keep non-Blossom external image URLs inert in v1 (the existing inert token shows alt text and
     the URL); click-to-load can be considered later but is not required for interop.
   - Update footer/privacy disclosure: image fetching contacts Blossom servers and reveals the
     reader’s IP; no identity/IndexedDB/signing is added, and the Service Worker must not cache
     media.
   - Fetch author `kind 10063` only when media needs discovery/fallback; validate URLs.

5. **Publish media mirroring + gaps**
   - Extract bounded image references from the saved Markdown body and `image` tag; dedupe hashes.
   - Mirror uploaded blobs to every server in the author’s effective `kind 10063` list, using an
     existing source server and BUD-13 `POST /<sha256>` (fallback fetch+PUT).
   - Show media destinations in the publish confirmation when images are present, and include
     per-server media outcomes in publish results; media/relay gaps are retryable.
   - If images are non-Blossom URLs, warn that they will not be mirrored/copied.
   - Document event publishes if at least one relay acknowledges even if media gaps remain
     (matching bignot.es); media gaps remain visible and retryable.

6. **Web CSP/security decision (resolved: accept HTTPS widening)**
   - Widen production `connect-src` from `'self' wss:` to `'self' wss: https:`. Keep
     `img-src 'self' data: blob:`, `script-src 'self'`, `style-src 'self'`, and the other
     directives unchanged; verified bytes are fetched via `connect-src` and displayed through
     `blob:` object URLs.
   - The E2E/dev CSP additionally allows loopback `http://localhost:* http://127.0.0.1:*` for the
     local Blossom mock; production never allows plaintext HTTP.
   - Update `web/vite.config.ts`, `web/scripts/check-dist.mjs` expected CSP, `web/index.html`,
     deployment header docs, `web/e2e/security-pwa.spec.ts`, `web/README.md`, and the threat
     model. `check-dist` still passes because `https:` is a scheme source, not a third-party
     origin, and the `web/src` literal URL ban remains (use `new URL` protocol checks).
   - App-level URL validation still restricts Blossom targets to HTTPS public clearnet without
     credentials (plus loopback in dev/test).

**Files:** new `web/src/core/public/blossom.ts`, `web/src/core/public/fetchDocument.ts`,
`web/src/core/public/publish.ts`, worker/appService RPC, new media/settings UI, note/editor UIs,
`PublicDocumentView.tsx`, `check-dist.mjs`, `index.html`; new Swift/Kotlin Blossom modules,
settings/editor/publish views, tests; local Blossom mock in web E2E harness.

**Test vectors/coverage:** deterministic 10063 + 24242 events, hash extraction, descriptor
parsing; upload/mirror success/legacy fallback/error statuses; partial mirror gaps + retry;
10063 sync reconciliation; reader verified fetch + server fallback + hash-mismatch rejection;
CSP/check-dist audit; E2E upload → publish → fresh-context display; no identity/IndexedDB on
public routes.

## P1-2. Stronger reader discovery: hint relays and NIP-65 roles

**bignot practice:** publish to write relays from the author’s `10002`, read from the network of
relays and user lists.

**Current gap:** `fetchPublicDocument` queries author `kind: 10002` relay lists only from the base
relay set, not from validated `naddr`/`nevent` hint relays. If base relays are down but a hint
relay responds, discovery never runs. `fetchAuthorRelayList` also ignores NIP-65 role markers and
takes every `r` tag.

**Proposed behavior:**

- Fetch author relay lists (`10002`, and `10063` when media discovery is needed) from base relays
  plus validated hint relays concurrently; use whichever responds.
- For reading, prefer`r` tags with no marker or `read`; skip `write`-only relays. Keep
  publication targeting write relays separately.
- Keep caps (4 hints, 10 discovered relays) and dedupe; update unit tests for role markers and
  hint-only reachability.

## P1-3. Reader interop and verification actions

**bignot practice:** pages carry the signed events they were built from, offer Markdown copies and
`nostr:` links, and help readers open documents in other apps.

**Current gap:** our reader/result UI shows the event id and share link only after publish; the
reader has no copyable canonical `naddr`/nostr URI, raw event JSON, or Markdown copy/download.

**Proposed behavior:**

- Success view: show/copy canonical `naddr`, `nostr:naddr…` URI, share URL, and a collapsible
  raw signed event JSON (copy/download) to let readers verify what they read.
- Add “Copy Markdown” and “Download .md” (client-side Blob) using the fetched document content.
- Optionally add `#/a/<naddr>?relay=...` share preserving hints (already supported by routing).
- Keep all links inert/safe; no remote fetch for copy actions.
- Tests: URIs match expected decode, raw event JSON equals relay event, copy/download UI works.

## P1-4. NIP-89 fallback for unknown `naddr` documents

**bignot practice:** an `naddr` link to an article by someone else opens a preview of who wrote it
and offers apps that can show it via NIP-89.

**Current gap:** `not-found` is a dead end with relays tried and Retry.

**Proposed behavior:**

- On `not-found` for an `naddr`, query NIP-89 handler recommendations/info
  (`kind: 31989`/`kind: 31990`) from the relay set, validate HTTPS `web` handler URL templates,
  and show “Open in …” external links (with `rel=noopener noreferrer`, `target=_blank`).
- Never execute handler code or embed frames; treat metadata as untrusted; cap results/count.
- Keep Retry and Open Markdown City actions; show invalid-target without handler lookups.
- Tests with fake handler events and malformed/insecure URLs; E2E not-found state retains safety.

## P1-5. Richer NIP-23 metadata and reference tags

**bignot practice:** writers set cover, summary, topics, and article language; cards/mentions make
references usable in other Nostr apps.

**Current gap:** our builder emits `d`, `title`, `published_at`, `t`, `client`. Notes have no
summary/cover/language fields, and `nostr:` links in the body are not reflected as NIP-27
`e`/`a`/`p` reference tags.

**Proposed behavior:**

- Optional publish metadata: summary (≤300 bytes), cover image (validated URL, optionally
  Blossom-uploaded), and language. Language convention is resolved to NIP-32 self-labels:
  `["L","ISO-639-1"]` and `["l","<code>","ISO-639-1"]` (the exact tags used on bignot.es
  `kind: 30023` events and the language example in NIP-32). Validate a lowercase two-letter
  ISO 639-1 code, emit both tags only when language is set, and never invent a custom
  `language` tag. NIP-23 itself standardizes only `title`, `image`, `summary`, `published_at`
  (plus `t`).
- Extract bounded NIP-27/NIP-21 references from body content (`nostr:npub/note/nevent/naddr`) and
  emit validated `p`/`e`/`a` tags with relay hints where known; enforce total tag ≤100 and
  existing bounds; never leak content in tags beyond what is public in the body.
- UI: expose optional fields in publish confirmation/details (or note metadata) on all apps, with
  defaults omitted when empty; extend reader to render summary/cover (cover via Blossom verified
  media pipeline) and language when present.
- Tests: byte clamps, optional fields absent when empty, reference parsing edge cases (invalid,
  duplicates, kind mismatch), NIP-23 reader parsing.

## P2-1. Live publish progress and per-destination status

**bignot practice:** each destination is shown as it sends.

**Current gap:** our busy state shows “Publishing to N relay(s)…” until all promises settle, then
shows outcomes at once.

**Proposed behavior:** stream per-relay and per-media outcomes as each request completes (worker
events or incremental callbacks), showing pending/OK/error rows live. Keep final result semantics
and gap retry. Requires worker RPC streaming/event channel design on web and async progress
updates in Swift/Kotlin view models; test deterministic completion ordering.

## P2-2. Published-vs-local state and revisions

**bignot practice:** article versions with compare/restore/delete, drafts kept until publish, and
“an address that stays”.

**Current gap:** our note history exists, but the publish UI does not show which local saved
version is public, whether local edits are unpublished, or differences from the published event.

**Proposed behavior:**

- Track last-published reference (event id, `created_at`, `naddr`, remote relays) locally per
  note or return it from a lookup/preview action; show “Published [time] · no changes / N local
  changes” and allow diffing local saved note vs last published body/title.
- Keep explicit dirty-note guard before publish (do not publish unsaved drafts). Do not adopt
  bignot’s server-side drafts; keep local-first storage.
- Consider adding a “View public version” link that opens the share URL.
- Update local storage/schema if publication metadata is persisted; keep it out of relay-visible
  private sync data.

## P2-3. Optional author display names (kind 0 / NIP-05)

**bignot practice:** verified `name@bignot.es` addresses and display names alongside npub.

**Current gap:** generic reader shows only the raw `npub`; kind-0 display-name lookup was deferred.

**Proposed behavior:**

- Optionally fetch author kind-0 metadata / NIP-05 mapping from author relays and show a display
  name beside the hex pubkey/npub; clearly label unverified metadata and always keep the npub
  visible/copyable.
- Validate NIP-05 URLs/identifiers, bound response sizes, and never fetch during no-script/private
  contexts. Deduplicate with existing kind-50/66/relay code if available.
- Tests for spoofed/duplicate names, invalid NIP-05 documents, and npub fallback.

## P2-4. Prebuilt/readable copies, feeds, and link previews (architectural)

**bignot practice:** every article is prebuilt as plain HTML (works without scripts), has a
Markdown copy, Atom feed, sitemap, `llms.txt`, Open Graph metadata, and OPDS.

**Our constraint:** static hash-routed SPA with no backend and strict CSP. Arbitrary `#/a/<naddr>`
cannot be server-rendered or have per-article OG metadata from static hosting alone.

**Proposed options (choose later):**

- In-app parity that is feasible now: Copy/Download Markdown, raw event JSON, `nostr:` URI,
  printable reading view, and maybe Atom/JSON feed generated for a user’s own published notes
  client-side.
- For public project pages/SEO: optional small static/edge renderer or prebuild step that fetches
  selected published events at deploy time and emits `/a/<naddr>` HTML, `.md`, sitemap, and Open
  Graph tags; keep the hash SPA as the dynamic fallback. This changes hosting/build architecture
  and should be reviewed separately.
- Avoid weakening the static-only deployment contract in v1; document the limitation clearly.

## P2-5. Media list reconciliation and privacy details

- Apply the “thin list never overwrites a fuller one” rule to `kind 10063`, and the same rule is
  now implemented for NIP-65 `kind 10002` relay-list sync: a newer remote list with fewer entries
  merges remote-first with local-only entries and republishes on the same Sync, preserving order
  and never dropping local relays on stale/thin state (web, Apple, Android parity).
- Show media server list and last-sync state in settings; default empty, user configured.
- Update privacy docs/footer for image/media transport, and keep Service Worker from caching media
  (no relay/blob runtime caching).
- Consider media cache policy later (explicit, bounded, cleared with local data); v1 should use
  in-memory object URLs only.

## Test and gate checklist

- **Web:** `npm test`, `npm run typecheck`, `npm run build:e2e`, `npm run test:e2e` (all
  browsers), `npm run build`, `npm run check:dist`. Update CSP audit expectations and source
  hygiene for Blossom code; add a local Blossom mock server for E2E.
- **Apple:** add Blossom core tests and publish/sync tests; `swift test`, `swift build`;
  iOS simulator app build and `MarkdownCityTests` (register new test files in pbxproj).
- **Android:** unit tests for Blossom core, publish gaps, idempotence, 10063 sync;
  `./gradlew :app:testDebugUnitTest`.
- **Cross-language vectors:** deterministic `kind 10063`, `kind 24242`, hash extraction,
  Blob Descriptor, and publish outcomes shared by TS/Swift/Kotlin.

## Suggested delivery phases

1. **Correctness first (P0-1–P0-3):** lookup failure handling, gap retry with exact event JSON,
   idempotent publish; update spec/E2E; all platforms.
2. **Blossom core + read path (P1-1 read side, P1-2):** protocol modules, vectors, 10063 fetch,
   verified reader rendering, server fallback, CSP/privacy update; local mock server/E2E.
3. **Blossom write path (P1-1 write side):** settings/10063 sync, editor upload, publish mirroring
   and media gaps/retry across platforms.
4. **Reader interop (P1-3–P1-5):** naddr/nostr/raw/.md copy, NIP-89 fallback, metadata/ref tags.
5. **UX/polish (P2):** live progress, published-vs-local diff, optional names, media list/privacy
   refinements; evaluate prebuild/feeds separately.

## Resolved decisions

### 1. Web CSP: accept widening `connect-src` to HTTPS

**Decision:** Widen production `connect-src` from `'self' wss:` to `'self' wss: https:`.
Keep `img-src 'self' data: blob:`, `script-src 'self'`, `style-src 'self'`, and every other
directive unchanged. The E2E/dev CSP additionally allows loopback
`http://localhost:* http://127.0.0.1:*` for the local Blossom mock only; production never allows
plaintext HTTP.

**Why:**

- The current CSP blocks all cross-origin HTTPS `fetch`/`XHR` and blocks direct external
  `<img>` loads. BUD upload/mirror and NIP-B7 byte verification (fetch bytes, verify SHA-256)
  cannot work without `connect-src` HTTPS. Verifying bytes and displaying them through a
  `blob:` object URL avoids widening `img-src`.
- The public reader is web-only today (the native apps publish but do not read public
  documents). Keeping web inert would mean no reader anywhere can show Blossom images, making
  the media plan unusable for its main audience.
- `wss:` already permits connections to any host, so `https:` does not create a categorically
  new exfiltration channel under the existing trust model. The remaining risk is reduced by
  app-level validation (HTTPS public clearnet, no credentials, loopback only in dev/test),
  `credentials: "omit"`, `referrerPolicy: "no-referrer"`, bounded response sizes/timeouts, and
  no Service Worker media caching.
- `check-dist.mjs` still passes: `https:` is a CSP scheme source, not a literal third-party
  origin, and the `web/src` ban on literal `http(s)://` remains in force. Use `new URL`
  protocol checks in Blossom code, matching the existing relay URL validation.

**Follow-through:** update `web/vite.config.ts`, `web/scripts/check-dist.mjs` expected CSP,
`web/index.html`, deployment header docs, `web/e2e/security-pwa.spec.ts`, and `web/README.md`
threat model. `img-src` stays `'self' data: blob:`.

### 2. Reader media: auto-load verified Blossom images; non-Blossom images inert in v1

**Decision:** Automatically load hash-addressed Blossom images (URL ending in a 64-hex SHA-256,
with or without an extension), verify the SHA-256 of the bytes before display, and fall back to
the author’s newest `kind 10063` servers at `/<hash><ext>` when the original URL fails. Keep
non-Blossom external image URLs inert in v1 (the existing inert token shows alt text and URL).
Click-to-load for non-Blossom URLs can be added later but is not required for interop.

**Why:**

- NIP-B7 says clients SHOULD look up the author’s `kind: 10063` list for missing blobs and
  SHOULD verify the SHA-256 of downloaded bytes. bignot.es renders article images directly, so
  click-to-load would not be bignot-like.
- A hash-addressed URL gives a concrete integrity check; arbitrary external URLs do not. Keeping
  non-Blossom URLs inert preserves the existing no-tracker guarantee for unverifiable images
  and avoids adding a second fetch path before the Blossom path is proven.
- Privacy must be explicit: fetching images contacts Blossom servers and reveals the reader’s
  IP. Use `credentials: "omit"`, `referrerPolicy: "no-referrer"`, `cache: "no-store"`, enforce
  HTTPS and the 20 MiB/MIME limits, create only `blob:` object URLs (revoke on unmount), and
  update the page footer and README. The public reader still creates no identity, opens no
  IndexedDB, starts no worker, and signs nothing; the Service Worker must not cache media.

### 3. Default Blossom server: none; user-configured only

**Decision:** Ship no default or hosted Blossom server. Upload and mirroring are disabled with
guidance until the user adds at least one ordered HTTPS Blossom server in settings. The author’s
`kind 10063` list comes only from the user’s configured servers and reconciled remote lists.
The reader uses the image URL and the author’s signed `kind 10063` list; it never adds a client
default.

**Why:** There is no Markdown City–owned Blossom service in the repository or deployment model.
Baking in a third-party server would tie uploads, privacy, retention, and availability to an
unrelated operator, and `check-dist.mjs` already forbids literal `http(s)://` URLs in
`web/src`. bignot.es can upload to `https://bignot.es` because it operates its own server and
lists it in the author’s `kind 10063`; Markdown City does not.

### 4. First delivery scope: P0 on all four apps; Blossom web reference first, then native write path

**Decision:** Implement the three P0 correctness changes across web, macOS/iOS, and Android
together (they are small, symmetric changes to existing publish logic and tests). For Blossom
(P1-1), build the web reference slice first — shared protocol vectors, verified reader media,
editor upload, publish mirroring, and the local Blossom mock — then port the write path
(upload/mirror, settings, `kind 10063` sync, media gaps/generation) to the Apple and Android
cores before declaring the feature complete. Native apps do not need a public reader because
their public-document work is publish-only.

**Why:** The reader is web-only, so the read path cannot be validated on native apps. The web
slice carries the highest uncertainty (CSP, worker boundary, Blob/object URLs, SHA-256, mock
server, browser UI), and validating it first prevents translating protocol or UI mistakes into
three codebases. Shared deterministic vectors and the cross-platform tests remain the parity
gate; do not ship a release that advertises Blossom publishing on a platform that lacks it.

### 5. Allowed media types and size: raster images up to 20 MiB; SVG excluded

**Decision:**

- Allowed MIME types: `image/png`, `image/jpeg`, `image/webp`, `image/gif`, `image/avif`.
- Maximum blob size: 20 MiB (20,971,520 bytes) per file, enforced by the client before upload and
  while streaming a download; check `Content-Length` when present and abort over the limit.
- SVG (`image/svg+xml`) is excluded from upload and from inline rendering; if ever supported,
  it is link-only. Non-image types (PDF, audio, video, archives) are out of scope for v1.
- Validate declared MIME and magic bytes at upload/read; build display Blobs only with an
  allowlisted MIME type. Surface server `413`/`415`/`X-Reason` failures as per-file,
  retryable errors.

**Why:** These are the raster formats supported by mainstream browsers and referenced by common
Blossom servers. 20 MiB matches the free-tier ceiling of a widely used public server
(blossom.band) and is below the limits of larger services (nostrmedia lists 125 MB; the reference
blossom-server defaults to 2 GB), so most users can upload from any configured server while
still bounding memory and abuse. Servers may enforce lower limits, which the client reports
rather than silently resizing. Excluding SVG avoids script/external-resource and XML edge cases
in an untrusted-media path; GIF and AVIF stay allowed because mainstream browsers decode them
and the per-file size cap bounds their cost.

### 6. Language tag convention: NIP-32 `L`/`l` labels in the `ISO-639-1` namespace

**Decision:** Use NIP-32 self-label tags exactly as observed on bignot.es `kind: 30023` events:

```json
["L", "ISO-639-1"]
["l", "en", "ISO-639-1"]
```

Add both tags only when the optional language field is set to a validated lowercase two-letter
ISO 639-1 code; omit a custom `language` tag. The reader recognizes the `l` tag scoped by
`ISO-639-1` (and the matching `L` namespace) and displays the language when present. The two
tags count toward the existing total-tag cap of 100.

**Why:** NIP-23 itself defines only `title`, `image`, `summary`, `published_at`, and `t`; it
does not define a language tag. NIP-32’s own language example is exactly the `ISO-639-1`
namespace pair above, and live bignot.es `kind: 30023` events carry the same `["L","ISO-639-1"]`
+ `["l","<code>","ISO-639-1"]` tags. This is standard and interoperable rather than invented.

### 7. `naddr` relay hints after gap retry: update hints, keep the document address stable

**Decision:** After a gap retry succeeds, merge the newly acknowledged relays into the relay
hint set (dedupe, preserve the original acknowledged order first, then newly acknowledged
relays, cap at 4) and re-encode `naddr` and the displayed share link. The signed event JSON,
event id, `created_at`, `published_at`, and document coordinate
(`30023:<pubkey>:<d>`) do not change.

**Why:** NIP-19 relay hints are optional locator metadata, not the document’s identity; the
stable identity is the addressable-event coordinate (`kind`, pubkey, `d`). Adding a recovered
relay to new share links improves discoverability, while previously shared `naddr` links remain
valid because the relays they name still hold the same event and decode to the same coordinate.
The retry still sends only the exact original event JSON to the failed relays. Tests should
assert the event id/timestamps are unchanged and that old and new `naddr` values decode to the
same coordinate, with the new hint set reflecting the newly acknowledged relay.

## Public Blossom server candidates (verified 2027-01-01)

The public servers below were checked with read-only `OPTIONS` / `HEAD` / `GET` requests on
2027-01-01 (no test writes were sent). Public server policies and limits change; the client must
still rely on `OPTIONS`, `Allow`, `X-Reason`, and HTTP `401`/`402`/`413`/`415`/`429`
responses at runtime. Per resolved decision 3, none of these is a baked-in default: they are
documented suggestions users may add to **Media servers (Blossom)**.

| Server | CORS | Advertised `OPTIONS /<sha256>` | Notes |
| --- | --- | --- | --- |
| `https://cdn.nostrcheck.me` | `Access-Control-Allow-Origin: *` | GET, HEAD, PUT, POST, DELETE, OPTIONS | Advertises BUD-13 path upload/mirror; exposes `Allow` and `X-Reason`; `HEAD /upload` returns 401 requiring BUD-11 auth. Strong default suggestion. |
| `https://nostrcheck.me` | `*` | GET, HEAD, PUT, POST, DELETE, OPTIONS | Same service as above; legacy `PUT /upload` and `PUT /mirror` also advertised. |
| `https://blossom.band` | `*` | GET, HEAD, POST, PUT, DELETE, OPTIONS | BUD-11 auth required (401 with `X-Reason`); no `Allow` header observed; free tier 20 MiB, paid 100 MiB and SVG/PDF. Strong default suggestion. |
| `https://blssm.us` | `*` | GET, HEAD, POST, PUT, DELETE, OPTIONS | Auth required; exposes `X-Max-Upload-Size`, `X-Cashu`, `X-Lightning`, and `X-Reason`. Strong default suggestion. |
| `https://media.nostr.org.tr` | `*` | GET, HEAD, PUT, POST, DELETE, OPTIONS | Advertises upload and mirror; `HEAD /upload` returns 404 (no BUD-06); auth policy not verified. Candidate. |
| `https://blossom.circum.space` | `*` | GET, HEAD, PUT, DELETE, OPTIONS | Auth required (401 asks for a signed kind 24242 event); no POST mirroring; exposes `Sunset`. Candidate. |
| `https://blossom.ditto.pub` | `*` | GET, HEAD, PUT, DELETE, OPTIONS | Auth required (401, BUD-11); no POST mirroring. Candidate. |
| `https://cdn.hzrd149.com` | `*` | GET, HEAD, PUT, DELETE, OPTIONS | Auth required; reference blossom-server host; serves video too (client remains image-only). Candidate. |
| `https://nostr.download` | `*` | GET, HEAD, PUT, DELETE, OPTIONS | Auth required; no POST mirroring. Candidate. |
| `https://blossom.jumble.social` | `*` | GET, HEAD, PUT, DELETE, OPTIONS | Upload policy unverified (`HEAD /upload` 404); popular per Nostrdex. Candidate. |
| `https://nostr.media` | `*` | GET, PUT, DELETE | Auth required; OPTIONS does not advertise HEAD/POST and returns no `Allow`; GET/PUT/DELETE only. Candidate. |
| `https://blossom.primal.net` | `*` | GET, PUT, DELETE | Auth likely required; real blob HEAD works; no HEAD/POST mirroring and no `Allow`. Popular candidate. |
| `https://blossom.yakihonne.com` | `*` | GET, HEAD, PUT, DELETE, OPTIONS | Auth required; no POST mirroring (`OPTIONS /mirror` 403). Candidate. |
| `https://blossom.azzamo.media` | `*` | GET, HEAD, PUT, PATCH, DELETE, OPTIONS | `HEAD /upload` 200 without auth (open upload policy); no POST mirroring. Candidate. |
| `https://blossom.zobrak.net` | `*` | GET, HEAD, PUT, DELETE, OPTIONS | Auth required; intermittent `/upload` timeout observed. Candidate with availability caveat. |
| `https://blossom.data.haus` | `*` | GET, HEAD, PUT, DELETE, OPTIONS | Auth headers permitted; intermittent connection timeout observed. Candidate with availability caveat. |
| `https://blossom.syb.lol` | `*` | GET, HEAD, PUT, DELETE, OPTIONS | Auth required; no POST mirroring. Candidate. |
| `https://blossom.laantungir.net` | `*` | GET, POST, PUT, DELETE, HEAD, OPTIONS, PATCH | `HEAD /upload` 200; observed in live bignot.es article images and author lists; policy unverified. Candidate. |
| `https://cdn.satellite.earth` | echoes request `Origin` (tested `https://markdown.city` and `https://example.test`) | GET, POST, PUT, DELETE, HEAD, OPTIONS | No `Allow` header; `HEAD /upload` 404; supports methods per ACAM; read CORS works for echoed origins. Candidate with CORS caveat. |
| `https://bignot.es` | `*` | blob GET works; `OPTIONS /<sha256>` 404; `OPTIONS /upload` advertises PUT only | bignot.es's own Blossom server; observed in its `kind 10063` list and article images. Legacy `/upload` likely; do not assume BUD-13 path upload or mirroring. |

Observed in live `kind 10063` lists/events during the same probes: `https://bignot.es`,
`https://blossom.primal.net`, `https://cdn.satellite.earth`, `https://blossom.band`,
`https://blssm.us`, `https://cdn.hzrd149.com`, `https://nostr.media`, and
`https://blossom.laantungir.net`. `https://image.nostr.build` appears in article images but
advertises only GET/HEAD/OPTIONS (NIP-96-style CDN, not a Blossom upload endpoint).

Not recommended after probing:

- `https://nosto.re` — conflicting CORS headers (`Access-Control-Allow-Origin: *` together with
  `Access-Control-Allow-Credentials: true`) and inconsistent method lists.
- `https://0x0.happytavern.co`, `https://blossom.happytavern.co` — `OPTIONS /<sha256>` 404.
- `https://blossom.azzamo.net` — advertises only HEAD, DELETE, GET (no upload).
- `https://cdn.sovbit.host`, `https://files.v0l.io` — DNS did not resolve.
- `https://blossom.nogood.studio`, `https://void-cat` — connection timeout/unreachable.
- `https://image.nostr.build` — readable CDN, no upload method advertised.

## References

- [bignot.es llms.txt](https://bignot.es/llms.txt)
- [bignot.es — For people who know nostr](https://bignot.es/about/faq/nostr)
- [bignot.es — About](https://bignot.es/about)
- [bignot.es — Features](https://bignot.es/about/features)
- [bignot.es guide — Publish or revise](https://docs.bignot.es/write/publish.html)
- [bignot.es guide — Start writing](https://docs.bignot.es/write/start.html)
- [NIP-23](https://raw.githubusercontent.com/nostr-protocol/nips/master/23.md)
- [NIP-32](https://raw.githubusercontent.com/nostr-protocol/nips/master/32.md)
- [NIP-B7](https://raw.githubusercontent.com/nostr-protocol/nips/master/B7.md)
- [NIP-19](https://raw.githubusercontent.com/nostr-protocol/nips/master/19.md)
- [NIP-65](https://raw.githubusercontent.com/nostr-protocol/nips/master/65.md)
- [NIP-89](https://raw.githubusercontent.com/nostr-protocol/nips/master/89.md)
- [BUD-01](https://raw.githubusercontent.com/hzrd149/blossom/master/buds/01.md)
- [BUD-02](https://raw.githubusercontent.com/hzrd149/blossom/master/buds/02.md)
- [BUD-03](https://raw.githubusercontent.com/hzrd149/blossom/master/buds/03.md)
- [BUD-04](https://raw.githubusercontent.com/hzrd149/blossom/master/buds/04.md)
- [BUD-06](https://raw.githubusercontent.com/hzrd149/blossom/master/buds/06.md)
- [BUD-11](https://raw.githubusercontent.com/hzrd149/blossom/master/buds/11.md)
- [BUD-13](https://raw.githubusercontent.com/hzrd149/blossom/master/buds/13.md)
- [blossom.band](https://blossom.band/)
- [blossom-server config example](https://raw.githubusercontent.com/hzrd149/blossom-server/master/config.example.yml)
