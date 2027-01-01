# Public Markdown Documents Specification (NIP-23 over Nostr)

Status: normative for the Markdown City web reader and the in-app publish actions in the web,
macOS, iOS, and Android apps.
Proposal and research record: `docs/PUBLIC_MARKDOWN_PROPOSAL.md` (the original proposal described
a dedicated project publisher key; that model was superseded — see §1).
Reference implementations:
- Web: `web/src/core/public/` (including `blossom.ts`, `nip89.ts`, `authorProfile.ts`, `compare.ts`),
  `web/src/ui/public/`, `web/src/ui/components/PublishNoteDialog.tsx`,
  `web/src/ui/components/BlossomImageView.tsx`, `web/src/ui/components/MediaSettings.tsx`
- Apple core (macOS + iOS): `macos/Sources/MarkdownCityCore/Sync/PublicDocument.swift`,
  `macos/Sources/MarkdownCityCore/Sync/PublicPublish.swift`,
  `macos/Sources/MarkdownCityCore/Sync/Blossom.swift`,
  `macos/Sources/MarkdownCityCore/Shared/AppModel.swift`, `macos/Sources/MarkdownCity/Views.swift`,
  `ios/MarkdownCity/NoteDetailView.swift`, `ios/MarkdownCity/SettingsView.swift`
- Android: `android/app/src/main/java/city/markdown/core/PublicDocument.kt`,
  `android/app/src/main/java/city/markdown/core/Blossom.kt`,
  `android/app/src/main/java/city/markdown/core/Nip19.kt`,
  `android/app/src/main/java/city/markdown/core/PublicCompare.kt`,
  `android/app/src/main/java/city/markdown/core/PublicPublishStore.kt`,
  `android/app/src/main/java/city/markdown/ui/AppViewModel.kt`,
  `android/app/src/main/java/city/markdown/ui/Screens.kt`,
  `android/app/src/main/java/city/markdown/ui/EinkScreens.kt`

## 1. Scope

Public Markdown documents are signed NIP-23 `kind: 30023` addressable events stored on public
Nostr relays. They can be published from inside any Markdown City app from a saved note, and are
rendered read-only by the web app without an identity, IndexedDB, or worker.

In scope (v1):
- in-app publishing of a saved note as a NIP-23 document in the web, macOS, iOS, and Android apps;
- signing with the identity key of the Markdown City app that authored the note (the same identity
  used for private encrypted sync) — no dedicated project publisher key and no publisher allowlist;
- a generic `naddr` viewer, `nevent` snapshots, and per-relay publish outcomes;
- NIP-B7 / Blossom media: ordered `kind: 10063` server lists, editor image upload, publish
  mirroring with retryable per-server media gaps, and SHA-256-verified image rendering in the
  public reader (non-Blossom image URLs stay inert);
- richer NIP-23 metadata (optional `summary`, `image` cover, NIP-32 `ISO-639-1` language tags)
  and bounded NIP-27/NIP-21 reference tags;
- reader discovery from NIP-19 hint relays honoring NIP-65 read/write markers, interop actions
  (copy `naddr`, `nostr:` URI, share link, Markdown, raw event JSON; download `.md`/JSON),
  NIP-89 handler fallback on `not-found`, and optional kind-0 / NIP-05 author display names.

Out of scope (v1): a dedicated project publisher identity or CLI publishing tooling, pinned
`#/p/<slug>` routes, editing in the browser reader, comments/replies, embedded HTML/JavaScript,
search across public documents, client-side document caching, NIP-09 unpublishing from the app,
kind-0/kind-10002 profile publishing from the publish action, non-image Blossom blobs (audio,
video, PDF, SVG), per-article static prebuild/feeds/Open Graph rendering (see
`docs/PUBLIC_DOCUMENTS_IMPROVEMENTS.md` P2-4), and any change to the private encrypted sync path.
Deleting a note in Markdown City does not unpublish it (see §6).

## 2. Event format and bounds

A public document is a NIP-23 event:

```json
{
  "kind": 30023,
  "pubkey": "<app identity pubkey hex>",
  "created_at": 1798765200,
  "tags": [
    ["d", "<note id>"],
    ["title", "Launch Notes"],
    ["summary", "Optional summary"],
    ["image", "https://blossom.example/<sha256>.png"],
    ["published_at", "1798765200"],
    ["L", "ISO-639-1"],
    ["l", "en", "ISO-639-1"],
    ["t", "markdown"],
    ["t", "nostr"],
    ["p", "<referenced pubkey hex>"],
    ["a", "30023:<pubkey>:<d>", "<relay hint>"],
    ["client", "markdown-city"]
  ],
  "content": "# Launch Notes\n\n...raw Markdown...",
  "id": "...",
  "sig": "..."
}
```

Conventions:
- `d` is the note id (UUID), which matches the document address rule
  `^[a-z0-9][a-z0-9-]{0,63}$`. Using the note id keeps the address, `naddr`, and share link
  stable across edits and republishes. `d` is mandatory for events built by the apps and for
  events accepted by the reader.
- At most one `title`, one `summary`, one `image`, and one `published_at` are read (the first tag
  of each name, per NIP-23 tag ordering). `published_at` is set once at first publication and
  preserved across updates; `created_at` is the update time.
- `t` tags are sanitized from the note's tags: at most 10, each 1–48 UTF-8 bytes, no leading or
  trailing ASCII whitespace, no control characters, deduplicated in note order.
- `summary` is optional, sanitized (controls removed/whitespace collapsed), trimmed, and clamped
  to 300 UTF-8 bytes; omitted when empty.
- `image` (cover) is optional and must be a validated secure Blossom-style media URL (HTTPS public
  clearnet; loopback HTTP only in dev/test) of ≤ 2048 bytes, with a 64-hex SHA-256 in its pathname;
  omitted when empty. The reader fetches it through the verified Blossom media pipeline.
