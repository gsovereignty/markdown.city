# Public Reader Redesign Implementation Brief: The Reading Room

Status: implementation brief — ready to implement; no code changes accompany this document.
Date: 2027-01-01
Owner surface: the public web reader for `#/a/<naddr>` and `#/e/<nevent>` in `web/`

Related docs:
- [PUBLIC_DOCUMENTS_SPEC.md](PUBLIC_DOCUMENTS_SPEC.md) — normative public document, route, security, and reader contract
- [PUBLIC_DOCUMENTS_IMPROVEMENTS.md](PUBLIC_DOCUMENTS_IMPROVEMENTS.md) — prior public-document improvements and implementation status
- [e-ink-ux-design-rules.md](e-ink-ux-design-rules.md) — e-ink constraints that the `eink` theme must keep honoring
- [../web/README.md](../web/README.md) — web architecture, public-reader summary, and test commands

This brief turns the “Reading Room” proposal into an end-to-end implementation plan: visual
design, exact markup/state behavior, copy, accessibility, security invariants, tests, docs, and
rollout. It deliberately changes only the public reader surface; the private editor shell,
publishing flows, Apple apps, and Android app are out of scope.

## 1. Goal and success criteria

The public reader currently looks like a developer preview inside the Markdown City app. A
first-time, non-technical reader should instead see a **published essay from a small press**:
Markdown City is the publisher imprint, the article is the main character, and the cryptographic
details live in an accessible colophon at the end.

Success criteria:

1. A first-time reader can tell **who wrote the document, what it is, when it was published, and
   approximately how long it takes to read** before seeing any protocol identifiers.
2. The first screen contains **no raw `npub`, `NIP-05`, `naddr`, relay, event JSON, or `Refresh`
   control**. The words “npub”, “NIP-05”, “relay”, and “naddr” appear only inside the collapsed
   “About this document” colophon, technical failure details, or the privacy footer below the article.
3. The article reads as a designed publication: editorial serif typography, clear hierarchy,
   comfortable measure, restrained paper/ink palette, polished Markdown elements, graceful cover
   image treatment, and a subtle reading-progress indicator on paper/dark themes.
4. All existing verification and reuse capabilities remain available in one click: copy `naddr`,
   copy `nostr:` URI, copy share link, copy Markdown, download `.md`, copy/download/show raw event
   JSON, relay provenance, and refresh.
5. The reader still creates **no identity, no Worker, no IndexedDB database, no document cache,
   and no signature**. Verification, Blossom image safety, CSP, and route semantics are unchanged.
6. A non-technical visitor who finishes the article sees a welcoming closing card and can open a
   plain-language “What is Markdown City?” explanation before choosing whether to enter the editor.
7. The example live article renders completely at desktop and mobile widths, in light, dark, and
   e-ink themes, with no horizontal overflow and no technical metadata in the byline.

Example live document for manual QA (the article that motivated this brief):

```text
https://markdown.city/#/a/naddr1qvzqqqr4gupzpkg3j83suqzyfw2zcr5zet28pve279chvnpzwklwp0vexal06sr4qq0hwarx945hxttwdaehgun0vd4k2apdv9h8jamp0ykngvrpxyergaq2k6e?relay=wss%3A%2F%2Fbignot.es
```

The title is “WTF is Nostrocket anyway” by gsovereignty. It has no cover image and no summary, so
the title plate must look complete without either.

## 2. Current baseline and problems

Reference the existing implementation before editing:

- `web/src/ui/public/PublicDocumentView.tsx:170-344` renders the success header, byline metadata,
  interop section, provenance footer, loading state, and failure panel.
- `web/src/ui/public/PublicDocumentApp.tsx` resolves targets, fetches the document, and fetches the
  optional author profile. It currently applies the stored theme read-only with `useMemo`.
- `web/src/styles/index.css:1405-1610` holds the public-reader styles; `:1829-1886` holds the
  interop, cover, and profile styles. The public view inherits the app tokens and system sans-serif
  body font.
- `web/src/ui/components/MarkdownView.tsx` already has a `variant="public"` renderer that reuses
  the strict Markdown pipeline. `web/src/ui/components/BlossomImageView.tsx` renders verified
  Blossom media and inert non-Blossom images.
- `web/src/core/public/fetchDocument.ts:212,222,235,281,291,311` supplies the failure messages.
- `web/src/ui/public/PublicDocumentApp.tsx:16-31` supplies the invalid-target messages.
- `web/src/core/public/authorProfile.ts` fetches optional kind-0 display name/name/NIP-05 only. It
  does not fetch avatars, and this redesign must not add remote avatar requests.
- `web/src/ui/theme.ts` stores the theme preference under `markdown-city-theme` and applies
  `data-theme` (`light`, `dark`, `eink`).

Problems observed in the current page:

- The masthead is `Markdown City` plus a prominent `Refresh` button — app chrome, not a reading
  surface.
- The byline leads with `by`, a display name plus a `NIP-05 verified` badge, the full 63-character
  `npub1…`, and a NIP-05 address. On mobile, before the profile resolves, the byline can fall back
  to the raw `npub1…` string.
- The metadata line exposes `Language: en`, raw tag strings, and a `Published` prefix in the same
  low-contrast system sans type used by the editor.
- The title/body use a generic sans-serif layout with no editorial hierarchy, cover treatment,
  drop cap, progress indicator, or paper identity.
- The bottom “Read and verify” block reveals `naddr`, nostr URI, `Copy Markdown`, `.md`/JSON
  export, raw event JSON, and relay counts at the same visual level as the article.
- The footer uses `Open Markdown City` even though the reader is already on markdown.city; that link
  boots the private editor directly, with no explanation of what Markdown City is.
- The loading copy is `Looking for this document on relays…`; invalid-link copy mentions `NIP-19`
  and `kind`; not-found copy mentions relays. All are insider language on first contact.

## 3. Design direction: The Reading Room

### 3.1 Visual world

The public reader is a **published folio**, not an app screen. Markdown City acts like a small
independent press:

- Warm uncoated paper, deep ink, a single cobalt link/action accent, and a small vermilion imprint
  seal. The seal is an imprint mark, not a verification badge.
