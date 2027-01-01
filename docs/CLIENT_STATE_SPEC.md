# Markdown City Device Roster Record Specification (wire id "mc3")

Status: normative for the Android (Kotlin) and macOS/iOS (Swift) implementations.

This document defines the encrypted per-device **Device Roster Record** carried inside the existing
NIP-59 gift-wrap sync path, the local roster/merge rules, build/capability metadata, the
readiness/caught-up/gate calculation, and the Note Summary Sidecar publication gate that consumes it.
(Terminology and legacy wire-id mapping: `docs/AGENT_TOOLING_SPEC.md` §2.1.)

## 1. Carrier and inner rumor

- The record travels through the existing encrypted sync path: outer kind `1059` gift wrap
  unchanged (p = identity pubkey, randomized outer timestamp, seal kind `13` signed by the
  identity key, NIP-44 v2, same relay fetch filter `[1059, #p=identity_pub]`). No new outer kind
  and no visible tag are added. Device/build/capability metadata is never plaintext on relays.
- Inner rumor: kind `30078`, `pubkey` = identity pubkey, tags exactly
  `[["d","client:<device-id>"],["v","mc3"]]` (no extra tags), `created_at` =
  `floor(updated_at / 1000)`, `content` = canonical compact UTF-8 JSON (§2), and `id` =
  SHA-256 of the NIP-01 rumor serialization. The rumor is unsigned like all rumors.
- The rumor is wrapped through the same seal/wrap construction as Note Operations and Note Summary Sidecars (wire ids `mc1`/`mc2`); wrap/open/ingest
  behavior is otherwise identical. One wrap is published per published record.

## 2. Canonical JSON payload

Fixed field order, no whitespace, no extra/unknown fields:

    {"v":1,"device":"<device-id>","platform":"android|macos|ios","build":{"version_name":"...","version_code":0,"git_commit":"<40 hex or unknown>","build_type":"release|debug"},"capabilities":["client-state-1","mc1","mc2"],"seq":1,"updated_at":1766700000000,"last_synced_at":1766700001000,"frontier":{"ops":{"<author-device-id>":{"count":1,"latest_key":[1766700001000,0,"<device-id>","<op-id>"]}}}}

| field | type | rules |
|---|---|---|
| `v` | integer | exactly `1` |
| `device` | string | stable installation device id (same id used in operations and sidecars), 1..64 chars |
| `platform` | string | one of `android`, `macos`, `ios` |
| `build.version_name` | string | non-empty |
| `build.version_code` | integer | >= 0 |
| `build.git_commit` | string | exactly 40 lowercase hex chars or `"unknown"` (regex `^([0-9a-f]{40}|unknown)$`) |
| `build.build_type` | string | `release` or `debug` |
| `capabilities` | array of strings | sorted, unique; each token matches `^[a-z0-9][a-z0-9._-]{0,63}$` |
| `seq` | integer | >= 1, monotonically increasing per device on every publish |
| `updated_at` | integer | ms epoch when the record was written (> 0) |
| `last_synced_at` | integer | ms epoch when the successful sync that produced the record completed (> 0) |
| `frontier.ops` | object | map keyed by author device id (valid device id). Each value: `{"count": <int >= 0>, "latest_key": [ts, rank, device, op_id]}` |
| `frontier.ops[author].latest_key` | array | exactly 4 elements: `ts` (>0 ms), `rank` (0 or 1), `device` (valid device id), `op_id` (matches `^[0-9a-f]{16,64}$`). This is the existing operation order key (SYNC_SPEC §5). |

