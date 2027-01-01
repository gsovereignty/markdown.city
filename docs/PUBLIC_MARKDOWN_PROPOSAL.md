# Proposal: Public Markdown documents in Markdown City Web via Nostr

Status: **proposal only** — no code, schema, or test changes accompany this document.
Date: 2027-01-01 · Branch: `proposal/public-markdown-docs`

## 1. Problem and goal

Today the web app is private-only. Every synced note travels as a NIP-44 v2 / NIP-59 kind-1059 gift wrap readable only by the identity key (`docs/SYNC_SPEC.md` §1, §3); the only plaintext events the app publishes are the NIP-65 relay list (kind 10002) and the NIP-66 discovery query (kind 30166). There is no way to put a Markdown page on a relay where *anyone* can read it, and no route in the app that renders content for a reader who has no identity, is locked, or is a first-time visitor.

Goal: let us publish a Markdown file (e.g. the project's home page, an About page, release notes, documentation) to public Nostr relays as a signed, replaceable event, and let the web app display it read-only at a shareable URL — with the relay network as the store, so updating the page is a publish, not a site redeploy, and the page is readable by any Nostr client too.

Scope of this proposal:

1. **Publish side (Phase 2):** a small signing/publishing script and a checked-in source Markdown file per page, using a dedicated project publisher key.
2. **Reader side (Phase 1, the core of the request):** a public, identity-free route in the web app that fetches the event from relays, verifies it, and renders the Markdown with the existing safe renderer.

Non-goals (v1): publishing arbitrary personal notes, comments/replies, editing in the browser, embedding HTML or JavaScript, search across public documents, and any change to the private encrypted sync path.

## 2. Why Nostr, and which Nostr

Nostr gives us exactly what a static PWA lacks: a backend-free, censorship-resistant, authenticated store. Long-form Markdown already has a standard event type — **NIP-23 `kind: 30023`** (`optionally` supported, "articles").

Key properties of kind 30023 that map directly onto the request:

- `.content` is raw Markdown (no HTML allowed by the NIP — consistent with our renderer).
- It is an **addressable event**: identity is `(kind, pubkey, d-tag)`. A newer event with the same `d` replaces the old one (NIP-01: newest `created_at` wins, lowest `id` breaks ties). Updating a published page is therefore one signed event — no server, no cache busting.
- Standard optional tags: `d`, `title`, `summary`, `image`, `published_at`, `t` (hashtags); `created_at` doubles as the last-updated time.
- Linkable with a NIP-19 `naddr` and the NIP-09 `a` tag; readable in other NIP-23 clients (Habla, Yakihonne, Amethyst, nostr.band, …).

Alternatives considered and rejected:

| Option | Why rejected |
| --- | --- |
| Bundle the Markdown in `web/public/` (or a Vite import) | Needs a redeploy per edit, not Nostr, not interop, defeats the requirement. |
| `kind: 1` short note | Not addressable, no title/slug, not intended for long documents; updates duplicate the feed. |
| `kind: 30078` app data (same kind private notes use inside the gift wrap) | Not a Markdown convention, other clients won't render it, and conflating it with the private rumor kind invites filter mistakes. |
| NIP-5A / nsite + Blossom manifests | Designed for whole static sites with asset manifests; overkill for a single Markdown file and far more moving parts. |
| NIP-23 `kind: 30023` (chosen) | Native Markdown, addressable, signed, standard tags, interoperable. |

## 3. Event format and addressing

### 3.1 The published event

```json
{
  "kind": 30023,
  "pubkey": "<PUBLISHER_PUBKEY hex>",
  "created_at": 1798765200,
  "tags": [
    ["d", "index"],
    ["title", "Markdown City"],
    ["summary", "Private Markdown notes with encrypted sync through public Nostr relays."],
    ["published_at", "1798765200"],
    ["t", "markdown"],
    ["client", "markdown-city-web"]
  ],
  "content": "# Markdown City\n\n...raw Markdown...",
  "id": "...", "sig": "..."
}
```

Conventions for pages we publish:

- `d` is the page slug: lowercase `[a-z0-9][a-z0-9-]{0,63}`, with `index` reserved for the landing page. The `d` tag is mandatory (NIP-23 addressable requirement; NIP-01 treats an addressable event with no `d` tag as `d=""`).
- At most one `title` (fallback: first `#` heading in the body, then the slug) and one `summary` (≤ 300 bytes; used as the page description / list snippet).
- `published_at` is set once at first publication and preserved across updates; `created_at` is the update time.
- `t` is limited to 10 tags, each ≤ 48 bytes, matching the existing keyword bounds in `core/sidecar.ts`.
- `client` is informational only; the reader ignores unknown tags.
- Content cap: **256 KiB UTF-8** in the reader (reject larger) to bound memory and render time. Hard line breaks mid-paragraph stay out per NIP-23.

Semantics:

- **Create / update:** sign a new kind-30023 event with the same `pubkey` and `d`, `created_at = now`. The latest one wins on every relay and in our reader.
- **Delete:** publish a NIP-09 `kind: 5` event with `["a", "30023:<pubkey>:<slug>"]` (plus a `k` tag). Relays *may* honour it, so treat deletion as best effort: anything public may already be copied elsewhere.
- **Pin a version (optional):** a `nevent` link points at a specific event id; the reader can render that exact snapshot when given a `#/e/<nevent>` link.

### 3.2 Publisher identity

Use a **dedicated project keypair** — never a personal notes identity. Publishing under the personal npub would link every public page to the same person and widen the blast radius if the key leaks; the app's private identity is already publicly observable only as an npub with encrypted wraps, and that separation should stay.

The publisher key gets a `kind: 0` profile (name `Markdown City`, about, picture) and a `kind: 10002` relay list naming the relays we publish to, so other Nostr clients can find the documents.

The reader **pins** the project publisher pubkey as a build-time constant (`PUBLISHER_PUBKEY` in `web/src/core/public/config.ts`). `#/p/<slug>` only resolves under that pubkey; if a relay returns a same-slug event from another key, it is ignored for the pinned route (and the page says so rather than silently showing an impostor). Key rotation keeps an allowlist of pinned pubkeys so older links keep working.

### 3.3 URL scheme

The app is a hash-routed static PWA hosted on GitHub Pages (`web/README.md`: "hash routing means no rewrite rules are needed"). Proposed routes, added to `web/src/ui/router.ts`:

| Route | Meaning |
| --- | --- |
| `#/p/<slug>` | Pinned publisher's page, e.g. `https://markdown.city/#/p/index` |
| `#/a/<naddr>` | Any NIP-23 document by its NIP-19 `naddr` (generic viewer; shows the author's npub) |
| `#/e/<nevent>` | A pinned snapshot by NIP-19 `nevent` (specific event id) |

Pretty URLs (`markdown.city/p/index`) would need a `404.html` shim or host rewrite and are out of scope; hash routes keep the existing deployment model unchanged and shareable links are already common in Nostr clients.

## 4. Reader design (web app)

The central constraint: a public page must render **without the private app** — no identity creation, no unlock, no IndexedDB notes, no worker, no sync. Today `main.tsx` renders `<App/>`, which hooks into the worker client and `bootstrap()`, and `AppService.bootstrap()` auto-generates an identity on first load if none exists (`web/src/core/app/appService.ts:105`, `web/README.md` "Automatic identity and sample note"). Loading a shared public link must not do that.

### 4.1 Entry split

- `main.tsx` parses `window.location.hash` with the existing `parseHash` from `ui/router.ts` (extended with the three public route kinds) and renders one of two roots:
  - **private app** (`<App/>`, unchanged behaviour) for `#/`, `#/notes/...`, `#/settings`;
  - **public reader** (`<PublicDocumentApp/>`) for `#/p/...`, `#/a/...`, `#/e/...`.
- The public root never imports/instantiates the worker client, so no IndexedDB database is opened and no identity is created or touched. A single "Open Markdown City" link on the public page navigates to `#/` (which boots the normal app, generating an identity as usual on a first visit).
- Hash-change handling stays in each root; switching from a public page to `#/` does a location assignment so the normal root mounts cleanly.

### 4.2 Fetch pipeline (pure core, main thread)

New pure modules under `web/src/core/public/` (no DOM, no React, testable in Node, consistent with `core/` discipline):

- `nip23.ts` — types (`PublicDocument`, `DocumentProvenance`), `parseNip23(event)` (tag extraction, bounds, slug rules), `compareDocuments(a, b)` (newest `created_at`, then lowest `id`), `selectNewest(events)`.
- `fetchDocument.ts` — orchestration over the existing `RelayTransport` in `web/src/core/sync/relayClient.ts` (its `fetch(filterJson, relayUrl): Promise<string[]>` is already a generic NIP-01 REQ helper and runs fine on the main thread; reuse it rather than writing a second WebSocket client).

Flow:

1. **Resolve target** → `{ kind: 30023, authorHex, d }` from `#/p/<slug>` (pinned pubkey) or NIP-19 `naddr`/`nevent` (decode with `nostr-tools` `nip19`, already a dependency: `nostr-tools@2.27.0`). `naddr` must carry kind 30023; reject other kinds clearly.
2. **Build the relay set:**
   - `DEFAULT_RELAYS` from `core/types.ts` (the same 10 the app already trusts) as the base read set;
   - relay hints embedded in the `naddr` (NIP-19), only `wss://` clearnet URLs, at most 4, deduplicated against the base set;
   - the publisher's `kind: 10002` relay list fetched from the base set (bounded to read/write `wss://` entries, at most 10), which keeps docs findable if we move relays;
   - an explicit `?relay=` override is **not** enabled by default; if ever added, cap at 2 and validate `wss://` + clearnet (reuse the `isPublicClearnetRelayURL` logic already in `core/model/nip66.ts`).
3. **Fetch:** for each relay in parallel, send one REQ `{"kinds":[30023],"authors":[authorHex],"#d":[d]}` (or `{"ids":[eventId]}` for `nevent`), collect `EVENT` until `EOSE` or a 10 s connect / 20 s overall timeout (same `RelayTimeouts` values as sync). The subscription is always scoped by `authors` and `#d` (or `ids`); never an unbounded query.
4. **Verify each event:** `verifyEvent` from `web/src/core/event.ts` (id recomputation + BIP-340 verify), then `parseNip23` bounds. Deduplicate by event id. A relay is untrusted: it can omit, delay, or return garbage, but cannot forge a signature.
5. **Select:** pinned routes keep only events whose `pubkey` is in the pinned allowlist; generic routes keep the `naddr` author. Winner = `selectNewest` (highest `created_at`, tie → lexicographically lowest event id). Because an addressable event from the same valid signer supersedes older ones, no further merge rule is needed.
6. **Return** `{ ok, doc, provenance: { eventId, authorHex, createdAt, publishedAt, relaysWithDoc[], relaysTried[] } }` or a typed failure (`not-found`, `all-relays-failed`, `invalid-target`, `no-matching-author`).

Notes:

- No signing, no NIP-44, no gift-wrap logic, no IndexedDB in this path. Nothing here touches the private store's schema or version.
- The 256 KiB cap is enforced before rendering; NIP-01 serialization/signing stay exactly as in `core/event.ts` so the publish script (Node, `nostr-tools`) and any reader agree byte-for-byte.

### 4.3 Rendering

Reuse the existing safe renderer instead of writing a second Markdown pipeline:

- `MarkdownView.tsx` already delegates to `parseMarkdownTokens` (`core/model/markdown.ts`) with raw HTML disabled, an `https:`/`http:`/`mailto:` link allowlist, inert image tokens, and tables. That is exactly the public-document threat model; extract a shared `DocumentBody` if needed so both the note pane and the public page use it.
- Public page chrome: title, `published_at` / last-updated (`created_at`) dates, author display (`name` from kind 0 if fetched, always the npub), a provenance line ("Found on 3 of 10 relays · event `<id>`"), and the document body. No sidebar, note list, sync controls, or editing.
- `document.title` and the meta description are set from the parsed title/summary (plain text only, never raw HTML).
- Links: external links open in a new tab with `rel="noopener noreferrer"`; `nostr:` links to `naddr`/`nevent` route internally to the matching hash route; internal `#/p/<slug>` links navigate within the reader.
- **Images stay inert** in v1, like notes: an opt-in "Load image" per image. Remote `https:` images would require changing the production CSP `img-src` in `web/vite.config.ts` (currently `'self' data: blob:`) and would leak every reader's IP to the image host; neither is needed for text pages.
- Theming: reuse the existing theme preference (`ui/theme.ts`) so light/dark/system/e-ink work on public pages.

### 4.4 CSP, PWA, and storage

- **CSP unchanged.** `connect-src 'self' wss:` in `web/vite.config.ts` already allows relay WebSockets; no new script/style/img origins. `npm run check:dist` should pass untouched, which is a Phase 1 acceptance bar.
- **Service Worker unchanged.** It must never cache relay traffic (`web/README.md`); the public reader caches nothing in the SW either.
- **Optional cache:** last-good document JSON per target in `localStorage` under a separate `mc.public.v1:<target>` namespace (event id + raw event + fetched-at). Show cached content immediately and refresh in the background; the app's "Clear local data" action can clear this namespace too. Cache is per-browser, not synced, and never mixed into the notes DB.
- **PWA:** same app shell and manifest; `#/p/...` is a normal hash URL, so the existing navigation fallback serves `index.html` with no new rewrite rules.

### 4.5 States and failure handling

| State | Presentation |
| --- | --- |
| Loading | "Looking for this document on relays…" with a spinner; per-relay progress is optional. |
| Found | Document + provenance line. |
| Not found | "No public document with this address was found on the relays we tried" + Relay list + Retry. |
| All relays failed / offline | "Couldn't reach any relay" + cached copy if present (with its age) + Retry. |
| Pinned-author mismatch only | "This page isn't published by the pinned Markdown City publisher" showing the npub found; do not render the foreign body under the pinned route. |
| Invalid target | Explain the bad `naddr`/`nevent`/slug; link home. |

No identity, unlock prompt, or note list may appear in any public state.

### 4.6 Security and privacy

- Public document content is **untrusted input**: signature-verified, but rendered only through the strict existing pipeline (no HTML, no scripts, link allowlist, inert images).
- **Publisher pinning** protects `#/p/<slug>` against substitution by a hostile relay or stale relay data; the generic `#/a/<naddr>` route always displays the author's npub so readers can compare.
- **Reader privacy:** loading a public page opens WebSocket connections to public relays, revealing the reader's IP to them. The page footer states this in one line. No identity is generated or transmitted on this route, and nothing the reader does is signed.
- **Publisher key custody:** `PUBLISHER_NSEC` lives outside the repo (password manager / CI secret), the public key is compiled in. The publish script accepts the key only via environment variable or stdin prompt, never as a CLI argument (process lists leak), and refuses to run from the browser bundle. Publishing is intentionally not reachable from the private app in v1.
- **Invariant preserved:** this is the only path that can put plaintext note-like content on a relay, and it is a separate, explicit tool for project pages — the encrypted note sync pipeline is untouched and continues to publish only kind-1059 wraps and kind-10002 metadata.

## 5. Publishing pipeline ("we publish")

- **Source of truth for text:** `content/<slug>.md` in the repo with minimal front matter (`title`, `summary`, `slug`, optional `published_at`, `tags`). Git history is the editorial history; review happens in PRs like any doc.
- **Tool:** `scripts/publish-doc.mjs` (Node ≥ 22, imports `nostr-tools` only — no browser bundle impact):
  - `node scripts/publish-doc.mjs content/index.md --dry-run` prints event id, `naddr`, `nevent`, and the web URL without sending.
  - Without `--dry-run`: signs with the publisher key, publishes to the fixed project relay list, waits for OK from a quorum, and prints per-relay status plus `https://markdown.city/#/p/<slug>`.
  - Idempotent: if the newest existing event for `(kind 30023, pubkey, d)` has identical Markdown content, it's a no-op (use `--force` to republish).
  - Updates keep the original `published_at`; `created_at` = now. Slugs are validated against the same `[a-z0-9-]` rule as the reader.
- **Unpublish:** `scripts/unpublish-doc.mjs <slug>` sends kind 5 with `a` tag + an empty replacement attempt, and tells the operator plainly that public data may persist elsewhere.
- **One-time profile/relay setup:** publish kind 0 (publisher profile) and kind 10002 (the project's relay list) with the same tooling.
- **Relay choice for publishing:** the 10 defaults in `core/types.ts` as the read base plus a short pinned publish list (documented in `content/README.md`), so a page survives one relay going away.
- **Later (not v1, not required for the ask):** a "Publish this note" action inside the app that turns a local note into a kind-30023 signed by the user's own identity after an explicit "this content and your npub become public and cannot be reliably deleted" confirmation. That is a separate proposal because it changes the privacy contract for user notes.

## 6. Implementation plan (proposed, not started)

### Phase 1 — Read-only public documents (the core deliverable)

- `web/src/core/public/nip23.ts` — parsing, bounds, selection.
- `web/src/core/public/fetchDocument.ts` — relay fan-out, verification, selection, provenance.
- `web/src/ui/router.ts` — new public route kinds + `routeToHash`/`sameRoute` handling.
- `web/src/main.tsx` — root split between public reader and private app.
- `web/src/ui/public/PublicDocumentApp.tsx` (+ `PublicDocumentView.tsx`) — fetch state machine, page chrome, states table.
- Reuse `web/src/ui/components/MarkdownView.tsx`, `core/model/markdown.ts`, `ui/theme.ts`.
- Tests: `web/tests/publicDoc.test.ts` (unit + vectors), `web/e2e/publicDoc.spec.ts` against the existing local relay harness (`relay/relay.js`, loopback `ws://` allowed by `E2E_CSP`).

### Phase 2 — Publishing tooling and the first pages

- `content/index.md` (+ `content/README.md` conventions), `scripts/publish-doc.mjs`, `scripts/unpublish-doc.mjs`.
- Generate the project publisher keypair, publish kind 0 profile and kind 10002 relay list, set `PUBLISHER_PUBKEY` in `web/src/core/public/config.ts`.
- Publish the first page; verify with `#/p/index` in a fresh browser profile.

### Phase 3 — Optional polish

- `localStorage` cache with stale-while-revalidate; `#/e/<nevent>` snapshots and `nostr:` link handling; per-relay diagnostics panel.

### Acceptance criteria

- **Unit:** newest `created_at` wins; tie → lowest id; invalid signature rejected; missing `d` rejected; oversized content/tag counts rejected; pinned-publisher mismatch rejected; `naddr` kind ≠ 30023 rejected.
- **E2E:** from a clean browser profile, open `/#/p/index` served by the local test relay → Markdown renders exactly as published; **no identity is created** (no IndexedDB `markdown-city` DB, no worker bootstrap) and no lock screen appears; a newer event for the same `d` replaces the page on Reload/Refresh; an unknown slug shows Not found; relay down shows the failure state; opening `#/` afterwards boots the normal app.
- **Gates:** `npm test`, `npm run build`, `npm run check:dist`, `npm run test:e2e` all pass with CSP and SW rules unchanged; bundle budget still met.

## 7. Open questions for the owner

1. **Scope of authors:** v1 project-published pages only (proposed), or also a generic viewer for any author's `naddr`? The generic route is cheap (`#/a/<naddr>`) but adds an "author unknown" UI surface.
2. **URL shape:** hash routes `#/p/<slug>` (proposed, zero hosting changes) vs pretty `markdown.city/p/<slug>` (needs a `404.html` shim on Pages).
3. **Publisher key custody:** where does the project nsec live (1Password item / CI secret / both), and who is allowed to publish? Rotation plan for the pinned pubkey allowlist?
4. **Images:** keep inert (proposed) or allow `https:` images (CSP change + reader IP leak to image hosts)?
5. **Offline fallback for the landing page:** no embedded copy (proposed; relays are the source of truth) vs bundling `index` into the shell for zero-relay availability.
6. **Caching:** none (re-fetch on every visit) vs `localStorage` stale-while-revalidate (proposed).
7. **Naming:** confirm `docs/PUBLIC_DOCUMENTS_SPEC.md` as the normative spec if this proposal is accepted, and `content/` as the source directory.