- Editorial serif for the title, summary, article body, and closing-card heading. System sans for
  interface chrome, byline, metadata, colophon controls, and footer. Monospace only for identifiers
  and technical values in the colophon, failure details, and code blocks.
- Minimal chrome: a thin masthead rule, a reading-progress hairline, and generous whitespace. No
  generic gradient hero, no glassmorphism, no drop-shadow cards, no floating action buttons.
- Technology is treated like a book’s **colophon**: available for verification and reuse at the
  back of the document, out of the reading path.
- The design must feel finished for documents with **no cover image and no summary**. The title
  plate carries the first screen on its own.

### 3.2 Page anatomy (required order)

```text
+------------------------------------------------------------------+
| [seal] Markdown City                         What is this?  Dark |
+------------------------------------------------------------------+
|  Published openly on Markdown City                               |
|                                                                  |
|  WTF is Nostrocket anyway                                        |
|                                                                  |
|  [G] by gsovereignty [check]                                     |
|  Published 21 Dec 2026 · 3 min read                              |
|  [Share]                                                         |
|  (optional summary, tags, cover image)                           |
|                                                                  |
|  Article body in serif, ~68ch measure                             |
|                                                                  |
|  +------------------------------------------------------------+  |
|  | Published with Markdown City                               |  |
|  | A calm place to write in Markdown and publish openly.      |  |
|  | Your words stay yours.                                     |  |
|  | [Start writing]  [What is Markdown City?]                  |  |
|  +------------------------------------------------------------+  |
|                                                                  |
|  ▸ About this document                                           |
|    (collapsed native <details> colophon)                         |
|                                                                  |
|  Privacy footer text                                             |
+------------------------------------------------------------------+
```

The reading-progress hairline is fixed at the very top edge of the viewport in paper/dark themes
only (hidden in e-ink). The masthead is not sticky; only the progress line stays fixed.

### 3.3 Typography and tokens

Use a system editorial serif stack for v1 — no remote font requests, no new binary assets, no CSP
changes. The serif must be visible on macOS, Windows, Android/Browser fallback, and Linux:

```css
--public-font-serif: "Iowan Old Style", "Palatino Linotype", Palatino, "Book Antiqua",
  Georgia, "Noto Serif", serif;
--public-font-sans: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,
  Helvetica, Arial, sans-serif;
--public-font-mono: ui-monospace, SFMono-Regular, Menlo, Consolas, "Liberation Mono", monospace;
```

Paper is the default `.public-screen` token set; `[data-theme="dark"] .public-screen` overrides it
with Midnight Ink; `[data-theme="eink"] .public-screen` overrides with the existing monochrome
e-ink contract. Defining Paper as the base also prevents a flash of app colors while the theme
effect runs.

| Token | Paper (light) | Midnight Ink (dark) | E-ink |
| --- | --- | --- | --- |
| `--public-bg` | `#f4eede` | `#131519` | `#f4f2ec` |
| `--public-surface` | `#fbf6ea` | `#1b1f25` | `#ffffff` |
| `--public-surface-2` | `#e9e0cd` | `#252a32` | `#e8e6df` |
| `--public-ink` | `#1d1c18` | `#f0e9db` | `#000000` |
| `--public-muted` | `#625b4e` | `#b4ab9c` | `#222222` |
| `--public-rule` | `#d7cbb4` | `#383d45` | `#000000` |
| `--public-accent` | `#1f5b8f` | `#8bb4dd` | `#000000` |
| `--public-seal` | `#b23a2b` | `#e57a64` | `#000000` |
| `--public-code-bg` | `#e9e0cd` | `#20252c` | `#e8e6df` |
| `--public-focus` | `#155a9c` | `#9cc8ff` | `#000000` |

Additional calibration:

- `--public-measure: 68ch`; `.public-document .markdown-body { max-width: 680px; margin-inline: auto; }`
- Title: `clamp(2.25rem, 6vw, 4.4rem)`, line-height `1.04`, letter-spacing `-0.03em`, serif,
  weight `600`, `text-wrap: balance; overflow-wrap: anywhere;`
- Summary/dek: `clamp(1.1rem, 1.5vw, 1.35rem)`, line-height `1.5`, muted, serif, max-width `62ch`
- Body: serif, `clamp(1.06rem, 0.4vw + 0.9rem, 1.2rem)` (about 17–19px), line-height `1.68`
- Meta/byline UI: sans, `0.84rem`, muted; body line-height never below `1.6`
- Masthead height roughly `64px`; content outer max-width `1120px`; title block max-width `880px`;
  body/end card/colophon max-width `680px`; page padding `clamp(18px, 4vw, 40px)`
- Layout must show at least the start of the article body in a `1280×800` window; do not inflate the
  title plate into an empty full-viewport hero.
- Paper/dark backgrounds may use a subtle CSS-only wash (`linear-gradient`/`radial-gradient`);
  e-ink must use a flat background with no gradients or shadows.

### 3.4 Motion and micro-interactions

- Paper/dark only: a restrained 300–400ms CSS fade/4px rise on `.public-document` mount (or on title
  and byline), disabled under `prefers-reduced-motion: reduce` and in `eink`.
- Reading progress: a 2px `--public-seal` hairline fixed at top, updated from a passive scroll
  listener using `requestAnimationFrame`, `aria-hidden="true"`, hidden for `eink`.
- Copy/share confirmation appears as a small paper toast/snackbar near the bottom of the viewport,
  using the existing `role="status"`/`aria-live="polite"` pattern. It must be static, high-contrast,
  and auto-dismiss after about 3 seconds.
- Links, buttons, and `<summary>` use visible `:focus-visible` outlines and restrained hover states.
  No parallax, scroll-jacking, carousels, or animated counters.
- `eink` disables all animations, transitions, gradients, shadows, and the progress hairline.

### 3.5 Decisions already made

Implement these without reopening the design debate:

1. The brand imprint in the masthead is **not a link**. It is a `<span className="public-brand">`
   with the seal + `Markdown City`; it must not accidentally boot the editor.
2. `Refresh` moves into the collapsed colophon as `Refresh document`. Failure states keep
   `Try again`.
