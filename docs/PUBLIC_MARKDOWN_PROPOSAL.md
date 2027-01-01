# Proposal: Public Markdown documents in Markdown City Web via Nostr

Status: **proposal only** — no code, schema, or test changes accompany this document. Open questions resolved by research; see §7.
Date: 2027-01-01 · Branch: `proposal/public-markdown-docs`

> **Implementation update (2027-01-01):** the dedicated project publisher key, pinned `#/p/<slug>` route, and CLI publishing tooling described below were superseded during implementation. Public documents are now published from inside the Markdown City apps (web, macOS, iOS, Android) and signed with the identity key of the app that authored the note. The reader serves generic `#/a/<naddr>` and `#/e/<nevent>` routes only, and the old `tools/*-doc.mjs` / `content/` files were removed. The implemented contract is `docs/PUBLIC_DOCUMENTS_SPEC.md`; the research and trade-off analysis below remain the historical record.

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
- Content cap: **48 KiB UTF-8** raw Markdown (publisher refuses larger, reader rejects larger), and the signed event JSON must serialize to **≤ 120,000 bytes**. Both bounds come from the relay evidence: two of the ten default relays (`nostr.data.haus`, `relay.satlantis.io`) advertise NIP-11 `max_message_length` 131,072 bytes, the rest report 262,144–4,194,304 (`web/M0-FINDINGS.md`). A 48 KiB body can at most double under JSON escaping (96 KiB) plus envelope and tags, staying under 131,072 bytes. Hard line breaks mid-paragraph stay out per NIP-23.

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
- The 48 KiB content cap and the ≤ 120,000-byte serialized event bound are enforced before rendering; NIP-01 serialization/signing stay exactly as in `core/event.ts` so the publish tool (Node, `nostr-tools`) and any reader agree byte-for-byte.

### 4.3 Rendering

Reuse the existing safe renderer instead of writing a second Markdown pipeline:

- `MarkdownView.tsx` already delegates to `parseMarkdownTokens` (`core/model/markdown.ts`) with raw HTML disabled, an `https:`/`http:`/`mailto:` link allowlist, inert image tokens, and tables. That is exactly the public-document threat model; extract a shared `DocumentBody` if needed so both the note pane and the public page use it.
- Public page chrome: title, `published_at` / last-updated (`created_at`) dates, author display (pinned route: `Markdown City` constant plus the pinned npub; generic `naddr` route: the author's bech32 npub — kind-0 profile-name lookup deferred to Phase 3), a provenance line ("Found on 3 of 10 relays · event `<id>`"), and the document body. No sidebar, note list, sync controls, or editing.
- `document.title` and the meta description are set from the parsed title/summary (plain text only, never raw HTML).
- Links: external links open in a new tab with `rel="noopener noreferrer"`; `nostr:` links to `naddr`/`nevent` route internally to the matching hash route; internal `#/p/<slug>` links navigate within the reader.
- **Images stay inert** in v1, like notes: an opt-in "Load image" per image. Remote `https:` images would require changing the production CSP `img-src` in `web/vite.config.ts` (currently `'self' data: blob:`) and would leak every reader's IP to the image host; neither is needed for text pages.
- Theming: reuse the existing theme preference (`ui/theme.ts`) so light/dark/system/e-ink work on public pages.

### 4.4 CSP, PWA, and storage

- **CSP unchanged.** `connect-src 'self' wss:` in `web/vite.config.ts` already allows relay WebSockets; no new script/style/img origins. `npm run check:dist` should pass untouched, which is a Phase 1 acceptance bar.
- **Service Worker unchanged.** It must never cache relay traffic (`web/README.md`); the public reader caches nothing in the SW either.
- **No cache in v1:** the production audit rejects any application source mentioning `localStorage`/`sessionStorage` outside `src/ui/theme.ts` (`web/scripts/check-dist.mjs:261`), and the Service Worker is forbidden to cache relay traffic. V1 fetches on route entry and on Refresh. A Phase 3 cache (see §7.6) would be a dedicated module plus an explicit, reviewed allowlist exception in `check-dist.mjs`, keys namespaced `markdown-city-public:`, ≤ 48 KiB per entry, and cleared with local data.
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
- **Tool:** `tools/publish-doc.mjs` (Node ≥ 22, imports `nostr-tools` — no browser bundle impact; `tools/` is where the repo's Node ESM tools live, with `tools/node_modules` already holding `nostr-tools@2.27.0` and `ws`):
  - `node tools/publish-doc.mjs content/index.md --dry-run` prints event id, `naddr`, `nevent`, and the web URL without sending.
  - Without `--dry-run`: signs with the publisher key, publishes to the fixed project relay list, waits for OK from a quorum, and prints per-relay status plus `https://markdown.city/#/p/<slug>`.
  - Idempotent: if the newest existing event for `(kind 30023, pubkey, d)` has identical Markdown content, it's a no-op (use `--force` to republish).
  - Updates keep the original `published_at`; `created_at` = now. Slugs are validated against the same `[a-z0-9-]` rule as the reader.
- **Unpublish:** `tools/unpublish-doc.mjs <slug>` sends NIP-09 kind 5 with an `a` tag (`30023:<pubkey>:<slug>`) plus `k` tag and an empty replacement attempt. NIP-09 says relays SHOULD delete, not MUST, so the tool tells the operator plainly that public data may persist elsewhere.
- **One-time profile/relay setup:** publish kind 0 (publisher profile) and kind 10002 (the project's relay list) with the same tooling.
- **Relay choice for publishing:** the 10 defaults in `core/types.ts` as the read base plus a short pinned publish list (documented in `content/README.md`), so a page survives one relay going away.
- **Later (not v1, not required for the ask):** a "Publish this note" action inside the app that turns a local note into a kind-30023 signed by the user's own identity after an explicit "this content and your npub become public and cannot be reliably deleted" confirmation. That is a separate proposal because it changes the privacy contract for user notes.

## 6. Implementation plan (proposed, not started)

### Phase 1 — Read-only public documents (the core deliverable)

- `web/src/core/public/nip23.ts` — parsing, bounds, selection.
- `web/src/core/public/nip19.ts` — NIP-19 `naddr`/`nevent` TLV decode in pure core using the existing `@scure/base` bech32 dependency (`core/identity.ts` is the model; `check-dist.mjs:265` forbids `src/ui/**` from importing `nostr-tools`/`@noble`/`@scure`).
- `web/src/core/public/config.ts` — `PUBLISHER_PUBKEYS` allowlist (newest first; first entry is the pinned default) and the pinned display name `Markdown City`.
- `web/src/core/public/fetchDocument.ts` — relay fan-out, verification, selection, provenance.
- `web/src/ui/router.ts` — new public route kinds + `routeToHash`/`sameRoute` handling.
- `web/src/main.tsx` — root split between public reader and private app (the private root imports/constructs `WorkerClient` only when not on a public route).
- `web/src/ui/public/PublicDocumentApp.tsx` (+ `PublicDocumentView.tsx`) — fetch state machine, page chrome, states table.
- Reuse `web/src/ui/components/MarkdownView.tsx`, `core/model/markdown.ts`, `ui/theme.ts`.
- Constraint: `web/src` must not contain a literal `http(s)://` URL (`check-dist.mjs:247`) — use relative/hash links only.
- Tests: `web/tests/publicDoc.test.ts` (unit + vectors), `web/e2e/publicDoc.spec.ts` against the local relay harness. Harness change required: `relay/relay.js:67` currently accepts only kinds 1059 and 10002, so the test relay must be extended to accept (and serve) kind 30023 (and kind 5 for unpublish); its filters already support `kinds`, `authors`, `ids`, and `#<tag>`, and `ws://` loopback is allowed by `E2E_CSP`.

### Phase 2 — Publishing tooling and the first pages

- `content/index.md` (+ `content/README.md` conventions), `tools/publish-doc.mjs`, `tools/unpublish-doc.mjs` (Node ESM, `tools/node_modules` already has `nostr-tools@2.27.0` and `ws`).
- Generate the project publisher keypair (nsec into the password manager; see §7.3), publish kind 0 profile and kind 10002 relay list, set `PUBLISHER_PUBKEYS` in `web/src/core/public/config.ts`.
- Publish the first page; verify with `#/p/index` in a fresh browser profile. Optional: `workflow_dispatch`-only publish workflow using an environment-protected secret.

### Phase 3 — Optional polish

- `#/e/<nevent>` snapshots, `nostr:` link handling, kind-0 profile-name lookup for generic authors, per-relay diagnostics panel.
- Optional document cache: dedicated module + explicit `check-dist.mjs` allowlist amendment (see §7.6); optional NIP-46 (`BunkerSigner`, already in `nostr-tools@2.27.0` `nip46`) signing in the publish tool (see §7.3).

### Acceptance criteria

- **Unit:** newest `created_at` wins; tie → lowest id; invalid signature rejected; missing `d` rejected; oversized content/tag counts rejected; pinned-publisher mismatch rejected; `naddr` kind ≠ 30023 rejected.
- **E2E:** from a clean browser profile, open `/#/p/index` served by the local test relay → Markdown renders exactly as published; **no identity is created** (no IndexedDB `markdown-city` DB, no worker bootstrap) and no lock screen appears; a newer event for the same `d` replaces the page on Reload/Refresh; an unknown slug shows Not found; relay down shows the failure state; opening `#/` afterwards boots the normal app.
- **Gates:** `npm test`, `npm run build`, `npm run check:dist`, `npm run test:e2e` all pass with CSP and SW rules unchanged; bundle budget still met.

## 7. Resolved decisions (research completed 2027-01-01)

All seven open questions are now answered; each decision names the evidence it rests on.

### 7.1 Scope of authors — include the generic `naddr` viewer in v1

Decision: build both `#/p/<slug>` (pinned publisher) and `#/a/<naddr>` (any NIP-23 author) in Phase 1; keep `#/e/<nevent>` snapshots for Phase 3.

Basis: NIP-23 defines linking an article with the NIP-19 `naddr` code and `a` tag, so naddr is the standard share format Nostr clients emit; supporting it lets any Nostr long-form link open in our reader. The marginal cost is small — the same resolve/fetch/verify/select/render pipeline; the only extras are NIP-19 TLV decoding in pure core (the app already depends on `@scure/base` bech32 via `core/identity.ts`: no new package and no `nostr-tools` import from `src/ui`, which `check-dist.mjs:265` forbids) and an author label (bech32 npub; kind-0 display-name lookup deferred to Phase 3). Safety is unchanged because generic authors pass through the same signature check, bounds, and strict renderer; the pinned route still refuses any author outside `PUBLISHER_PUBKEYS`.

### 7.2 URL shape — hash routes only

Decision: `#/p/<slug>`, `#/a/<naddr>`, `#/e/<nevent>`; no pretty paths in v1.

Basis: GitHub Pages is static and has no rewrite rules. A path that is not a real file returns HTTP 404; the only customisation is a `404.html` page (GitHub Docs "Creating a custom 404 page for your GitHub Pages site"), which is why SPA pretty-URL setups need a redirect shim (`rafgraph/spa-github-pages`) and still have their frontend routes answered with a 404 status. Hash routes never reach the server: GitHub Pages (and the Service Worker navigation fallback) serves the real `index.html` with status 200 for every `#/...` URL, link previews/crawlers see a 200 response, and no hosting or audit change is required.

### 7.3 Publisher key custody

Decision:

- **Canonical secret:** the publisher nsec lives in the owner's password manager, never in git, the browser bundle, CI logs, or shell history. `tools/publish-doc.mjs` reads it from the `MDC_PUBLISHER_NSEC` environment variable or an interactive prompt and never accepts it as a CLI argument.
- **Routine publishing:** run locally by the owner (`node tools/publish-doc.mjs content/index.md`); this is the only path in v1.
- **Optional automation:** a `workflow_dispatch`-only workflow using a GitHub Actions secret is possible (GitHub encrypts secrets with Libsodium sealed boxes until use; admins create/manage them — GitHub Docs "Understanding GitHub secret types"). Because a repository secret is usable by any workflow in the repo, anyone able to edit workflows can use it; keep the secret in a protected GitHub Environment with required reviewers if anyone else gains write access.
- **Hardening option (Phase 3):** NIP-46 remote signing. `nostr-tools@2.27.0` already ships `nip46` with `BunkerSigner`, so the tool can later sign through a bunker URL and hold only a disposable client key — no nsec copy on the publishing machine or in CI.
- **Rotation:** `PUBLISHER_PUBKEYS: string[]` in `web/src/core/public/config.ts`, newest first, first entry is the default pinned key. Rotate by generating a new keypair, adding its pubkey to the allowlist, publishing kind 0 and kind 10002 with the new key, republishing every `content/*.md` under the same slugs, then removing the old pubkey after a grace period. Older events stay reachable by `nevent` links.

### 7.4 Images — stay inert

Decision: keep images inert in v1, including the NIP-23 `image` preview tag; render `[Image: alt — URL]` text as notes already do.

Basis: the renderer deliberately emits no `<img>` (`core/model/markdown.ts:16-22`, `MarkdownView.tsx:108-112`). `check-dist.mjs` requires the exact production CSP `img-src 'self' data: blob:` and fails any CSP that lists a third-party origin or an `http(s)://` URL (`check-dist.mjs:113-116`). Remote images would also leak every reader's IP address to arbitrary third-party hosts. Allowing them is a separate security-policy change (CSP + production audit + opt-in UI), not part of this feature.

### 7.5 Offline fallback for the landing page — none embedded

Decision: relays are the only source of truth; no Markdown is bundled into the shell.

Basis: measured behaviour of this exact 10-relay default set — all ten accepted browser-origin WebSockets from Chromium, Firefox, and WebKit; connect times ~0.4–6.8 s; every connect/EOSE/publish/fetch cycle succeeded in the clean run (`web/M0-FINDINGS.md`); the durability recheck returned 4/4 persisted events on all ten selected relays (`evidence/relays/SELECTION.md`). Fan-out to ten relays plus a clear failure state with Retry is adequate. An embedded copy would go stale the moment a relay update lands and would split the source of truth. Transient faults do occur (one 7 s Firefox connect timeout, occasional NIP-11 timeouts in `M0-FINDINGS.md`), which is why per-relay error reporting and Retry are in the states table; an optional cache is Phase 3 only (§7.6).

### 7.6 Caching — none in v1

Decision: no client-side document cache in v1; fetch on route entry and on Refresh.

Basis: the production audit currently forbids web storage outside the theme preference — `check-dist.mjs:261` fails any `src` file mentioning `localStorage`/`sessionStorage` other than `src/ui/theme.ts` — and the Service Worker is forbidden to cache relay traffic. A cache is technically easy (Web Storage is per-origin string storage; small JSON entries fit well within browser quotas), but adding one is a deliberate audit-policy change. If wanted later (Phase 3): one dedicated module plus an explicit allowlist entry in `check-dist.mjs`, keys namespaced `markdown-city-public:`, one entry per target capped at 48 KiB, a stale label with fetched-at time, stale-while-revalidate, and cleared by "Clear local data".

### 7.7 Naming and tooling locations

Decision:

- Normative spec once accepted: `docs/PUBLIC_DOCUMENTS_SPEC.md` (repo convention: UPPER_SNAKE `*_SPEC.md` for normative specs, e.g. `SYNC_SPEC.md`, `CLIENT_STATE_SPEC.md`, `MC2_SIDECAR_SPEC.md`, `AGENT_TOOLING_SPEC.md`; this working proposal keeps its own name).
- Source Markdown: `content/<slug>.md` at the repo root (+ `content/README.md`).
- Publish/unpublish tooling: `tools/publish-doc.mjs`, `tools/unpublish-doc.mjs` — **not** `scripts/`. Repo layout: `tools/` holds the Node ESM tools (`relay-probe.mjs`, `relay-burst-test.mjs`, `verify-relay-redundancy.mjs`, …) with `tools/node_modules` containing `nostr-tools@2.27.0` and `ws`; `scripts/` holds the shell build/test scripts (`build-*.sh`, `test-*.sh`).
- Publisher constants: `web/src/core/public/config.ts`.

### 7.8 Additional implementation constraints found during research (folded into §6)

- **Local test relay kinds:** `relay/relay.js:67` accepts only kinds 1059 and 10002; the Phase 1 E2E harness must be extended for kind 30023 (and kind 5 for the unpublish test). Its filter engine already supports `kinds`, `authors`, `ids`, `#<tag>`, `since`, `until`, and `limit`.
- **No literal `http(s)://` in `web/src`:** `check-dist.mjs:247` bans the string in application source; public-page links must be relative or hash routes, never absolute `https://` literals. Relay URLs (`wss://`) are unaffected.
- **UI-layer import rule:** `check-dist.mjs:265` forbids `src/ui/**` from importing `nostr-tools`, `@noble/*`, or `@scure/*`; NIP-19 decoding and event verification belong in `src/core/public/`.
- **Bundle headroom:** current production JS is ~704 KiB raw / ~233 KiB gzip against budgets of 1100 KiB raw / 320 KiB gzip (`web/M0-FINDINGS.md`); NIP-19 TLV decoding via the already-present `@scure/base` adds negligible size.

### 7.9 Sources consulted

- Local repo: `web/M0-FINDINGS.md`; `evidence/relays/SELECTION.md`; `web/scripts/check-dist.mjs`; `web/vite.config.ts`; `web/src/core/model/markdown.ts`; `web/src/ui/components/MarkdownView.tsx`; `web/src/core/identity.ts`; `web/src/core/event.ts`; `web/src/core/sync/relayClient.ts`; `web/src/ui/router.ts`; `web/src/main.tsx`; `web/src/ui/context.ts`; `web/src/worker/client.ts`; `relay/relay.js`; `tools/relay-probe.mjs`; `tools/node_modules/nostr-tools@2.27.0`; `git log` author history.
- External: NIP-23 (https://github.com/nostr-protocol/nips/blob/master/23.md), NIP-19 (https://github.com/nostr-protocol/nips/blob/master/19.md), NIP-09 (https://github.com/nostr-protocol/nips/blob/master/09.md), NIP-46 (https://github.com/nostr-protocol/nips/blob/master/46.md); GitHub Docs — custom 404 pages (https://docs.github.com/en/pages/getting-started-with-github-pages/creating-a-custom-404-page-for-your-github-pages-site), secrets reference (https://docs.github.com/en/actions/reference/security/secrets), secret types (https://docs.github.com/en/code-security/reference/secret-security/secret-types); `rafgraph/spa-github-pages` README (https://github.com/rafgraph/spa-github-pages); third-party NIP-23 client lists (https://nostr.co.uk/nips/nip-23/, https://github.com/nostrability/nostrability/issues/97) — Habla, YakiHonne, Blogstack, Highlighter (read/write) and Amethyst (read).
