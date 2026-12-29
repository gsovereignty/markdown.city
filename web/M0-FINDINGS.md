# M0 Feasibility Findings — Markdown City Web

Recorded: 2026-12-29 (local session time; probe JSON timestamp `2026-12-29T12:41Z`).

Environment: macOS 26.3.1 arm64, Node v26.5.0, Playwright 1.66.1, Chromium 161.0.8219.4, Firefox 162.0.1, WebKit 27.2. Probe command:

```bash
cd web
npm run probe:relays -- --out /tmp/m0-relay-probe2.json
```

The probe serves a blank local page and, from each browser engine, opens a browser `WebSocket` to each relay in `src/core/types.ts` `DEFAULT_RELAYS`. Per relay/engine it (1) connects, (2) sends `["REQ", …, {"kinds":[1059],"#p":[random test pubkey],"limit":1}]` and waits for `EOSE`, (3) publishes a fresh NIP-44 v2 encrypted, signed NIP-59 kind-1059 wrap with a valid `p` tag and waits for `OK`, (4) fetches that event back by id and decrypts it in Node with the recipient key. NIP-11 metadata is fetched over HTTPS from Node as best-effort supplemental information. No relay traffic is needed for the app itself to work, and this probe is not part of CI.

## Browser relay matrix

Second run (clean; default 10 relays × 3 engines = 30 combinations):

| Engine | Connected | EOSE | Publish accepted | Roundtrip fetched + decrypted |
| --- | --- | --- | --- | --- |
| Chromium 161 | 10/10 | 10/10 | 10/10 | 10/10 |
| Firefox 162 | 10/10 | 10/10 | 10/10 | 10/10 |
| WebKit/Safari 27.2 | 10/10 | 10/10 | 10/10 | 10/10 |

All ten default relays accepted browser-origin WebSockets from all three engines. No `AUTH`, `CLOSED`, restricted-write, or payment-required responses were observed. Connect times in the clean run ranged from ~0.4 s to ~6.8 s (`nostr.data.haus` from Firefox was the slowest at 6.76 s; most were under 2 s; `relay.satlantis.io` was ~1–2.9 s in the first run).

### Per-relay NIP-11 summary

All relays returned HTTP 200 for NIP-11 (with occasional transient timeouts noted below). Reported limitations did not require auth or payment and did not mark writes restricted. Reported maximum message lengths ranged from 131,072 to 4,194,304 bytes; relay software included `nostr-rs-relay`, `strfry`, `rnostr`, and Ditto Relay.

| Relay | Connect range (clean run) | NIP-11 reported | Notes |
| --- | --- | --- | --- |
| `wss://nostr.middling.mydns.jp` | 0.42–0.97 s | nostr-rs-relay; max_message_length 262144 | One transient NIP-11 HTTPS timeout in the clean run; WS probe passed all engines |
| `wss://relay.ditto.pub` | 0.89–1.12 s | Ditto Relay; max_message_length 4000000; auth_required false; min_pow_difficulty 0 | All engines passed |
| `wss://relay.coinos.io` | 0.75–2.41 s | strfry; max_message_length 4194304 | All engines passed |
| `wss://nostr.data.haus` | 2.34–6.76 s | strfry; max_message_length 131072; max_limit 500; max_subscriptions 20 | Slowest connect observed; one Firefox 7 s connect timeout in the first run, succeeded on rerun |
| `wss://relay.satlantis.io` | 0.91–1.19 s | strfry; max_message_length 131072 | All engines passed; ~1–2.9 s in first run |
| `wss://relay.ru.ac.th` | 0.55–1.06 s | nostr-rs-relay; payment_required false; restricted_writes false | All engines passed |
| `wss://relay.carlismo.mx` | 0.81–1.52 s | nostr-rs-relay; payment_required false; restricted_writes false | All engines passed |
| `wss://nostr.hifish.org` | 0.84–1.84 s | strfry; max_message_length 524288 | All engines passed |
| `wss://relay.grunq.com` | 0.74–1.03 s | nostr-rs-relay; payment_required false; restricted_writes false | All engines passed |
| `wss://relay.notoshi.win` | 0.51–1.50 s | rnostr; max_message_length 524288 | One Firefox NIP-11 HTTPS timeout in the first run; WS probe passed all engines |