3. The raw `npub` is removed from the primary byline and shown in the colophon. Display names
   remain clearly unverified unless NIP-05 verification succeeds. Never show a verification mark
   for self-declared metadata.
4. No remote avatars or remote fonts. Use a generated author initial or the imprint mark.
5. No new route is added. “What is Markdown City?” is an in-page modal/dialog.
6. Theme toggle writes only the existing `markdown-city-theme` key via `saveThemePref`. No other
   localStorage/sessionStorage use is introduced.
7. No existing read/verify/export capability is removed; it is only relocated into the colophon.
8. The reader remains identity-free and Worker/IndexedDB-free. Clicking `Start writing` or
   `Go to Markdown City` navigates to `#/`, which boots the private app exactly as before.

## 4. Functional requirements

### 4.1 PublicDocumentApp: state, theme, and target messages

In `web/src/ui/public/PublicDocumentApp.tsx`:

- Keep target resolution, `fetchPublicDocument`, profile fetch, title/meta updates, and retry
  behavior unchanged.
- Replace the read-only theme `useMemo` with `useState<ThemePref>(() => loadThemePref())`, compute
  `const resolvedTheme = resolveTheme(themePref, systemDark)`, apply it with the existing effect,
  and add:

```ts
const onToggleTheme = () => {
  const next: ThemePref = resolvedTheme === "dark" ? "light" : "dark";
  setThemePref(next);
  saveThemePref(next);
};
```

- Pass `theme={resolvedTheme}` and `onToggleTheme` to `PublicDocumentView`.
- Public reader continues to use the existing system-dark listener; if the stored preference is
  `system`, the initial resolution follows `prefers-color-scheme`; clicking the toggle commits an
  explicit `light` or `dark` preference. If the stored preference is `eink`, preserve it on load;
  clicking the toggle switches to an explicit `light`/`dark` value.
- Update invalid-target messages in `resolveTarget` to plain language:
  - malformed/unknown pointer or wrong pointer type: `Check that you copied the whole link, then try opening it again.`
  - wrong kind: `This link points to a different kind of content, not a Markdown document.`
  - catch-all fetch failure: `We couldn't load this document. Check your connection and try again.`
- Update failure messages in `web/src/core/public/fetchDocument.ts`:
  - wrong kind (`:222`, `:235`): `This link points to a different kind of content, not a Markdown document.`
  - no base relays (`:212`): `This document can't be opened right now. Try again later.`
  - all relays failed (`:281`): `The servers that hold this document didn't respond. Check your connection and try again.`
  - not found (`:291`, `:311`): `This link may be incomplete, or the writer may have removed the document.`
- Do not change failure codes or drop `relaysTried`. Keep `PublicDocumentApp` free of Worker,
  IndexedDB, identity, signing, or fetch calls beyond the existing document/profile pipeline.

### 4.2 Masthead, “What is this?”, and theme control

In `PublicDocumentView.tsx` / `PublicInfoDialog.tsx`:

- `<header className="public-header">` contains:
  - left: `<span className="public-brand"><PublicSeal /> Markdown City</span>` — not a link;
  - right: `<div className="public-masthead-actions">` containing
    `<button type="button" className="public-info-button">What is this?</button>` and the theme
    toggle `<button type="button" className="public-theme-toggle">`.
- Theme toggle shows a small inline sun/moon icon plus a visible text label (`Dark` when clicking
  switches to dark, `Light` when clicking switches to light) so it is not icon-only on e-ink.
  Its accessible name is `Switch to dark theme` or `Switch to light theme`. Icon is
  `aria-hidden="true"`; `type="button"`.
- `What is this?` sets local state `infoOpen = true` and renders `<PublicInfoDialog>`.
- `PublicInfoDialog` reuses `web/src/ui/components/Modal.tsx` (or adds an optional
  `dialogClassName` prop to it) so focus trapping, Escape, backdrop click, and focus restoration
  stay consistent. It must not import the private app, context, or worker modules.
- `PublicDocumentView` owns `infoOpen` and `copyStatus` state; no global state library is added.

### 4.3 Title plate, byline, and metadata

Replace the current `.public-doc-header`/`.public-meta` composition with the following:

1. `<p className="public-eyebrow">Published openly on Markdown City</p>` — small caps/uppercase
   sans, accent/ink-muted, letter-spacing `.14em`, font-size ~`.72rem`. This is the only phrase
   that mentions public publishing above the fold.
2. `<h1 className="public-title">{doc.title}</h1>`.
3. Optional `<p className="public-summary">{doc.summary}</p>` only when `doc.summary` is present.
4. Byline `<div className="public-byline">`:
   - author mark `<span className="public-author-mark" aria-hidden="true">` — generated initial
     from `profile?.displayName`; if no display name, render the small imprint/quill mark;
   - `<div className="public-author">` containing `by `, `<span className="public-display-name">`
     when a display name exists, or the plain text `an independent writer` when it does not;
   - when `profile?.nip05Verified` is true, render `<span className="public-verified-mark" role="img"
     aria-label="Domain-verified author" title="Verified by the author's domain (NIP-05)">`
     with an inline check SVG. Render **nothing** next to unverified names; never render raw
     `authorNpub` in the byline.
5. Meta row `<div className="public-meta">`:
   - `<span className="public-date">Published <time dateTime={isoDate(published)}>{formatDate(published)}</time></span>`
   - optional `<span className="public-date">Updated <time ...>...</time></span>` when `showUpdated`
   - `<span className="public-reading-time">{readingTime}</span>` when the body has at least one
     word. `readingTimeLabel(body)` = `Math.max(1, Math.ceil(words / 200)) + " min read"`, where
     words are whitespace-separated non-empty tokens after trimming. Hide when empty.
   - tags, when present, remain in `<span className="public-tags">` with `.public-tag` chips.
   - Language is **not** shown in the title plate; it appears in the colophon as
     `Language: English (en)` using `.public-language`.
6. Action row `<div className="public-title-actions">` with the primary `Share` button (see
   §4.4). Place tags/summary naturally below the title; keep spacing adaptive.
7. Cover image when `doc.image` exists: keep `BlossomImageView` with `className="public-cover"`,
   placed after the header content. Style it as full-width-of-title-block editorial media with
   `max-height` constrained to keep the title/first paragraph near the fold. Keep the verified
   source caption subtle and small. Non-Blossom image behavior inside the body remains unchanged.