- Language is optional and uses NIP-32 self-labels in the `ISO-639-1` namespace:
  `["L","ISO-639-1"]` plus `["l","<lowercase two-letter code>","ISO-639-1"]`. Both tags are
  emitted only when a valid ISO 639-1 code is set; no custom `language` tag is emitted. The
  reader recognizes the `l` tag only when the matching `L` namespace is present.
- Bounded body references (`nostr:npub|nprofile|note|nevent|naddr`) become NIP-27 `p`/`e`/`a`
  tags with relay hints where the body/reference provides one. Duplicates merge the first
  available hint into the existing tag; at most 32 reference tags and at most 100 total tags.
- `client` is informational (`markdown-city`); the reader ignores unknown tags.
- Content is the note's raw Markdown with no HTML; raw HTML in the body is rendered as literal text.
- Updating a published note publishes a new event with the same `pubkey` and `d` and a strictly
  newer `created_at`; `published_at` is preserved (§5). If sanitized title, raw body, sanitized
  `t` tags, and the normalized metadata above match the newest existing event, publish returns
  `unchanged: true` and sends no new event.
- Media servers are shared separately as a replaceable `kind: 10063` event signed by the same
  identity: empty content and ordered `["server","https://…"]` tags (at most 16, HTTPS public
  clearnet; loopback only in dev/test). No default server is baked into any app.

Reader bounds (`web/src/core/public/nip23.ts`, mirrored in Swift and Kotlin); an event outside any
bound is rejected:

| Field | Bound |
| --- | --- |
| `kind` | exactly `30023` |
| `pubkey`, `id` | 64 lowercase hex characters |
| `created_at` | non-negative safe integer (seconds) |
| `content` | UTF-8 length ≤ 48 KiB (49,152 bytes); empty content allowed |
| signed event JSON | ≤ 120,000 UTF-8 bytes |
| `tags` | array of ≤ 100 tags; each ≤ 8 string elements, non-empty tag name |
| `d` | present (empty value allowed); UTF-8 length ≤ 128 bytes; no control characters |
| `title` | UTF-8 length ≤ 256 bytes; no control characters |
| `summary` | UTF-8 length ≤ 300 bytes; no control characters |
| `image` | UTF-8 length ≤ 2048 bytes; no control characters |
| `t` values | ≤ 10 values; each 1–48 UTF-8 bytes; trimmed; no control characters |
| language | parsed only from `["L","ISO-639-1"]` + `["l","<code>","ISO-639-1"]`; lowercase two-letter ISO 639-1; omitted otherwise |

Title resolution order: non-empty `title` tag, then the first ATX `# ` heading in the body, then
`d`, then `Untitled` (clamped to 256 UTF-8 bytes). `published_at` is read only when it matches
`^[0-9]{1,12}$` and is a non-negative safe integer; otherwise it is treated as absent.

Selection: highest `created_at` wins; equal timestamps break ties on the lexicographically lowest
event `id`. Duplicate events seen on multiple relays are the same `(pubkey, d)` addressable value.

### 2.1 Title and tag sanitation

All three implementations (TypeScript, Swift, Kotlin) sanitize identically before building tags:
1. ASCII whitespace runs (space, tab, LF, VT, FF, CR) collapse to a single internal space; leading
   and trailing whitespace is dropped.
2. Any other control character (`≤ 0x1f`, `0x7f`) is removed.
3. The result is clamped to the byte bound (title 256 bytes, tag 48 bytes) without splitting a
   Unicode scalar, then trimmed again.
4. Tags that become empty are dropped; duplicates are dropped; at most 10 tags are emitted.

## 3. Identity, signing, and key custody

- Public documents are signed with the app's existing identity key — the same secp256k1 key that
  authenticates private sync. The event `pubkey` is that identity's x-only public key, and the
  reader displays the author as its `npub`.
- The private key stays inside the platform's existing secret boundary: the web worker, the native
  core engine. It is never passed to UI code, CLI arguments, logs, or the web bundle.
- The reader still requires no identity: `#/a/` and `#/e/` routes never create or read a key and
  never sign.
- There is no dedicated project publisher key, no `PUBLISHER_PUBKEYS` allowlist, and no
  `content/` source directory. `web/src/core/public/config.ts` holds only the display
  `APP_NAME = "Markdown City"`.
- Publishing is an explicit, confirmed user action. The confirmation states that the note's title,
  body, and tags become public, shows the identity `npub` that will sign, lists the write relays,
  and warns that public posts can be copied and cached.
- Publishing does not modify local note state, create a note operation, or queue an encrypted sync
  outbox wrap. It only sends the signed plaintext kind-30023 event to write relays.

## 4. Routes

Hash routes (no server rewrite required; the static host and Service Worker serve `index.html`
for every `#/...` URL):

| Route | Meaning |
| --- | --- |
| `#/a/<naddr>` | Generic NIP-23 viewer for any author's document by NIP-19 `naddr` |
| `#/e/<nevent>` | Snapshot of a specific event by NIP-19 `nevent` |

Private routes (`#/`, `#/notes/...`, `#/settings`) are unchanged. `#/p/<slug>` was removed and
now falls through to the private app list route.

`?relay=` override: a hash query string (`#/a/<naddr>?relay=...`, repeats allowed, URL-encoded)
replaces the default base relay set for that page. At most 2 override relays are accepted; each must
be a public clearnet `wss://` URL (per `isPublicClearnetRelayURL`) or a loopback `ws://` URL
(`localhost`, `127.0.0.1`, `[::1]`) for local testing. Invalid or excess overrides fail with
`invalid-target`. Without an override the base set is `DEFAULT_RELAYS` from
`web/src/core/types.ts` (the shared 10-relay default list).

`router.ts` exposes `PublicRoute` (`public-naddr`, `public-nevent`), `isPublicRoute(route)`, and
extends `parseHash`, `routeToHash`, and `sameRoute` for the new kinds and relay query.

## 5. Publishing model

Publishing is implemented in pure core on each platform and invoked from the app UI:

- Web: `web/src/core/public/publish.ts` (`buildPublicDocumentEvent`, `publishPublicDocument`),
  called through the worker RPC `publishPublicNote` (`appService.publishPublicNote`).
- Apple: `PublicDocument.buildEvent` / `PublicDocument.publish` in
  `MarkdownCityCore`, called from `AppModel.startPublishPublic`.
- Android: `PublicDocument.buildEvent` / `PublicDocument.publish` in `city.markdown.core`,
  called from `AppViewModel.startPublishPublic`.

Shared behavior:
1. The note must exist and not be deleted, its id must match `^[a-z0-9][a-z0-9-]{0,63}$`, and its
   body must be ≤ 48 KiB UTF-8 (`invalid-note`, `content-too-large`).
2. Targets are the app's configured **write relays** (outbox relays from its relay list). If none
   are configured, fail with `no-relays`. No kind-0 profile or kind-10002 relay list is published.
3. Normalize optional publish metadata (summary, cover image, language) from the request or the
   note's stored publish metadata; invalid metadata fails with `invalid-note` before any network
   activity. Publish metadata is stored locally per note (settings key `publish_meta:<noteId>`)
   and is not relay-synced.
4. Before signing, fetch the newest existing valid kind-30023 event for the same
   `(pubkey, d)` from the write relays (verify signature and address; select newest
   `created_at`, lowest id tie). Outcomes:
   - **found**: compare sanitized title, raw body, sanitized `t` tags, and normalized metadata
     (summary, cover image, language). If unchanged, return `unchanged: true` with the existing
     event id, timestamps, `naddr`, relay hints, `media: []`, and `eventJson`, without signing
     or broadcasting;
   - **none**: at least one relay answered and none had an event — first publication;
   - **failed**: every lookup failed — return retryable `lookup-failed` ("Couldn't check whether
     this note was already published. Try again.") with no signing, publishing, or local mutation.
5. Timestamps: `nowSec = max(1, floor(nowMs / 1000))`;
   `created_at = max(nowSec, floor(note.updated_at_ms / 1000), existing.created_at + 1)` when an
   existing event is found, else `max(nowSec, floor(note.updated_at_ms / 1000))`.
   `published_at` = the existing event's valid `published_at` tag, else `max(1, existing.created_at)`
   when an existing event is found; otherwise `nowSec`.
6. Build and sign the event with the app identity key, including metadata and reference tags.
   The signed event JSON must be ≤ 120,000 UTF-8 bytes (`event-too-large`); content bound is
   checked before signing.
7. Publish the same signed JSON to every write relay concurrently and collect per-relay outcomes;
   emit progress events (`lookup done`, per-relay `start`/`ok`/`error`) as they occur. Any relay
   error is captured per relay; success requires at least one relay acknowledgement. If none
   acknowledge, fail with `publish-failed` and include the per-relay outcomes.
8. Mirror referenced Blossom images (Markdown body + cover image) to the ordered configured
   Blossom servers from the local `kind 10063` list (§5.2). A document stays successful if at
   least one relay acknowledged, even when media destinations fail; each failed destination is a
   retryable media gap.
9. On success, `relayHints` = acknowledged relays capped at 4, in write-order. Encode
   `naddr` (TLV: 0 identifier `d`, 1 relay hints, 2 author pubkey, 3 kind) with those hints and
   return `eventId`, `d`, `createdAt`, `publishedAt`, `naddr`, `relayHints`, per-relay
   outcomes, per-media outcomes, and `eventJson`.
10. Gap retry (`retryPublicDocumentPublish(eventJson, previousRelays, options)`) verifies the
    signed event, then resends the exact same event JSON only to failed relays and retries only
    failed media destinations using that event's image references. Merged outcomes preserve the
    original order. Newly acknowledged relays are appended after previously acknowledged relays
    (dedupe, cap 4) and `naddr`/share link are re-encoded; event id, timestamps, document
    coordinate, and event JSON stay unchanged. Media retries require the signing key for new
    BUD-11 auth headers and report per-destination errors otherwise.
11. Failure result codes: `invalid-note`, `content-too-large`, `event-too-large`, `no-relays`,
    `lookup-failed`, `publish-failed`. Failures before network publishing return an empty relay
    outcome list (lookup failure includes the per-relay lookup outcomes).

Share link:
- Web: `new URL("#/a/" + naddr, window.location.href).toString()` (current origin).
- macOS/iOS/Android: `https://markdown.city/#/a/<naddr>` (`PublicDocument.webOrigin` /
  `PublicDocument.WEB_ORIGIN`).

### 5.1 In-app publish flows

All four apps block publishing an unsaved draft with the message
`Save your changes before publishing.` and require an explicit confirmation before network activity.

| App | Entry point | Flow |
| --- | --- | --- |
| Web | `Publish…` button in the note pane top bar (accessible name `Publish note publicly`) | Dirty check → confirmation modal (title, public warning, identity npub, optional summary/cover/language fields, image reference preview + mirror targets/warnings, write relays, copy warning, published-vs-local state/diff when available) → `Publish` → worker RPC with live progress events → result modal |
| macOS | `Publish…` button (`publish-button`, globe icon) in the note editor | Confirmation dialog → result sheet bound while publishing or showing a result |
| iOS | `Publish` toolbar button (`publish-button`, globe icon) in the note detail view | Confirmation dialog → result sheet |
| Android | `Publish` button (`editor-publish`) in the editor and reading bars, including e-ink screens | Material confirmation dialog → result dialog; e-ink uses full-screen `EinkPublish*` dialogs |

Result presentation on every platform:
- While publishing: progress state and `Publishing to N relay(s)…`, with live pending/OK/error rows
  per relay and per media destination as progress events arrive (web: `.publish-live-list`, rows
  carry `data-progress-status="pending|ok|error"`). Retry shows `Retrying failed destinations…`.
- Success: `Published publicly`, acknowledgment count, per-relay outcomes (✓ / error), media
  destination outcomes when present, share link with `Copy link`, `naddr`, and event id;
  `Close`. If unchanged, the title is `Already published` and the result reports
  `Already published — no changes.` (`data-publish-unchanged="true"`).
- Success with gaps: relay and/or media failures are shown as gaps with a warning; the primary gap
  action is `Retry failed relays` when any relay failed, otherwise `Retry failed media`; retry
  merges outcomes and updates the share link/`naddr` hints when new relays acknowledge.
- Failure: `Couldn't publish` (or the specific message), per-relay outcomes when present,
  `Close` and `Try again`. `Try again` re-runs the publish for the same note, which refetches the
  existing event and recomputes timestamps. Lookup failure uses the message
  `Couldn't check whether this note was already published. Try again.` and no local mutation.
- Confirmation metadata fields on web: `#publish-summary`, `#publish-cover`,
  `#publish-language`; invalid metadata shows an inline error and disables `Publish`.
- Web editor image upload: `Insert image` button plus file input, paste, and drop into the
  Markdown editor; disabled with guidance when no Blossom servers are configured; inserts
  `![alt](url)` at the cursor. Media servers are configured in Settings → **Media servers
  (Blossom)** (`#media-server-url`, `Add server`, ordered list with move/remove, `Save media
  servers`, last-synced/pending status, no default server).

UI identifiers used by tests: web `#publish-share-url`, `.publish-naddr`, `.publish-event-id`,
`.publish-relay-list`, `.publish-media-list`, `.publish-media-ok`, `.publish-media-fail`,
`.publish-result[data-publish-ok]`, `.publish-result[data-publish-unchanged]`,
`.publish-state`, `.publish-state-unchanged`, `.publish-local-changes`, `.publish-diff-details`,
`.publish-diff-added`, `.publish-diff-removed`, `.publish-live-list`; Apple `publish-button`,
`publish-busy`, `publish-result-title`, `publish-share-url`, `publish-copy-link`,
`publish-naddr`, `publish-event-id`, `publish-close-button`, `publish-retry-button`,
`publish-relay-list`; Android `editor-publish`, `publish-confirm-dialog`, `publish-confirm`,
`publish-cancel`, `publish-blocked-dialog`, `publish-result-dialog`, `publish-busy`,
`publish-result-summary`, `publish-share-url`, `publish-copy-link`, `publish-naddr`,
`publish-event-id`, `publish-error`, `publish-relay-list`, `publish-close`, `publish-retry`.

### 5.2 Blossom media (`kind 10063`, upload, mirror, verified rendering)

Protocol module: `web/src/core/public/blossom.ts` (ported to Swift/Kotlin with identical
vectors). All Blossom targets are HTTPS public clearnet origins with no credentials, path, query,
or fragment; plaintext/loopback HTTP is accepted only when the host explicitly opts in for local
development/tests (the web worker enables it only in dev/E2E builds). At most 16 servers, deduped
and order-preserving; URL length ≤ 2048 bytes.

- **Server list settings and Sync:** settings are stored locally (`media_servers`,
  `media_list_dirty`, timestamps, pending event). On explicit Sync the app fetches its own newest
  `kind 10063` from configured relays (newest `created_at`, lowest id): a dirty local list whose
  `media_list_updated_at` is ≥ the remote `created_at` wins and republishes; a thinner newer
  remote list never overwrites a fuller local list — the union in remote-priority order is kept
  and marked dirty to republish; otherwise the remote list is adopted. Clearing the local list
  marks it clean and advances the last-seen timestamp without publishing an empty event, so the
  stale remote list is not re-imported. Pending signed events are reused only when the list is
  identical and `created_at` is newer than last-seen/last-published; otherwise a new event is
  signed with `max(now, lastSeen + 1, lastPublished + 1)`. Sync publishes the list to write relays
  and records `media_list_last_synced_at` when at least one acknowledges. The same thin-list
  protection applies to NIP-65 `kind 10002` relay-list reconciliation: a newer remote list with
  fewer entries than the local list is never adopted; remote entries stay first, local-only
  entries are appended, and the merged list is marked dirty and republished on that Sync.
- **MIME and size:** allowlist `image/png`, `image/jpeg`, `image/webp`, `image/gif`,
  `image/avif`; SVG and non-image types are rejected. Maximum blob size 20 MiB (20,971,520
  bytes), enforced before upload and while streaming downloads (`Content-Length` plus byte
  count abort). Declared MIME and magic bytes must both be allowlisted and agree.
- **Upload (editor → worker/core):** bytes are validated and SHA-256 hashed inside core.
  BUD-11 auth is a signed `kind 24242` event with readable content, `t=upload`, future
  `expiration` (≤ 3600 s, default 300 s), `x=<sha256>`, `server=<host>`, sent as
  `Authorization: Nostr <base64url-no-padding>`. Before uploading or mirroring, the client
  probes `OPTIONS /<sha256>` (unauthenticated, timeout capped at 5 s) and reads `Allow` or
  `Access-Control-Allow-Methods`; missing headers or a failed probe keep the legacy attempt order.
  If `PUT` is advertised, upload tries BUD-13 `PUT /<sha256>` then falls back to legacy
  `PUT /upload` on `404`/`405`/`501`; if methods are advertised without `PUT`, it goes
  directly to `PUT /upload`. A JSON Blob Descriptor (`url`, `sha256`, `size`, `type`, `uploaded`)
  is validated; empty body uses the derived descriptor; hash/size mismatches fail. Statuses map to
  `401/403 unauthorized`, `402 payment-required`, `413 too-large`, `415 unsupported`,
  `429 rate-limited`, with `X-Reason` text surfaced. The web app tries each configured server
  in order until one succeeds and inserts the Markdown image at the cursor.
- **Publish mirroring:** image URLs in the body and cover are extracted (≤ 32 scanned), grouped by
  their 64-hex hash (sources deduped), and split into hash-addressed Blossom images versus
  non-Blossom URLs. Non-Blossom URLs are not uploaded or mirrored and are called out in the
  confirmation. For each configured server × image hash, a destination that already equals a
  source URL on that server is recorded ok without network; otherwise, if the OPTIONS probe is
  unknown or advertises `POST`, mirror tries BUD-13 `POST /<sha256>` with newline-separated
  source URLs (≤ 8, plain-text body). When `POST` is not advertised it skips directly to the
  fallback: verified fetch (SHA-256 + MIME + size) then PUT upload using the cached probe result
  without a second OPTIONS request. Each destination produces
  `{server, sha256, ok, error, url}` in publish results and progress events; the document still
  succeeds when at least one relay acknowledges.
- **Reader verified media:** only URLs whose pathname contains a 64-hex hash (last occurrence) are
  auto-loaded; the extension after the hash, if any, is preserved for fallback. The reader fetches
  the original URL with `credentials: "omit"`, `referrerPolicy: "no-referrer"`,
  `cache: "no-store"`, a bounded timeout, and verifies SHA-256, allowlisted MIME magic/declared
  type, and the 20 MiB cap before creating a `blob:` object URL (revoked on unmount). On failure
  it lazily fetches the author's newest valid `kind 10063` from the page's relays and tries
  `<server>/<hash><ext>` in order, verifying every response. Loading, source caption
  (`Blossom: <url>`), error, and `Retry image` states are shown. Non-Blossom image URLs and
  disallowed schemes keep the inert `[Image: alt — URL]` token. The Service Worker never caches
  media.

### 5.3 Published-vs-local state and revisions

After a successful publish or gap retry the app stores a local per-note snapshot under settings
key `publish_state:<noteId>`: `eventId`, `d`, `createdAt`, `publishedAt`, `naddr`,
`relayHints`, relay outcomes, media outcomes, `eventJson`, sanitized title, raw body, tags,
normalized metadata, and `publishedLocallyAt`. It is local-only (included in encrypted backups via
settings export, never sent to relays or private sync wraps).

The publish dialog loads this snapshot (and stored metadata) and compares it with the saved note:
it shows `Last published <time> · event <id> · View public version` (link to `#/a/<naddr>`),
either `Published version matches this saved note — no local changes.` or
`Unpublished local changes: title, body, tags, summary, cover image, language.`, a line diff
(LCS over lines; documents over 400 lines fall back to block diff; counts as `+N / -M`), and
`Load published version into editor`, which restores the published body/tags into the editable
draft and closes the dialog without saving (the draft becomes dirty; the user still explicitly
saves). Unsaved drafts remain blocked from publishing.

## 6. Security and visibility

- Publishing is public by design: the signed kind-30023 event reveals the author's identity pubkey
  and the full note title/body/tags to every relay and reader.
- Public posts can be copied and cached by relays and other clients. Deleting a note in Markdown
  City does not remove published copies; the app does not send a NIP-09 deletion event from the
  publish action. A future unpublish flow would be a separate, explicit feature.
- All publishing runs in the existing secret boundary (worker/native core); the UI sees only the
  identity `npub` and the signed result.
- The reader treats public events and metadata as untrusted input: signature-verified and
  bounds-checked before rendering through the strict Markdown pipeline (raw HTML disabled, link
  allowlist plus hash routes and rewritten `nostr:` document links). Hash-addressed Blossom images
  are fetched, SHA-256/MIME/size verified, and displayed only through `blob:` object URLs;
  non-Blossom external images stay inert. NIP-89 handler templates must be HTTPS with a
  `<bech32>` placeholder and are only rendered as `target="_blank" rel="noopener noreferrer"`
  links — never executed or framed. Author kind-0 display names are only marked verified when an
  actual HTTPS `/.well-known/nostr.json` NIP-05 match succeeds; unverified names are labeled
  self-declared (not verified) in the colophon and never show a check mark. The full npub, NIP-05
  claim, event id, naddr, relays, and raw event JSON remain available in the collapsed
  "About this document" colophon.
- Publishing also reveals the public `kind 10063` media-server list, Blossom upload auth events
  (`kind 24242`, separate from the identity event signing key boundary), and any uploaded images
  to those servers.
- Loading a public page opens WebSocket connections to public relays, revealing the reader's IP;
  when the document contains Blossom images the reader also contacts the image servers holding
  them (and the author's `kind 10063` servers on fallback), revealing the reader's IP to them.
  The public footer states this and that no identity is created and nothing is signed. Media
  fetches use omitted credentials, no referrer, no-store caching, and in-memory object URLs only;
  the Service Worker never caches media.

## 7. Reader UI and invariants

Entry split (`web/src/main.tsx`): the root listens to `hashchange` and renders either
`<PublicDocumentApp route={route}/>` for public routes or `<PrivateAppRoot/>`. The private
`ui/App` module (and with it `ui/context`, `worker/client`, and the `WorkerClient` construction
that spawns the worker) is dynamically imported only when a private route renders. On a public
route:
- no identity is created or read, no IndexedDB database is opened, no Worker is constructed, and no
  lock screen or note list appears;
- no document is cached in v1 (no `localStorage`/`sessionStorage` use outside the theme
  preference; the Service Worker never caches relay or media traffic);
- the production CSP keeps `img-src 'self' data: blob:` and widens `connect-src` from
  `'self' wss:` to `'self' wss: https:` so SHA-256-verified Blossom fetches work through
  `connect-src` and display via `blob:` object URLs; the E2E/dev build additionally allows
  loopback `ws://`/`http://` origins for the local relay and Blossom mock, and production never
  allows plaintext HTTP. Script/style/object/base/form directives remain strict;
- the theme preference from `ui/theme.ts` (light/dark/system/e-ink) is applied on load and the
  masthead theme toggle writes an explicit light/dark choice back with `saveThemePref`; the
  existing `markdown-city-theme` key remains the only `localStorage` entry used by the public
  reader (no document or metadata caching);
- `document.title` is `<title> · Markdown City` and the meta description is the summary (or
  title) on success; both are restored when the public root unmounts;
- the footer states only that loading the page connects to public relays and, when the article
  includes Blossom images, to the image servers that hold them — those servers can see the
  reader's IP address — that no identity is created, and nothing is signed;
- routes back to the private app are the end-card `Start writing` link and the failure-panel
  `Go to Markdown City` link (both `href="#/"`), which boot the normal private app exactly as
  before; the masthead brand imprint (`Markdown City` with seal) is a non-link `<span>`;
- the first screen is an editorial title plate (eyebrow `Published openly on Markdown City`, title,
  optional summary, byline with a generated author initial or imprint mark, `by <display name>`
  or `by an independent writer`, verified mark only for domain-verified profiles,
  published/updated dates, reading time, tags, and `Share`); raw `npub`, `NIP-05`, language,
  `naddr`, relays, event JSON, and `Refresh document` appear only inside the collapsed
  "About this document" colophon, failure "Technical details", or the privacy footer;
- a restrained closing card (`Published with Markdown City`, `Start writing`, and
  `What is Markdown City?`) precedes the colophon; `What is this?` in the masthead and
  `What is Markdown City?` on the end card open an in-page accessible dialog using the shared
  modal focus trap/Escape/focus-restoration behavior (`Start writing` links to `#/`,
  `Back to the document` closes it);
- the `About this document` colophon is a native `<details>` element closed by default containing
  every verification and export tool: author `npub` and verification status
  (`Domain verified via <nip05> (NIP-05).` / `Display name is self-declared (not verified).` plus
  an unverified NIP-05 claim / `No public profile was found for this author.`), language
  (`Language: English (en)`), `naddr` and `nostr:` URI with Copy naddr/Copy nostr URI/Copy share
  link, provenance ("Found on N of M relays", event id, relay list), Copy Markdown, Download .md,
  Copy/Download/Show raw event JSON, and `Refresh document`.

States (`web/src/ui/public/PublicDocumentApp.tsx`, `PublicDocumentView.tsx`):

| State | Presentation |
| --- | --- |
| Loading | Static article-shaped skeleton with `role="status"` label `Opening this document…` (no shimmer or animation) |
| Found | Editorial title plate (eyebrow, title, optional summary, byline with display name or `an independent writer`, verified mark only for domain-verified profiles, published/updated dates, reading time, tags, Share), optional verified Blossom cover, rendered serif body, closing end card, collapsed `About this document` colophon with every verification/export tool and `Refresh document` (no raw npub/NIP-05/relay/naddr/Refresh in the first layer), and the privacy footer |
| `not-found` | Heading `We couldn't find this document`, body `This link may be incomplete, or the writer may have removed the document.`, NIP-89 heading `Open in a Nostr app` with HTTPS handler links when available, `Try again`, `Go to Markdown City`, and collapsed `Technical details` (failure code + relays tried) |
| `all-relays-failed` | Heading `We couldn't reach the servers`, body `The servers that hold this document didn't respond. Check your connection and try again.`, `Try again`, `Go to Markdown City`, collapsed `Technical details` |
| `invalid-target` | Heading `This link doesn't open a document`, plain-language explanation (`Check that you copied the whole link, then try opening it again.` or the wrong-kind message), `Go to Markdown City` (no retry), collapsed `Technical details` |

The reader implements public-scoped Paper (default light), Midnight Ink (dark), and e-ink token
sets with editorial serif body typography; e-ink disables gradients, shadows, motion, and the
reading-progress hairline while keeping visible text labels on controls.

## 8. Fetch pipeline

`web/src/core/public/` is pure TypeScript (no DOM, React, worker, IndexedDB, signing, or
encryption):
- `nip19.ts` — TLV decoding for `naddr` and `nevent` with `@scure/base` bech32
  (`MAX_NIP19_LENGTH = 5000`), plus `encodeNaddr`. Malformed input, wrong prefixes, or bad TLV
  lengths return `null`. Unknown TLV types are ignored per NIP-19.
- `nip23.ts` — `parseNip23`, `compareDocuments`, `selectNewest`, `isValidSlug`, bounds constants,
  ISO-639-1 validation, language parsing, and signed `eventJson` preservation.
- `publish.ts` — event building, sanitation/metadata normalization, reference-tag extraction,
  signing with the identity key, existing-event lookup (`found`/`none`/`failed`), unchanged
  detection, relay fan-out, per-relay/per-media outcomes, gap retry, `naddr` and relay-hint
  generation, and progress events.
- `blossom.ts` — Blossom server URL validation/canonicalization, hash extraction, MIME
  allowlist/magic detection, `kind 10063` build/parse, `kind 24242` auth header, descriptor
  parsing, upload/mirror with legacy fallback, verified blob fetch, author server discovery,
  and image-reference extraction for mirroring.
- `nip89.ts` — NIP-89 `31989`/`31990` handler discovery for `not-found` `naddr` targets;
  HTTPS `<bech32>` template validation, recommended-first ordering, bounded candidates/results.
- `authorProfile.ts` — bounded kind-0 metadata parsing and optional HTTPS NIP-05 verification
  with response-size limits/privacy options; npub fallback.
- `compare.ts` — line diff (LCS, bounded) and published-vs-local change summary.
- `fetchDocument.ts` — `fetchPublicDocument(target, options)` over `RelayTransport.fetch`
  (`web/src/core/sync/relayClient.ts`, default `RelayClient` with connect 10 s / fetch 20 s).

Target resolution:
- `#/a/<naddr>`: `naddr.kind` must be `30023`; filter
  `{"kinds":[30023],"authors":[<naddr.pubkey>],"#d":[<naddr.identifier>]}`.
- `#/e/<nevent>`: if `nevent.kind` is present it must be `30023`; filter
  `{"ids":[<nevent.id>]}`; if an author is present in the pointer, it must match the event.

Relay set resolution (in order, deduplicated):
1. `?relay=` override when present (replaces the base set), otherwise `DEFAULT_RELAYS`;
2. NIP-19 relay hints from `naddr`/`nevent`, validated by `normalizePublicRelayURL`, at most 4;
3. the relevant author's newest `kind: 10002` relay list fetched concurrently from the base
   relay set plus validated hint relays (`{"kinds":[10002],"authors":[<author(s)>]}`, newest per
   author by `created_at`/lowest `id`), taking validated `r` tag URLs up to 10, preferring
   unmarked/`read` relays and skipping `write`-only relays, and fetching those relays concurrently
   with the primary relays. Author `kind 10063` server discovery for Blossom images is lazy and
   uses the same hint-relay-aware relay set.

Verification and selection:
1. Parse each raw event with `parseNostrEvent`, verify with `verifyEvent` (id recomputation +
   BIP-340 verify), and apply the author/kind/id acceptance rule for the target.
2. Bounds-check with `parseNip23`.
3. Select the newest valid document with `selectNewest`.

Result shape:
- Success: `{ ok: true, doc, eventJson, provenance: { eventId, authorHex, authorNpub, createdAt,
  publishedAt, relaysWithDoc[], relaysTried[] } }`. `relaysWithDoc` lists relays that returned
  the winning event id; `eventJson` is the signed raw event JSON for verification/copy/download.
- Failure: `{ ok: false, code, message, relaysTried? }` with code one of `invalid-target`,
  `not-found`, `all-relays-failed`. `all-relays-failed` is returned only when every attempted
  relay errored; reachable relays with no matching event yield `not-found`.

Rendering reuses `MarkdownView` (`variant="public"`) and `core/model/markdown.ts`
(`parsePublicMarkdownTokens`, `renderPublicMarkdown`):
- raw HTML stays disabled (literal text); hash-addressed Blossom images and the cover render
  through `BlossomImageView` (verified fetch, fallback discovery, loading/error/retry, source
  caption, non-Blossom URLs such as `https://evil.example/tracker.png` stay inert
  `[Image: alt — URL]` text with no request);
- external `http(s)://` and `mailto:` links keep `target="_blank"` and
  `rel="noopener noreferrer"`;
- internal hash links (`#/...`) navigate within the reader without `target`;
- `nostr:naddr1…` and `nostr:nevent1…` links are rewritten to `#/a/<naddr>` and
  `#/e/<nevent>`; other `nostr:` links and disallowed schemes are unwrapped (no active link);
- everything else in the note renderer (tables, code fences, wrapper/escaping safety) is unchanged.

## 9. Test harness and vectors

- `relay/relay.js` (local E2E relay) accepts and serves kinds `0`, `1059`, `10002`, `10063`,
  `30023`, `31989`, `31990`, and `5`; its existing filter engine (`kinds`, `authors`, `ids`,
  `#<tag>`, `since`, `until`, `limit`) is unchanged.
- `web/e2e/helpers.ts` + `fixtures.ts` provide a loopback Blossom mock (`startBlossomServer`
  / `blossom` fixture) implementing BUD-13 PUT/POST, legacy PUT `/upload`, GET/HEAD blobs, CORS,
  auth-header capture, and controllable failure/delay modes.

Cross-language deterministic vector (asserted by web, Swift, and Kotlin tests):
- identity private key `22` × 32 bytes → pubkey
  `466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27`
- note id `0f8fad5b-d9cb-469f-a165-70867728950e`, title `Launch Notes`,
  body `# Launch Notes\n\nHello **Nostr**.\n`, tags `["markdown","nostr"]`,
  createdAt/updatedAt `1766700000000`
- build options createdAt `1766700100`, publishedAt `1766700000`
- tags `[["d","0f8fad5b-d9cb-469f-a165-70867728950e"],["title","Launch Notes"],
  ["published_at","1766700000"],["t","markdown"],["t","nostr"],["client","markdown-city"]]`
- event id `470c460cb5a3cdb050616222cd8149239fae1cd038c07316d25d448f929be30f`
- sig `eeb5a20d683a74a650f4870f97bcdfca02d651d9b7824ec43a80b4a685cec64c31c976a636489117ec940b390c5bd3011bf8ac2d96aee4904fbd0ae029f0926f`
- naddr (relays `["wss://relay.example"]`):
  `naddr1qqjrqe3cveskgdtz94jrjcmz956rvwtx94snzd3495mnqwpkxumnywpex5cx2qgnwaehxw309aex2mrp0yhx27rpd4cxcegzyprx6l72u437tjcf5rgcwza4sq6ysprp0pu6zj2feu3zshcm4cljwqcyqqq823cspx9c2`

Blossom deterministic vectors (asserted by web, Swift, and Kotlin tests):
- identity private key `22` × 32 bytes → pubkey
  `466d7fcae563e5cb09a0d1870bb580344804617879a14949cf22285f1bae3f27`
- `kind 10063` with tags `[["server","https://blossom.band"],["server","https://cdn.nostrcheck.me"]]`,
  `created_at` `1766700100`, content `""` → id
  `88b953a99ad60ca34431701051c6959925caf4214d5bd8138501cad6f7374ae0`, sig
  `8482e85f7b093e677333e38ed53f616e0e7d039fc686be4b37abc418dc85df71c564a1b5679dfa451f3cbf5a2d3130d18c4cf19118962a556004eafbe2f3ce4f`
- `kind 24242` auth for sha256 `"ab"` × 32, server `https://blossom.band`, action `upload`,
  now `1766700000`, expiration `300` → tags
  `[["t","upload"],["expiration","1766700300"],["x","abab…"],["server","blossom.band"]]`, id
  `b3b080a3113993e254ae2de836d81c9ec7613da1c6c0a9088bacae62a8208f23`, sig
  `f373b3bfeb29a048c5822388e49d9bd539e47a9e514ad79bb00f1451b94816c8412839a169c1e32f1a73eb0883c4a03573ebd8bfab0d2ee30588dc5fda002f6b`;
  header is `Nostr <base64url-no-padding(signed JSON)>`.

Test coverage:
- `web/tests/publicDoc.test.ts`: NIP-19 decode/encode vectors and rejection, NIP-23
  parsing/bounds, newest/tie selection, signature/author rejection, relay hints and kind-10002
  discovery, `?relay=` validation, public route parsing (including `#/p/...` no longer public),
  and public Markdown link/image/HTML safety.
- `web/tests/publicPublish.test.ts`: title/tag sanitation and byte clamping, deterministic
  event/naddr vector, metadata/language/cover normalization and unchanged comparisons, reference
  tags and bounds, bounds errors, publish to write relays, lookup failure/unchanged/idempotence,
  partial/all-relay failure, relay hints capped at 4, republish `created_at` bump and
  `published_at` preservation, note `updated_at` newer than now, media mirroring/skip/gaps/retry,
  live progress ordering, invalid/deleted/no-relay inputs without network, AppService metadata and
  state persistence, and image upload.
- `web/tests/blossom.test.ts`: URL normalization, hash extraction, MIME detection/limits,
  deterministic `kind 10063` and `24242` vectors, auth header encoding, descriptor parsing,
  OPTIONS capability discovery (`Allow`/`Access-Control-Allow-Methods`, probe-error fallback),
  BUD-13 upload + legacy fallback + status mapping, mirror POST gating + verified fetch/PUT
  fallback, verified fetch privacy/limits, author discovery, image references, configured check.
- `web/tests/nip89.test.ts`, `web/tests/authorProfile.test.ts`, `web/tests/compare.test.ts`:
  handler template validation/ordering/caps, metadata + NIP-05 verification/spoof/limits/fallback,
  line diff and published-vs-local change summary.
- `web/tests/sync.test.ts`: kind-10063 reconciliation (publish on Sync/dedupe, clearing without
  empty publish or stale re-import, remote adoption, thin remote union merge + republish, dirty
  local wins, invalid/caps) and NIP-65 thin-list protection (newer thinner remote list never drops
  local relays and is republished merged).
- `web/tests/publicPresentation.test.ts`: reading-time calculation and boundaries, language
  display labels with invalid/missing `Intl.DisplayNames` fallback, and author initials for
  Unicode/punctuation/empty names.
- `web/e2e/publicDoc.spec.ts` against the local relay and static server across Chromium, Firefox,
  and WebKit: clean-profile reader with zero workers, zero IndexedDB opens, no identity/lock
  screen, safe links and inert non-Blossom images; collapsed/expanded colophon with `Refresh
  document` picking a newer event on refresh/reload; plain-language not-found, all-relays-failed,
  invalid-target, and wrong-kind failures with `Go to Markdown City` and technical details;
  generic `naddr`/`nevent` views with independent-writer fallback and `#/` booting the private
  app via `Start writing`; in-app publish (dirty guard, confirmation, identity-signed event
  verification, share link/naddr/event id, reader in a fresh context, republish bumping
  `created_at` while preserving `published_at` and the `naddr`); and relay lookup failure with
  Close/Try again.
- `web/e2e/publicMedia.spec.ts` against the local relay, static server, and Blossom mocks: media
  settings validation and kind-10063 Sync lifecycle (including no empty publish/re-import);
  editor upload → metadata → publish mirroring → fresh-reader verified image/cover and
  colophon self-declared/unverified author profile with non-Blossom inert and no tracker request;
  primary-server failure falling back to the author's kind-10063 list; published-vs-local state,
  unchanged publish, invalid cover validation, diff, and load-published-into-editor; relay gap
  retry resending the exact event and updating relay hints; live progress and media gap retry with
  stable event id/naddr; NIP-89 handler fallback filtering insecure templates.
- `web/e2e/publicReader.spec.ts`: first-screen contract and absent raw identifiers in the byline,
  collapsed-by-default colophon disclosure and keyboard operation, info dialog open/Escape/focus
  restoration and end-card CTA, theme toggle persistence through
  `localStorage["markdown-city-theme"]`, Share/clipboard fallback and toast announcements, mobile
  390px layout without horizontal overflow, stored e-ink rendering, and no external network
  origins beyond local fixtures.
- `macos/Tests/MarkdownCityCoreTests/PublicDocumentTests.swift`,
  `BlossomTests.swift`, and `PublicPublishParityTests.swift` (also run by the iOS
  `MarkdownCityTests` target): the shared deterministic vectors, sanitization, bounds,
  publish/naddr/hints, republish, `updated_at > now`, partial/all-fail, invalid/deleted/no-relay
  inputs, Blossom URL/hash/MIME/auth/upload/mirror/fetch/10063/discovery/reference rules, publish
  metadata/language/NIP-27 references, live progress, published-vs-local compare/diff, media gap
  retry, kind-10063 sync reconciliation, and AppModel metadata/state/upload/settings flows.
  `RelayDiscoveryTests.swift` covers NIP-65 thin-list merge + republish.
  `swift test` covers both macOS and shared iOS core code (135 tests).
- `android/app/src/test/java/city/markdown/core/` (`PublicDocumentTest.kt`, `BlossomTest.kt`,
  `PublicPublishExtrasTest.kt`, `PublicCompareTest.kt`, `MediaListSyncTest.kt`): the same core
  cases against a fake `RelayTransport` and mock Blossom HTTP (150 unit tests across 17 files).
- `web/tests` currently has 14 files / 171 passing tests; Playwright has 8 spec files / 29 tests
  per browser engine (87 total), all passing on Chromium, Firefox, and WebKit.

Acceptance gates: web `npm test`, `npm run typecheck`, `npm run build`, `npm run check:dist`,
`npm run build:e2e`, and `npm run test:e2e` (all browsers); `cd macos && swift test` and
`swift build`; iOS simulator app build and `MarkdownCityTests` test target;
`cd android && ./gradlew :app:testDebugUnitTest`.

## 10. Operational status

There is no separate publisher keypair to generate, store, rotate, or pin. Any Markdown City app
publishes with its own identity key, and the shared link is the generic `#/a/<naddr>` URL. No live
public relay publishing is performed by tests or builds; E2E and unit tests use only injected fake
transports or the local relay harness.