Validation is strict. Strings use standard JSON escaping; canonical serialization escapes `"`,
`\`, `\b`, `\f`, `\n`, `\r`, `\t`, and other control characters as `\u00xx`, leaving
all other Unicode as UTF-8. Frontend maps `frontier.ops` are emitted with author keys sorted by
UTF-8 bytes.

Invalid records are rejected individually without affecting notes or other sync state. A record
with the known Device Roster Record v-tag (`mc3`) but invalid payload/tags is `.invalid` and its wrap is marked
processed (like other known-schema invalid wraps). A decrypted, authenticated rumor with a
missing/unknown v-tag is `.unsupported`: it is not marked processed, reports no error, leaves
notes/roster untouched, and is retried on the next sync.

## 3. Local store and merge

- Dedicated table `client_states` keyed by `device_id` (not in notes/ops/note_meta). SQLite
  schema version is `3`.
- Dedupe by rumor id (unique). Merge rules for an incoming valid record for an existing device:
  highest `seq` wins; tie-break by highest `updated_at`; then lexicographic UTF-8 byte comparison
  of `device`; then lexicographic UTF-8 byte comparison of rumor id. Older records are ignored
  (their wrap is still marked processed and the ingest outcome is duplicate).
- Ingesting a valid record (new or replacing an older one) updates only `client_states` and
  marks the wrap processed; it never inserts into `ops`, `notes`, or `note_meta`.

## 4. Build metadata and capabilities

- Every client embeds build metadata at build time: `version_name`, `version_code`, full 40-char
  `git_commit` (fallback `"unknown"` when unavailable), `build_type` (`release`/`debug`), and
  `platform`.
  - Android: `BuildConfig` fields from `android/app/build.gradle.kts`; `gitCommitHash()` reads
    the Gradle property `gitCommit` or `MC_GIT_COMMIT` env (must be 40-hex), else runs
    `git rev-parse HEAD`, else `"unknown"`.
  - Swift: `CSecp256k1` C macros `MC_GIT_COMMIT`, `MC_BUILD_VERSION_NAME`,
    `MC_BUILD_VERSION_CODE` defined by `macos/Package.swift` from `MC_GIT_COMMIT`/`GIT_COMMIT`
    env or `git rev-parse HEAD` at manifest evaluation, else `"unknown"`; `platform` is
    `ios` on iOS and `macos` otherwise; `build_type` is `debug` in DEBUG builds and `release`
    otherwise.
- Build scripts (`scripts/build-android-apk.sh`, `scripts/build-macos-app.sh`,
  `scripts/build-ios-app.sh`) and CI pass `git rev-parse HEAD` via `MC_GIT_COMMIT` /
  `-PgitCommit`. Local builds without git still succeed with `"unknown"`.
- `git_commit` and version fields are informational only; readiness never compares semver or git
  hashes.
- Baseline capabilities: every client supporting this record advertises `client-state-1` and
  `mc1` (Note Operation support). A client supporting Note Summary Sidecars also advertises
  `mc2`. This implementation advertises `["client-state-1","mc1","mc2"]`.
- Feature requirements registry: feature `mc2` (Note Summary Sidecar) requires capability `mc2`.
  Unknown feature ids fail closed.

## 5. Publishing rule

- Publish the device's own Device Roster Record (wire v-tag `mc3`) only after a successful sync, defined as at least one relay
  completing the fetch phase (`fetchOk`). Never publish after a failed sync (no relay fetch
  success).
- Publish when any of:
  1. first publish for this device (no stored own record yet after upgrade);
  2. build metadata changed (`version_name`, `version_code`, `git_commit`, `build_type`);
  3. capabilities changed;
  4. own frontier advanced: a new author entry appears or an author's count or latest_key exceeds
     the previous own record's frontier (frontier includes all applied operations at that moment,
     including self-authored ops; Note Summary Sidecars are excluded because they are not in `ops`);
  5. more than 24 hours (`86_400_000` ms) since the last published record's `updated_at`
     (heartbeat).
- Every publish increments `seq` (at least stored seq+1 and last record seq+1) and persists it
  locally (`client_state_seq`). `updated_at` and `last_synced_at` are the current time of the
  successful sync. The new record is stored locally and its wrap is published to write relays
  during that same sync; if all write relay publishes fail, the wrap stays pending in the outbox
  and is retried next sync. Publishing counts toward `summary.published`.
- A synced device's own record is also stored/merged locally like any other record (with the
  wrap marked processed).

## 6. Forward compatibility and repair

- Unknown/missing v-tags are deferred (`.unsupported`, not inserted into `processed_events`), so
  future record versions can be ingested after upgrade.
- Because older already-shipped builds marked unknown wraps processed, every client runs a
  one-time idempotent repair migration on first launch of this build: setting
  `client_state_rescan_v1` unset -> clear `processed_events` once and set the flag (alongside
  the existing `mc2_rescan_v1` flag). The next sync re-fetches and ingests previously skipped
  Device Roster Record wraps. Note Operation / Note Summary Sidecar ingestion remains idempotent
  (no duplicates, no resurrected notes).
- The manual "Rescan relay history" action clears `processed_events` and sets both flags.

## 7. Roster, readiness, caught-up and gate

- Known devices = devices with a valid latest Device Roster Record, plus every device id seen as an author
  in applied operations (recordless known device), plus the current device itself.
- Missing or legacy records are not ready (fail closed). A stale device has
  `now - last_synced_at > 30 days` (`2_592_000_000` ms): it still blocks and is flagged stale.
  The user may explicitly "Forget device" (local exclusion persisted in `forgotten_devices`; the
  current device cannot be forgotten; the saved record and notes are not deleted).
- Frontier: per-author map of applied op count and latest applied op key
  `(ts, rank, device, op_id)`. Account frontier = component-wise max across local state and
  every known non-forgotten device record (max count independently from max latest_key). Device
  D is caught up iff for every author in the account frontier, D's count >= account count and
  D's latest_key >= account latest_key. For the current device, its frontier is the local
  applied-op frontier; for other devices it is the frontier stored in their record.
- Device is ready for feature F iff: valid latest record exists; it is not forgotten; its
  capabilities contain every required token for F; and the record was produced by a successful
  sync running that capability set (guaranteed by §5). Recordless devices are known but not
  ready.
- Gate rule: feature F may be enabled/published only when the evaluation uses a fresh successful
  sync (latest sync summary has at least one relay `fetchOk`) and every known non-forgotten
  device is ready for F and caught up. Otherwise fail closed and list blockers; no implicit
  readiness or silent override.
- Blocker details include device id/label (first 8 chars), platform, build version
  (`versionName(versionCode)` + 7-char short git hash, or `unknown`), last synced time,
  capabilities, and one or more exact reason strings: `"missing record"`, `"old capability"`,
  `"not caught up"`, `"stale"`. Forgotten devices are excluded from blockers and account
  frontier calculation; roster still lists them as forgotten.
- Note Summary Sidecar first consumer (`share_meta`): default off and persisted. Settings shows the
  gate state and device roster. Enabling is blocked with blocker details until the gate passes.
  `publishSidecar` re-checks the gate immediately before generating a sidecar and refuses with a
  clear error if blocked (for example a stale/old device record appeared). The sync phase-1
  publish path re-checks the gate and skips pending Note Summary Sidecar wraps whenever sharing is
  off or the gate is blocked; never publish Note Summary Sidecars while blocked.

## 8. Shared core API and UI

- Core API on both platforms: ingest/merge client state, build own record, compute local
  frontier, compute roster/readiness/caught-up, evaluate gate for a feature id, forget/unforget
  device, list forgotten devices, query feature requirements. Feature requirements registry
  defines the Note Summary Sidecar feature (`mc2 -> ["mc2"]`).
- "Devices" roster UI on Android standard and e-ink and on macOS/iOS (Settings; macOS/iOS and
  Android standard/e-ink UIs) shows each device's short id/label, platform, app version + short
  git hash, capabilities, last synced time, stale/caught-up/blocked indicators, Note Summary Sidecar gate status,
  blockers, and a confirmed Forget action. Existing navigation, unsaved-changes guard, e-ink
  static dialog patterns, and update prompt behavior are preserved.
- Test tags / accessibility ids used by UI tests:
  `devices-roster`, `mc2-gate-status`, `device-row-<deviceId>`,
  `device-forget-<deviceId>`, `mc2-gate-blocker-<deviceId>`,
  `device-forget-confirm`, `device-forget-cancel` (e-ink: `eink-device-forget-confirm`,
  `eink-device-forget-cancel`), plus existing `meta-sharing-toggle`.

## 9. Conformance vectors

- `shared/vectors/client_state_vectors.json` is consumed unmodified by both Kotlin and Swift
  tests.
  - `canonical`: valid compact JSON strings; parse then canonical serialize must equal the input
    exactly and reparse to the same value.
  - `invalid`: invalid payloads that must be rejected (unknown/extra/missing fields, bad types,
    bad version/platform/build values, bad git commit, bad capability tokens/order/duplicates,
    bad seq/timestamps, bad frontier/count/latest_key, malformed JSON).
  - `merge_order`: pairs of `{state, rumor_id}` with expected winner A/B covering seq,
    updated_at, device-byte, and rumor-id tie-breaks.
- Deterministic Device Roster Record wrap creation uses the same seal/wrap construction as Note Operations (wire id `mc1`); test suites also
  cover build metadata, publication cadence (success/failure/frontier/build change/heartbeat),
  readiness/stale/forgotten/missing-record/frontier edge cases, gate blocking/revalidation,
  forget behavior, unknown-version deferral, and repair migration.

## 10. Privacy

The outer event remains identical to other wraps: kind 1059, ephemeral pubkey, randomized
timestamp, single `p` tag = identity pubkey, NIP-44 v2 ciphertext. Platform, app version, full
git commit, build type, device id, capability set, sequence, sync timestamps, and per-author
frontiers exist only inside the encrypted rumor payload; only ciphertext length/count/timing are
observable to relays.