Author states to implement explicitly:

| Profile state | Byline rendering | Colophon profile status |
| --- | --- | --- |
| `profile.nip05Verified === true` | display name + verified check mark | `Domain verified via <nip05> (NIP-05).` |
| display name present, not verified | display name, no check | `Display name is self-declared (not verified).` plus `Profile claim <nip05> is not verified.` when a NIP-05 string exists |
| no display name | `by an independent writer` | `No public profile was found for this author.` |

Keep `.public-author`, `.public-display-name`, `.public-date`, `.public-tags`, `.public-tag`,
`.public-title`, `.public-summary`, `.public-cover` selectors stable for existing tests.
`.public-npub` moves into the colophon; `.public-name-badge` is removed from the byline (tests
must use `.public-profile-status` in the colophon).

### 4.4 Share, copy, and feedback

- Add a primary `Share` button near the byline (`.public-share-button`, accessible name
  `Share this document`, visible label `Share`). Render it only when `shareUrl` exists (same
  derivation as today: `new URL("#/a/" + naddr, window.location.href).toString()` using relay hints
  from the winning document).
- Share handler:
  1. If `navigator.share` is available, call `navigator.share({ title: doc.title, text: doc.summary || doc.title, url: shareUrl })`.
  2. Treat `AbortError` as user cancellation with no error message.
  3. If sharing is unavailable or fails for another reason, copy `shareUrl` using the existing
     `copy("Link", shareUrl)` clipboard path.
- Keep `copyStatus` text (`role="status"`, `aria-live="polite"`, class `.public-copy-status`)
  as a fixed, accessible toast near the bottom of the viewport; auto-clear after ~3 seconds with a
  cleanup timer. Copy actions inside the colophon also update this toast.
- Existing copy helper wording stays compatible: `<label> copied to clipboard.`; the failed copy
  message remains `Copy failed — select the text and copy manually.`
- Export/copy tools live in the colophon (see §4.5), not in the article flow.

### 4.5 “About this document” colophon and preserved tools

Convert the existing `.public-interop` section into a collapsed native `<details>` element:

```tsx
<details className="public-colophon public-interop">
  <summary className="public-colophon-summary">About this document</summary>
  <div className="public-colophon-body">...</div>
</details>
```

Requirements:

- Closed by default. A click/keyboard toggle opens it; no JS state is required for open/close.
- Keep every existing verification and export capability and existing stable selectors/classes:
  - Author section: `.public-npub` with full `authorNpub`, `.public-profile-status`
    (verified/self-declared/no-profile text), `.public-nip05` when present, and language row
    `.public-language` (display `English (en)` style, containing the raw code).
  - Document address section: `naddr` element with id `public-naddr` and `.public-naddr`, buttons
    `Copy naddr`, `Copy nostr URI`, `Copy share link`, and `<p className="meta-line public-nostr-uri">`.
  - Provenance: `<footer className="public-provenance">` containing
    `Found on {relaysWithDoc.length} of {relaysTried.length} relays` and the event id
    (`.public-event-id`). Show the relays tried as a compact list (`.public-relay-list`), optionally
    marking relays that returned the document; technical word “relays” is acceptable inside this
    colophon.
  - Copy & export row: `Copy Markdown`, `Download .md`, `Copy raw event JSON`,
    `Download event JSON`, and the existing toggle button whose text is `Show raw event JSON` /
    `Hide raw event JSON` with `<pre className="public-raw-event" data-raw-event="true">`.
  - Refresh button: `Refresh document` (`.btn.btn-small`), calling existing `onRefresh`. This
    replaces the old masthead `Refresh` button while preserving newer-event pickup behavior.
- Put `.public-provenance` inside the colophon; do not show relay counts, event IDs, or raw JSON
  in the article body/secondary chrome.

### 4.6 Loading, failure, and not-found states

Replace the loading spinner/text with a static article-shaped skeleton:

- `.public-state.public-loading` with `role="status"` and `aria-live="polite"`;
- visible label `Opening this document…` plus a few static `aria-hidden` skeleton lines
  (title, byline, body) with class `.public-skeleton-line`; no shimmer/animation (especially in
  e-ink).

Failure panel changes:

- Keep `.public-failure[data-failure-code]`, `.public-failure-message`, `.public-actions`, and
  NIP-89 `.public-nip89` / `.public-nip89-list` / `.public-nip89-recommended` markup and safety
  filtering unchanged.
- Use a heading map in `PublicDocumentView.tsx`:

| Code | Heading | Body | Actions |
| --- | --- | --- | --- |
| `invalid-target` | `This link doesn't open a document` | plain-language message from `PublicDocumentApp` / `fetchDocument` (see §4.1) | `Go to Markdown City` (`href="#/"`); no retry |
| `not-found` | `We couldn't find this document` | `This link may be incomplete, or the writer may have removed the document.` | `Try again` (button), `Go to Markdown City`; NIP-89 handlers when available |
| `all-relays-failed` | `We couldn't reach the servers` | `The servers that hold this document didn't respond. Check your connection and try again.` | `Try again`, `Go to Markdown City` |
| default | `We couldn't load this document` | `failure.message` | `Try again`, `Go to Markdown City` |

- Move relay diagnostics and the raw failure code into a collapsed `<details>` inside the panel
  labeled `Technical details`; keep the relays list class `.public-relay-list` there. User-facing
  copy must not mention `NIP-19`, `kind`, relay jargon, or raw pointer details.
- Rename the NIP-89 section heading from technical phrasing to `Open in a Nostr app` and keep the
  explanatory note: `These apps are suggested by Nostr users. Markdown City doesn't run them.`
  Keep handler validation, ordering, `target="_blank"`, and `rel="noopener noreferrer"`.
- Keep button label `Try again` (not `Retry`) for retryable failures. Update tests accordingly.
- Footer privacy text remains visible below the article/failure and is not hidden inside the
  colophon. Preserve both existing disclosures about IP addresses / Blossom image servers and
  “No identity is created and nothing is signed.”