Transient failures observed: in the first probe run, Firefox timed out once connecting to `nostr.data.haus` (7 s limit) and once fetching `relay.notoshi.win` NIP-11 metadata; `nostr.middling.mydns.jp` NIP-11 timed out once for Chromium in the second run. Every WebSocket connect/EOSE/publish/fetch/decrypt in the clean run succeeded. This variance is normal for public relays and supports keeping per-relay status/errors, pending outbox queues, and retry/backoff in the sync UI rather than assuming all relays respond on every sync.

Some relays close idle WebSockets noisily (close code 1006) or report errors during client-initiated close; the app's sync engine closes subscriptions after each fetch and handles per-relay errors without losing data. NIP-11 metadata is treated as best-effort, never as a gate for connecting or syncing.

## Decisions confirmed by M0

- **Relay defaults stand:** all 10 defaults accept browser-origin connections from Chromium, Firefox, and WebKit and allow a kind-1059 publish/fetch cycle. No relay-set change and no backend proxy are needed.
- **Dependencies stand:** pinned `nostr-tools` 2.27.0 with `@noble/*` 2.4.0 / `@scure/base` 2.4.0 generated valid, decryptable NIP-59/NIP-44 wraps in all three browser engines and also runs in Node for tests/probes.
- **Bundle size is within budget:** production build is 14 static files / ~1.34 MiB total; JavaScript is ~702 KiB raw (~233 KiB gzip): app ~400 KiB raw/129.7 KiB gzip, Worker ~131 KiB/41.2 KiB, lazy `jsQR` decoder ~127 KiB/45.1 KiB, lazy `qrcode` generator ~22.8 KiB/8.4 KiB, Workbox pieces ~21 KiB. The live-styled Markdown editor adds no third-party editor dependency (it uses `contenteditable` with imperative DOM nodes). `npm run check:dist` enforces budgets (single chunk ≤ 500 KiB raw; JS total ≤ 1100 KiB raw / ≤ 320 KiB gzip; dist ≤ 3 MiB).
- **QR fallback:** use `BarcodeDetector` when available; otherwise lazy-load self-hosted `jsqr` 1.4.0; the paste field is always available. QR generation uses lazy-loaded `qrcode`.
- **Passphrase KDF:** PBKDF2-SHA-256 with 600,000 iterations (WebCrypto, no WASM) + AES-GCM-256, matching the spec fallback; Argon2id WASM is not included in v1.
- **PWA/storage in WebKit:** Playwright WebKit passed IndexedDB persistence, Service Worker precache/offline reload/offline editing, and the Service Worker update prompt (with local data preserved). Real iOS/iPadOS standalone-PWA camera access, install UX, and storage-quota behavior still need a real-device check before public release.
- **CSP:** the production static build ships a strict CSP meta with no inline code, no `eval`, no third-party origins, and `connect-src 'self' wss:` (no `ws:`), audited by `npm run check:dist` and Playwright security tests. Recommended response headers (including `frame-ancestors 'none'`) are documented in [README.md](README.md#deployment-headers-and-caching).

## Browser/engine observations

- No engine-specific relay-origin rejection was observed.
- WebSocket errors reported during client-initiated close (not during protocol operations) appeared only as close-time noise in some WebKit runs; fetch/publish/OK/roundtrip results were unaffected. The probe ignores close-time errors once it has initiated closing.
- Onboarding/secret reveal had a UI race in slower engines while the temporary recovery step existed; provisioning was later simplified and the onboarding screen was removed entirely. The app now auto-generates a key on first load when none exists, seeds a sample Markdown note, and offers Sign in with the QR scanner/paste in the sidebar; key reveal/copy remains in Settings → Identity. The PWA update banner was also changed to a fixed overlay and gated to pages already controlled by an older worker, avoiding layout shift on first install.
- Live-styled Markdown source editing uses `contenteditable` with one `<div class="md-src-line">` per source line, imperative DOM rendering, and explicit Enter/paste handling; native Enter produced extra empty line blocks in Firefox and cloned placeholder `<br>` nodes in Chromium/WebKit, so newlines are inserted at the selection and re-rendered deterministically. Playwright probes and E2E verify raw source round-trips and heading/bold/italic/inline-code styling in Chromium, Firefox, and WebKit.