### 4.7 End card and “What is Markdown City?” dialog

After the Markdown body, before the colophon, add a calm closing card (`.public-endcard`):

- Heading: `Published with Markdown City`
- Body: `A calm place to write in Markdown and publish openly. Your words stay yours.`
- Primary link/button: `Start writing` → `href="#/"` (boots the private app as before)
- Secondary button: `What is Markdown City?` → opens `PublicInfoDialog`

`PublicInfoDialog` content:

- Title: `What is Markdown City?`
- Paragraph 1: `Markdown City is a calm place to write and publish Markdown documents. This page is a public document someone chose to share.`
- Paragraph 2: `Anyone can read a public document without an account. You can share the link, save a Markdown copy, or check who published it under “About this document.”`
- Paragraph 3: `Public documents are shared on an open network called Nostr, so they aren’t tied to a single website.`
- Actions: primary link `Start writing` (`href="#/"`) and secondary button `Back to the document`
  (closes the dialog).
- Dialog must use the existing modal focus trap/Escape/backdrop behavior, restore focus to the
  triggering control, and not trigger any identity/Worker/IndexedDB code until the visitor actually
  follows a `#/` link.

Replace the old `.public-footer` `Open Markdown City` link with the end-card CTAs. The footer
keeps only the privacy note. For failure states, the `Go to Markdown City` link in `.public-actions`
is the equivalent route to `#/`.

### 4.8 Markdown body styling

Scope all publication styling to `.public-document .markdown-body` so the note editor and internal
`variant="note"` view are unchanged:

- Serif body, comfortable measure and line-height; headings in serif with strong hierarchy and
  `text-wrap: balance`; paragraphs `text-wrap: pretty`.
- Link color `--public-accent`, underline with offset; hover/focus thickness change.
- Blockquotes with a left rule and muted serif italic; lists with generous spacing and accent
  markers; tables with rules and readable padding; `hr` as a restrained rule.
- Inline code and code fences in `--public-font-mono` with `--public-code-bg`, borders, overflow
  handling, and a readable font-size; keep existing Markdown renderer behavior and HTML escaping
  untouched.
- Images: `.markdown-body .blossom-image-wrap` full-width-of-measure, rounded corners, border;
  keep captions/error/retry states legible; non-Blossom inert image text remains plain and safe.
- Optional polish only if it does not complicate the first implementation: a drop cap on a first
  `<p>` paragraph when it has a long enough lead sentence, or a subtle pull-quote style. Do not
  apply a drop cap to short bold lede lines.
- Print stylesheet (optional follow-up): hide masthead, end card, colophon, toast, progress bar;
  print serif body on white.

### 4.9 Themes, responsive behavior, and e-ink

- Paper (light), Midnight Ink (dark), and Existing E-ink themes must all be tested. `eink` must
  have no color-only meaning, no gradients/shadows/animations/transitions, no progress hairline,
  and visible outlines/text labels for controls.
- Theme toggle in the masthead persists via `saveThemePref`; verify `html[data-theme]` changes and
  the masthead label/icon update. No theme flicker beyond the existing initial effect.
- Breakpoints: single column from 320px upward; body measure full width minus page padding on
  mobile; title font size clamps down; byline stacks gracefully; monogram never wraps below 24px;
  no horizontal scrolling from long titles, npub/naddr, raw JSON, or code blocks (use
  `overflow-wrap:anywhere`/scroll containers inside the colophon and pre blocks).
- At ≤599px: reduce masthead padding, hide no controls, keep `What is this?` and the labeled theme
  toggle usable with 44px minimum touch targets.
- Check 320px, 390px, 768px, 1280px, and 1440px widths. Verify the first paragraph is visible
  near the fold at 1280×800 and that the title plate does not become a full-screen empty hero.

### 4.10 Accessibility

- WCAG 2.2 AA contrast in Paper and Midnight; e-ink hierarchy built from weight, size, rules, and
  labels rather than color.
- Text scaling to 200% without clipping/overlap; no fixed-height text containers on byline/end
  card/colophon; body line-height at least 1.6.
- Semantic structure: one `h1` (document title), section `h2`s inside the colophon/end card, native
  `<details>/<summary>`, `<time dateTime>`, `<article>`, `<footer>`, `<button type="button">`.
- Focus-visible outlines on every interactive element; keyboard-opens/closes colophon and dialog;
  `Escape` closes dialog; focus restored; toasts announced via `role="status"`/`aria-live="polite"`.
- Icons are `aria-hidden`; icon/label buttons expose accessible names (share, theme, info, copy).
- Respect `prefers-reduced-motion: reduce` and the e-ink no-motion contract.

### 4.11 Security, privacy, and invariant checks

These must remain true after implementation:

- Public routes create **no identity**, read no keys, sign nothing, start no Worker, open no
  IndexedDB database, show no lock screen/note list, and make no document request beyond existing
  relay/Blossom/profile behavior.
- Only `localStorage` key allowed is the existing `markdown-city-theme` via `loadThemePref` /
  `saveThemePref`; no document or metadata caching is added.
- Raw HTML remains disabled; public links remain allowlisted; `nostr:` document link rewriting
  stays intact; non-Blossom images remain inert; Blossom media remains SHA-256/MIME/size verified
  through `BlossomImageView`.
- No remote avatars, fonts, images, or analytics are added; no new network origins exist. The
  production CSP in `web/scripts/check-dist.mjs`/built `index.html` stays unchanged.
- Kind-0 display names and NIP-05 claims remain untrusted metadata: only a successful NIP-05
  verification shows a check mark, and unverified names are labeled self-declared in the colophon.
  Full `npub`, NIP-05, event id, naddr, relays, and raw JSON remain available in the colophon.
- Share links keep the existing relay-hint `naddr` derivation; `?relay=` overrides and `nevent`
  snapshot routes keep working.
- Private note/editor behavior, publish dialogs, sync/outbox, Service Worker media policy, and
  Apple/Android apps are untouched.

## 5. Copy deck (exact new/changed strings)

| Surface | Exact copy |
| --- | --- |
| Masthead brand | `Markdown City` (non-link imprint with seal) |
| Masthead info button | `What is this?` |
| Theme toggle visible label | `Dark` (when action switches to dark) / `Light` (when action switches to light) |
| Theme toggle accessible name | `Switch to dark theme` / `Switch to light theme` |
| Title eyebrow | `Published openly on Markdown City` |
| Byline fallback | `by an independent writer` |
| Verified mark accessible label | `Domain-verified author` |
| Verified mark title | `Verified by the author's domain (NIP-05)` |
| Reading time | `<N> min read` (1 min minimum; hidden for empty body) |
| Share button text / accessible name | `Share` / `Share this document` |
| Loading | `Opening this document…` |
| End card heading | `Published with Markdown City` |
| End card body | `A calm place to write in Markdown and publish openly. Your words stay yours.` |
| End card actions | `Start writing` (link to `#/`), `What is Markdown City?` (opens dialog) |
| Info dialog title | `What is Markdown City?` |
| Info dialog paragraphs | `Markdown City is a calm place to write and publish Markdown documents. This page is a public document someone chose to share.` / `Anyone can read a public document without an account. You can share the link, save a Markdown copy, or check who published it under “About this document.”` / `Public documents are shared on an open network called Nostr, so they aren’t tied to a single website.` |
| Info dialog actions | `Start writing` (link to `#/`), `Back to the document` (closes) |
| Colophon summary | `About this document` |
| Colophon section headings | `Author & verification`, `Document address`, `Where it was found`, `Copy & export` |
| Colophon profile status | `Domain verified via <nip05> (NIP-05).` / `Display name is self-declared (not verified).` + optional `Profile claim <nip05> is not verified.` / `No public profile was found for this author.` |
| Colophon language | `Language: English (en)` (localized name where available, raw code in parentheses) |
| Colophon refresh button | `Refresh document` |
| Colophon preserved labels | `naddr`, `nostr URI`, `Copy share link`, `Copy naddr`, `Copy nostr URI`, `Copy Markdown`, `Download .md`, `Copy raw event JSON`, `Download event JSON`, `Show raw event JSON`, `Hide raw event JSON`, `event id` |
| Failure heading: invalid | `This link doesn't open a document` |
| Failure heading: not found | `We couldn't find this document` |
| Failure heading: relays down | `We couldn't reach the servers` |
| Failure heading: fallback | `We couldn't load this document` |
| Invalid link body | `Check that you copied the whole link, then try opening it again.` |
| Wrong kind body | `This link points to a different kind of content, not a Markdown document.` |
| Not found body | `This link may be incomplete, or the writer may have removed the document.` |
| Relays failed body | `The servers that hold this document didn't respond. Check your connection and try again.` |
| No relays configured body | `This document can't be opened right now. Try again later.` |
| Failure actions | `Try again` (retryable states only), `Go to Markdown City` (link to `#/`) |
| Failure technical disclosure | `<summary>Technical details</summary>` (contains failure code + `.public-relay-list`) |
| NIP-89 failure heading / note | `Open in a Nostr app` / `These apps are suggested by Nostr users. Markdown City doesn't run them.` |
| Footer privacy note | Keep the existing two sentences: public relays/Blossom image servers can see an IP address; no identity is created and nothing is signed. |
| Copy toast | existing `<label> copied to clipboard.` / `Copy failed — select the text and copy manually.`; Share fallback uses label `Link` |

Do not introduce “NIP-19”, “kind 30023”, “relay”, “naddr”, or “npub” into first-layer copy
except the document title/body itself, which is user content.

## 6. Files, component boundaries, and implementation order

### 6.1 File map

| File | Change |
| --- | --- |
| `web/src/ui/public/PublicDocumentApp.tsx` | Theme state + toggle/persist; pass theme props; update invalid-target and catch-all messages. Keep fetch/profile effects and no-Worker/no-IDB behavior. |
| `web/src/ui/public/PublicDocumentView.tsx` | Major markup refactor: masthead, title plate, byline, share/toast, end card, colophon, loading skeleton, friendly failure headings/actions/technical details; keep range/failure state handling. |
| `web/src/ui/public/PublicInfoDialog.tsx` | New small component for “What is Markdown City?” using existing `Modal`; no private app imports. |
| `web/src/ui/public/PublicMarks.tsx` | New inline SVG components: `PublicSeal` (imprint mark) and `PublicVerifiedMark` (check inside a labeled wrapper by caller), plus optional theme icons. Decorative SVGs `aria-hidden="true"`, `focusable="false"`. |
| `web/src/ui/public/format.ts` | New pure helpers: `readingTimeLabel(body)`, `languageLabel(code)`, `authorInitial(displayName)` (no DOM/remote calls). |
| `web/src/ui/components/Modal.tsx` | Only if needed: add optional `dialogClassName?: string` (or equivalent) so public info dialog can be styled without changing private dialog behavior. |
| `web/src/core/public/fetchDocument.ts` | Replace user-facing failure message strings with the plain-language copy in §4.1; no pipeline logic changes. |
| `web/src/styles/index.css` | Public-scoped tokens/typography/layout/prose/end card/colophon/dialog/skeleton/progress/motion/responsive/e-ink styles. Do not restyle the private app. |
| `web/tests/publicPresentation.test.ts` | New unit tests for `format.ts` helpers (and any pure copy/status helpers). |
| `web/e2e/publicDoc.spec.ts`, `web/e2e/publicMedia.spec.ts` | Update affected assertions/selectors and add reader redesign coverage per §7. |
| `docs/PUBLIC_DOCUMENTS_SPEC.md` | Update §6/§7/§8 reader invariants, states, theme storage, copy, and plug-in behavior; update test-count notes if touched. |
| `README.md`, `web/README.md` | Update public-reader descriptions (byline/colophon/theme toggle/CTA copy) to match the new UI. |
| `web/scripts/check-dist.mjs` | No change expected. Do not add remote assets or CSP allowances. |

Do not import `ui/App`, `ui/context`, `worker/client`, or identity modules into any public-reader
component. Keep `main.tsx` route splitting unchanged (no new route).

### 6.2 DOM and selector contract

Keep these stable for existing tests and docs unless the same change updates all callers:

- Existing: `.public-screen[data-public-state]`, `.public-main`, `.public-state`,
  `.public-loading`, `.public-failure[data-failure-code]`, `.public-failure-message`,
  `.public-actions`, `.public-document`, `.public-doc-header`, `.public-title`, `.public-summary`,
  `.public-meta`, `.public-author`, `.public-display-name`, `.public-date`, `.public-tags`,
  `.public-tag`, `.public-cover`, `.public-document .markdown-body`, `.public-interop`,
  `.public-naddr`, `.public-nostr-uri`, `.public-npub`, `.public-nip05`, `.public-language`,
  `.public-provenance`, `.public-relay-list`, `.public-raw-event`, `.public-copy-status`,
  `.public-nip89`, `.public-nip89-list`, `.public-nip89-recommended`, `.public-footer`.
- New: `.public-seal`, `.public-masthead-actions`, `.public-info-button`, `.public-theme-toggle`,
  `.public-eyebrow`, `.public-byline`, `.public-author-mark`, `.public-verified-mark`,
  `.public-reading-time`, `.public-title-actions`, `.public-share-button`, `.public-endcard`,
  `.public-colophon`, `.public-colophon-summary`, `.public-colophon-body`, `.public-profile-status`,
  `.public-info`, `.public-progress`, `.public-skeleton-line`.
- Moved: `.public-npub`, `.public-nip05`, `.public-language`, `.public-provenance`, and export
  controls now live inside `<details class="public-colophon public-interop">` (closed by default).
- Removed from byline: `.public-name-badge` (replace test coverage with `.public-profile-status`
  in colophon and `.public-verified-mark` only for verified authors). `.public-brand` remains but
  is a non-link span.
- `.public-footer` keeps the privacy text; its `Open Markdown City` link is replaced by the end
  card `Start writing` link and failure-panel `Go to Markdown City` link.

### 6.3 Implementation order

1. **Foundation:** add `format.ts` helpers + unit tests; update `fetchDocument.ts` and
   `PublicDocumentApp.tsx` message/theme state. Verify existing unit tests still pass.
2. **Components and state:** split `PublicMarks.tsx`, `PublicInfoDialog.tsx`; refactor
   `PublicDocumentView.tsx` success/loading/failure markup; add share behavior, toast, colophon,
   end card, and theme props. Keep existing fetch/profile logic untouched.
3. **Visual system:** implement public-scoped CSS tokens/typography/layout/prose/motion/responsive/
   e-ink styles. Do not modify private app rules. Confirm light/dark/e-ink rendering.
4. **Tests:** update existing E2E selectors/text and add new reader coverage. Run unit, typecheck,
   build, dist audit, E2E build, and all three browser engines.
5. **Docs:** update `PUBLIC_DOCUMENTS_SPEC.md`, `README.md`, `web/README.md`; record any deviations.
6. **Manual QA:** desktop/mobile viewports, themes, example live article, slow/missing profile,
   keyboard/focus, reduced motion, e-ink. Only then consider optional polish (self-hosted serif,
   print stylesheet, per-code-block copy, sticky share rail).

## 7. Test plan

### 7.1 Unit tests (`web/tests/`)

Add `web/tests/publicPresentation.test.ts` (vitest uses `tests/**/*.test.ts`) covering:

- `readingTimeLabel`: empty/whitespace -> `null`; 1 word -> `1 min read`; 200 words ->
  `1 min read`; 201 words -> `2 min read`; multiple spaces/newlines; deterministic at boundaries.
- `languageLabel`: `en` -> `English (en)`; unknown/invalid code falls back safely; no throw when
  `Intl.DisplayNames` is unavailable or throws.
- `authorInitial`: names with spaces/Unicode/leading punctuation, single word, empty/null -> safe
  fallback character or `null` as defined by the helper.
- If a pure helper is added to map failure copy/status strings, test every failure code and
  duplicate author-profile state.

Existing core tests (`publicDoc.test.ts`, `publicPublish.test.ts`, `blossom.test.ts`,
`authorProfile.test.ts`, etc.) must continue passing; update only if a changed core failure string
is asserted anywhere.

### 7.2 E2E updates and new coverage

Update `web/e2e/publicDoc.spec.ts`:

- “public page renders without identity…” lines 157–209: byline now shows the display name or
  fallback, not `.public-npub`; open the colophon before asserting `.public-npub`, `.public-naddr`,
  `.public-provenance` (“Found on 1 of 1 relays”), copy/export controls, and raw event JSON.
  Keep assertions for `.public-document`, `.public-title`, `.public-summary`, `.markdown-body`,
  safe links, inert images, non-Blossom image behavior, no worker/IDB/identity, footer IP/privacy
  copy, and no `.sidebar`.
- “newer event replaces the page on Refresh and reload” lines 212–247: open
  `.public-colophon` and click `Refresh document` instead of the old header `Refresh`; keep the
  “newer event replaces title/body and shows Published/Updated” assertions.
- failure test lines 250–299: update headings/messages to the new copy, open `Technical details`
  before checking `.public-relay-list`, assert `Try again` only for retryable failures, and assert
  `Go to Markdown City` is visible on all failure states. Keep `data-failure-code` assertions for
  `not-found`, `all-relays-failed`, `invalid-target`, and wrong-kind. Keep NIP-89 handler coverage
  in `publicMedia.spec.ts` (class and labels change only where specified).
- generic `naddr`/`nevent` test lines 301–337: assert author fallback/display name and open the
  colophon to check `.public-npub`; click the end-card `Start writing` link (or failure
  `Go to Markdown City`) to confirm `#/` still boots the private app (`.sidebar .brand` visible).
- Update line 419/420 where reader profile assertions reference `.public-npub`/provenance.

Update `web/e2e/publicMedia.spec.ts`:

- Seed profile test lines 278–310: assert `.public-display-name` equals `Photo Author`; there is no
  `.public-name-badge` in the byline; open the colophon and check `.public-profile-status` says
  self-declared/unverified; `.public-language` lives in the colophon and contains `en`; `.public-npub`
  lives in the colophon; `.public-tags` still contains `#markdown`; cover/body Blossom images still
  reach `data-blossom-state="loaded"`; open the colophon before clicking `Show raw event JSON` and
  checking `.public-nostr-uri` / `.public-naddr`.
- Keep verification/failed-cover/fallback/NIP-89 tests; update any old failure wording or
  `Open Markdown City` selector if not already shared with `publicDoc.spec.ts`.

Add new E2E coverage (in `publicDoc.spec.ts` or a focused `publicReader.spec.ts`):

1. **First-screen contract:** success view has eyebrow/title/display name or `an independent
   writer`/published date/read time/Share; byline does not contain `npub1` or `NIP-05`; no
   `.public-colophon` content is visible while closed; footer privacy remains.
2. **Colophon disclosure:** closed by default; click summary opens it; `Copy naddr`, `Copy nostr
   URI`, `Copy share link`, `Copy Markdown`, `Download .md`, raw JSON toggle, and `Refresh document`
   are present and usable; keyboard (Enter/Space on summary) works.
3. **Info dialog:** header `What is this?` opens dialog titled `What is Markdown City?`; Escape and
   `Back to the document` close it; focus returns to trigger; end-card `What is Markdown City?`
   opens the same dialog; `Start writing` has `href="#/"`.
4. **Theme toggle:** initially follows stored/system theme; clicking toggles `html[data-theme]`
   between light/dark; masthead label/accessible name update; `localStorage["markdown-city-theme"]`
   matches explicit choice. Do not require e-ink toggle path in E2E; add unit/manual coverage for
   stored e-ink rendering.
5. **Share/copy feedback:** stub `navigator.clipboard.writeText` (and `navigator.share` fallback)
   in `addInitScript` if browser clipboard permissions are flaky across engines; assert Share copies
   the same `#/a/<naddr>` URL with relay hints and the toast updates; `Copy Markdown` updates toast.
6. **Mobile:** set viewport `390×844`; assert title, byline/fallback, Share, first body paragraph
   visible; `document.documentElement.scrollWidth <= window.innerWidth`; raw `npub` is not in the
   byline; colophon dialog/details remain usable.
7. **Preserved invariants:** reuse existing no-Worker/no-IDB/no-identity assertions on a public
   route; assert no new external requests appear when opening a public doc (e.g., no image/font
   requests beyond the local relay/Blossom fixtures already expected).

### 7.3 Manual/visual QA

- Use the example live article above in a clean browser profile; check desktop 1280×800, 1440×900
  and mobile 390×844 in Paper and Midnight Ink, plus e-ink preview (`data-theme=eink`).
- Verify at `200%` browser zoom: no clipped/overlapping byline, title, dialog, colophon, or code
  blocks; no horizontal page scroll at 320px.
- Test with and without a kind-0 profile; slow/throttled relay response must never show raw `npub`
  in the byline; verified vs unverified profile states must render the correct mark/status.
- Keyboard-only pass: tab order masthead → title → Share → article links → end card → colophon
  summary → colophon controls; Escape closes dialog; focus visible everywhere.
- Screen-reader spot check: dialog name/role, `Share this document`, verified mark label, colophon
  headings, toast announced.
- `prefers-reduced-motion` and e-ink checks: no fade/rise/progress/gradient/shadow; static loading
  skeleton; visible labels on theme/info/share controls.
- Confirm the footer privacy sentences and all existing markdown safety behavior remain intact.

### 7.4 Automated gates

Run from `web/` (all must pass):

```bash
npm test
npm run typecheck
npm run build
npm run check:dist
npm run build:e2e
npm run test:e2e
```

`check:dist` must still report the strict CSP and stay within total/JS size budgets. Do not modify
Apple or Android code; their existing tests are unaffected, but do not change shared docs in a way
that contradicts `PUBLIC_DOCUMENTS_SPEC.md` without updating it.

## 8. Definition of done

- [ ] First screen shows editorial title plate, human byline/fallback, readable date, reading time,
      Share, tags/summary when present; no raw npub/NIP-05/relay/naddr/Refresh in the first layer.
- [ ] Byline never flashes or falls back to raw `npub1…`; verified check appears only for verified
      NIP-05 profiles; colophon states self-declared verification status correctly.
- [ ] Paper/Midnight/E-ink public tokens and serif body typography implemented, scoped to
      `.public-screen`/`.public-document`; private app visuals unchanged.
- [ ] Share button uses Web Share/clipboard fallback; copy feedback toast works and is announced.
- [ ] Colophon is collapsed by default, preserves every read/verify/export tool and class contract,
      includes `Refresh document`, and is keyboard operable.
- [ ] End card and `What is Markdown City?` dialog implemented with exact copy and accessible
      focus/Escape behavior; `Start writing`/`Go to Markdown City` preserve `#/` app boot.
- [ ] Loading skeleton and friendly failure/not-found states match §4.6; NIP-89 handlers remain
      safe; technical failures live under `Technical details`.
- [ ] Footer privacy disclosures preserved; no new storage/network/remote assets; no identity,
      Worker, IndexedDB, signing, or document caching on public routes; CSP/build budgets pass.
- [ ] Existing and new unit/E2E tests updated; all gates in §7.4 pass across Chromium, Firefox,
      and WebKit; manual QA passes for desktop/mobile/themes/reduced motion.
- [ ] `docs/PUBLIC_DOCUMENTS_SPEC.md`, `README.md`, and `web/README.md` updated to reflect the new
      reader UI, copy, theme toggle, colophon, and footer CTA behavior.

## 9. Out of scope and optional follow-ups

Do not fold these into the required implementation unless separately scoped:

- A new public welcome landing route (e.g., `#/welcome`) or a public reading list/recommendation
  feed; this brief uses the in-page info dialog and end card instead.
- Self-hosted webfonts (if chosen later, use subset WOFF2, `font-display: swap`, relative asset
  URLs, no remote font origins, and re-run `check:dist`).
- Per-code-block copy buttons, pull-quote reconstruction, static prerendering/OG cards for
  hash-routed documents, analytics, comments/replies, or editing in the reader.
- Sticky side share rails on wide screens, print stylesheets, or generated publication artwork.
- Changes to publishing, Blossom media, private sync, Apple/iOS, or Android UI.

If a follow-up is attempted later, keep the same invariant: the public reading experience must
never create or inspect a user identity, and technical verification data must remain available
without dominating the article.
