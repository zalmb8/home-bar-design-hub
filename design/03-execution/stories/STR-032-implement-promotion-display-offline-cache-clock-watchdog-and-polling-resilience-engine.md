---
id: STR-032
type: str
title: "Implement Promotion Display Offline Cache, Clock Watchdog, and Polling Resilience Engine"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-24
repos: [home-bar-app]
links:
  parent: [EPC-006]
  implements: [CMP-004, CTR-006, DOM-006]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-006]
  informed_by: [RFC-001]
---

# STR-032: Implement Promotion Display Offline Cache, Clock Watchdog, and Polling Resilience Engine

## Goal

Implement the browser-side Promotion Mode Display Client persistence, dual-clock QR/offline watchdog, and conditional check-in state machine (`src/modules/promotion/client/offline-store.ts` and `src/modules/promotion/client/polling.ts`) enforcing `IndexedDB` + bounded Cache API storage, drift-immune `60-second`-buffered Rolling QR expiry, strict `12-hour` offline cache wiping across cold reloads, bounded `15s → 30s → 60s → 120s` polling backoff, and exact `401 DISPLAY_SESSION_*` / `403 PROMOTION_DISPLAY_REQUIRED` wipe vs. `403 FORBIDDEN_SCOPE` non-wipe separation.

## Scope

**In Scope:**

- `home-bar-app:public/promotion-sw.js`: a minimal zero-data offline app-shell Service Worker so `/promotion` can cold reload with no network (`DOM-006` State Machine 2, `ADR-004` §4.4).
- `home-bar-app:src/modules/promotion/client/offline-store.ts`:
  - `IndexedDB` (`homebar_promo_cache`) persistence of `{ etag, cachedDeck, lastCheckInClientEpochMs, qrTokenRemainingAtCheckInMs }` with zero credential storage and zero persistence of `performance.now()`.
  - Cache API (`homebar-promo-media-v1`) media sync, `200 OK` diff pruning, and separate entry ceilings (`<= 100` Hero Photo `display` entries and `<= 100` eligible High-Rater `avatar` entries).
  - Dual-clock elapsed & expiry evaluator combining strictly in-memory `performance.now()` (within-document drift immunity) with persisted same-clock `lastCheckInClientEpochMs = Date.now()` across cold reloads (treating backward clock jumps `Date.now() < lastCheckInClientEpochMs` conservatively as QR-expired).
  - Atomic full `wipeDisplayCache(revokeObjectUrls?)` clearing `IndexedDB`, deleting `homebar-promo-media-v1`, revoking active `ObjectURL`s, and clearing in-memory state.
- `home-bar-app:src/modules/promotion/client/polling.ts`:
  - Full `DOM-006` State Machine 2 controller (`Unpaired`, `ActiveOnline`, `DegradedOfflineQrValid`, `DegradedOfflineQrExpired`, `OfflineCutoffWiped`).
  - Chained `setTimeout` conditional check-in loop (`30s ± 3s` steady state, `10s` `AbortController` timeout, `If-None-Match`) and bounded backoff (`15s → 30s → 60s → 120s`, `±15%` jitter, honoring `Retry-After` if larger).
  - Chained `5-second` local watchdog enforcing the `60-second` QR expiry safety buffer and `12-hour` (`43,200,000 ms`) offline cache wipe.
  - Exact error-code branching: `401 DISPLAY_SESSION_*` and `403 PROMOTION_DISPLAY_REQUIRED` → halt, wipe, `Unpaired`; `403 FORBIDDEN_SCOPE` → log diagnostic warning only, **never wipe** (`REV-002 [D5]`).
  - Injectable clock, RNG, `fetch`, `IndexedDB`, and Cache API adapters for deterministic Vitest unit testing.

**Out of Scope:**

- React UI rendering, recycled 2-slot DOM container, `img.decode()` preloading, Pairing Code UI, and slide rotation timers (owned by `STR-033`, which consumes `offline-store.ts` and `polling.ts`).
- Server-side `GET /api/v1/promotion/deck` route handler (owned by `STR-031`).
- Co-Host settings/preview UI (owned by `STR-034`).

## Story Dependencies

`STR-001` (build and test runners). The `PromotionDeckPayload` wire type is declared in `offline-store.ts` from `CTR-006`, so no server module is imported; `STR-033` consumes this story.

## Target Files / Modules

- `home-bar-app:src/modules/promotion/client/offline-store.ts` — `IndexedDB` (`homebar_promo_cache`), Cache API (`homebar-promo-media-v1`) diff/pruning with separate `<= 100` Hero Photo and `<= 100` avatar ceilings, dual-clock evaluator, and `wipeDisplayCache()`.
- `home-bar-app:src/modules/promotion/client/polling.ts` — `DisplayClientRuntimeState` state machine, chained `setTimeout` `30s ± 3s` check-in loop with `10s` timeout and `15s → 30s → 60s → 120s` backoff, `5s` watchdog, and `401`/`403` wipe vs. non-wipe policy.

- `home-bar-app:public/promotion-sw.js` — Offline app-shell Service Worker (registered by `STR-033`).

## Implementation Details

0. **Offline App Shell (`public/promotion-sw.js`):**
   - One cache, `homebar-promo-shell-v1`, holding only the `/promotion` HTML document and same-origin `/_next/static/*` assets. It never reads, writes, or deletes `homebar-promo-media-v1`, and never handles or caches `/api/*` (no `respondWith` for those requests). No Cocktail, photo, review, token, or QR data can enter it.
   - `install` calls `skipWaiting()`; `activate` calls `clients.claim()` and deletes only older `homebar-promo-shell-*` caches.
   - A `{ type: "CACHE_SHELL", assetUrls }` message makes the worker fetch `/promotion` (same-origin credentials) and the listed `/_next/static/*` URLs, store `200` responses, and drop static entries not listed. The client sends it only after a successful `200` check-in, so the stored HTML is always the paired variant (`initialPaired = true`), never a pairing screen.
   - Fetch handling: navigation to `/promotion` is network-first and falls back to the cached document on network failure or `5xx`; `/_next/static/*` is cache-first. Online navigations never overwrite the cached document.
   - A wipe leaves this cache alone (it holds no household data): an offline reload after a wipe finds no persisted record and shows the zero-data reconnecting screen.

1. **Storage Schema & Credential Isolation (`src/modules/promotion/client/offline-store.ts`, `ADR-004` §4.4, `DOM-006` §4):**
   - **Hard Privacy/Security Rule:** Never read, mirror, or persist `hb_display` (strictly `HttpOnly` cookie), `hb_identity`, `hb_guest_pass`, or any auth header in `IndexedDB`, `localStorage`, `sessionStorage`, or Cache API (`NFR-001`).
   - **`IndexedDB` database `homebar_promo_cache` (version `1`, object store `"runtime"`, singleton key `"state"`):**
     ```ts
     export interface PersistedPromoCacheRecord {
       etag: string | null;
       cachedDeck: PromotionDeckPayload | null;
       lastCheckInClientEpochMs: number | null;
       qrTokenRemainingAtCheckInMs: number | null;
     }
     ```
     - **`lastSuccessfulCheckInMonotonicMs` (`performance.now()`) is strictly in-memory ONLY** — NEVER written to `IndexedDB` (`REV-008 [G1]`, `DOM-006` §4).
   - **Cache API `homebar-promo-media-v1` (Separate Hero Photo & Avatar Ceilings per `CMP-004`):**
     - Define constants:
       - `PROMO_MEDIA_CACHE_NAME = "homebar-promo-media-v1"`
       - `MAX_CACHED_HERO_PHOTOS = 100` *(~60 MB ceiling at `<= 600 KB` each)*
       - `MAX_CACHED_AVATARS = 100` *(~2.5 MB ceiling at `<= 25 KB` each)*
     - `syncMediaCacheForDeck(deck, opts)`:
       1. Extract ordered unique Hero Photo URLs (`slide.heroPhoto.displayUrl` matching `/api/v1/media/cocktails/`) capped at first `100` entries, and ordered unique non-null reviewer avatar URLs (`comment.authorAvatarUrl` matching `/api/v1/media/avatars/`) capped at first `100` entries.
       2. Open `caches.open(PROMO_MEDIA_CACHE_NAME)`, iterate existing `cache.keys()`, and `cache.delete(req)` for every cached URL not present in `allowedHeroUrls ∪ allowedAvatarUrls` (also enforcing separate `<= 100` Hero Photo and `<= 100` avatar counts strictly).
       3. Expose `getCachedMediaBlob(url, opts)` checking `homebar-promo-media-v1` first; on cache miss, fetch with `{ credentials: "same-origin", signal }`:
          - If `200 OK` and `Content-Type` starts with `image/webp`: store a cloned response in `homebar-promo-media-v1` (respecting the `100`-entry ceiling for that asset class) and return `res.blob()`.
          - If `401` with `DISPLAY_SESSION_*`: invoke the `onAuthWipeRequired(code)` callback so the polling controller immediately wipes and enters `Unpaired`.
          - If `403` with `FORBIDDEN_SCOPE`: log a non-blocking diagnostic warning and return `null` (**NEVER wipe cache or unpair** per `REV-002 [D5]`).
          - On transient error/`5xx`/network failure: return `null` without throwing unhandled rejections.
   - **`wipeDisplayCache(revokeObjectUrls?: () => void): Promise<void>`:**
     - Synchronously invokes `revokeObjectUrls?.()` first to free all live `ObjectURL` handles.
     - Clears `"runtime"` store in `homebar_promo_cache` (and tolerates `IndexedDB` unavailable/quota errors safely).
     - Calls `await caches.delete(PROMO_MEDIA_CACHE_NAME)` (tolerating unavailable Cache API safely).
2. **Dual-Clock QR Expiry & 12-Hour Offline Cutoff Math (`DOM-006` Invariant 8, `REV-008 [G1]`):**
   - Exact constants:
     - `QR_SAFETY_BUFFER_MS = 60_000` (`60 seconds`)
     - `OFFLINE_CUTOFF_MS = 43_200_000` (`12 hours`)
     - `WATCHDOG_INTERVAL_MS = 5_000` (`5 seconds`)
   - Maintain in-memory clock anchor state:
     - `lastSuccessfulCheckInMonotonicMs: number | null` *(strictly in-memory)*
     - `coldReloadBaseElapsedMs: number` *(0 during an online session; initialized to `offlineElapsedMs` on offline cold reload)*
     - `backwardClockJumpDetected: boolean` *(reset to `false` only by the next `200` check-in)*
   - **On `200 OK` Check-In:**
     - Compute `qrTokenRemainingAtCheckInMs = Math.max(0, Date.parse(deck.qrTokenExpiresAt) - Date.parse(deck.serverTime))` (server-side delta, immune to client-vs-server clock offset per `ADR-004` §4.1).
     - Set `lastSuccessfulCheckInMonotonicMs = clock.nowMonotonicMs()`, `coldReloadBaseElapsedMs = 0`, `backwardClockJumpDetected = false`.
     - Persist `{ etag, cachedDeck: deck, lastCheckInClientEpochMs: clock.nowEpochMs(), qrTokenRemainingAtCheckInMs }` to `IndexedDB`.
   - **On `304 Not Modified` Check-In:**
     - Because `304` confirms the same `1350s` QR bucket (`qrTokenExpiresAt` has not advanced), compute elapsed time since the previous check-in anchor (`elapsedSincePrevMs = coldReloadBaseElapsedMs + (clock.nowMonotonicMs() - lastSuccessfulCheckInMonotonicMs)`) and decrement `qrTokenRemainingAtCheckInMs = Math.max(0, prevQrTokenRemainingAtCheckInMs - elapsedSincePrevMs)` (preventing `304` responses from artificially extending a cached QR token's expiry!).
     - Reset the **12-hour offline timer**: `lastSuccessfulCheckInMonotonicMs = clock.nowMonotonicMs()`, `coldReloadBaseElapsedMs = 0`, `backwardClockJumpDetected = false`.
     - Persist updated `{ etag, cachedDeck, lastCheckInClientEpochMs: clock.nowEpochMs(), qrTokenRemainingAtCheckInMs }` to `IndexedDB`.
   - **On Cold Boot (`evaluateColdBootCache(persisted, clock)` — Executed BEFORE Rendering Any Slide):**
     - If `!persisted || !persisted.cachedDeck || persisted.lastCheckInClientEpochMs === null`: return `{ bootStatus: "NoCache" }` (await immediate check-in).
     - Compute `offlineElapsedMs = clock.nowEpochMs() - persisted.lastCheckInClientEpochMs`.
     - If `offlineElapsedMs >= OFFLINE_CUTOFF_MS` (`>= 43,200,000 ms`): return `{ bootStatus: "OfflineCutoffWiped", requiresWipe: true }` — controller MUST execute `await wipeDisplayCache()` **before** rendering any slide (`NFR-003`).
     - If `offlineElapsedMs < 0` (backward wall-clock jump `Date.now() < lastCheckInClientEpochMs`): set `backwardClockJumpDetected = true`, `coldReloadBaseElapsedMs = 0`, `lastSuccessfulCheckInMonotonicMs = clock.nowMonotonicMs()`, and enter `DegradedOfflineQrExpired` (conservative guard: `0` expired QR codes shown until the next `200` check-in). While the flag is set, every poll **omits `If-None-Match`**, forcing `200 OK` with fresh `serverTime` and `qrTokenExpiresAt`; a `304` could not account for the time spent powered off.
     - Else (`0 <= offlineElapsedMs < OFFLINE_CUTOFF_MS`): set `coldReloadBaseElapsedMs = offlineElapsedMs`, `lastSuccessfulCheckInMonotonicMs = clock.nowMonotonicMs()`, `backwardClockJumpDetected = false`. If `persisted.qrTokenRemainingAtCheckInMs === null || persisted.qrTokenRemainingAtCheckInMs - offlineElapsedMs <= QR_SAFETY_BUFFER_MS`, enter `DegradedOfflineQrExpired`; else enter `DegradedOfflineQrValid`.
   - **Within-Session Evaluation (`evaluateClockWatchdog()` — Run on Every `5s` Watchdog Tick, Failed Poll, and Slide Transition):**
     - `totalElapsedSinceCheckInMs = coldReloadBaseElapsedMs + (clock.nowMonotonicMs() - lastSuccessfulCheckInMonotonicMs)`.
     - If `totalElapsedSinceCheckInMs >= OFFLINE_CUTOFF_MS`: trigger immediate `wipeDisplayCache()` and transition to `OfflineCutoffWiped`.
     - Else compute `qrRemainingMs = (qrTokenRemainingAtCheckInMs ?? 0) - totalElapsedSinceCheckInMs`. If `backwardClockJumpDetected || qrRemainingMs <= QR_SAFETY_BUFFER_MS`: transition to `DegradedOfflineQrExpired` (immediately hiding live QR codes).
3. **Chained Polling Loop, Bounded Backoff & Error State Machine (`src/modules/promotion/client/polling.ts`):**
   - **Timers:** Strictly chained `setTimeout` for both polling (`pollTimer`) and the `5s` local watchdog (`watchdogTimer`) — NEVER overlapping `setInterval`. Every deck `fetch()` sets `cache: "no-store"` and `credentials: "same-origin"`, so the browser HTTP cache can never replay an old `serverTime`. Each `fetch` uses a fresh `AbortController` aborted after `10_000 ms` (`POLL_TIMEOUT_MS`). Exposes `start()`, `stop()` / `destroy()`, `evaluateNow()`, and `handleExternalStatusCode(status, errorCode)` for media fetch callbacks.
   - **Steady-State Interval:** `30_000 + Math.round((random() * 2 - 1) * 3_000)` (`30s ± 3s` → `[27_000, 33_000]` ms).
   - **Transient Failure Backoff Sequence:** `BACKOFF_STEPS_MS = [15_000, 30_000, 60_000, 120_000]`.
     - Step index increments by `1` on each consecutive transient failure (clamped at index `3` → `120s`).
     - Apply `±15%` jitter: `Math.round(baseMs * (0.85 + random() * 0.30))`.
     - If response is `429` or `503` and supplies a numeric `Retry-After` header (or `error.details.retryAfterSeconds`), delay = `Math.max(jitteredMs, retryAfterSeconds * 1000)` (`ADR-004` §4.2).
     - Resets backoff step to `0` immediately on the next `200 OK` or `304 Not Modified`.
   - **Exact HTTP Status & `error.code` Transitions (`DOM-006` State Machine 2, `REV-002 [D5]`):**
     - **`200 OK`:** Parse deck JSON, extract `ETag` (falling back to `"${deck.deckVersion}"`), update dual-clock anchors and `IndexedDB`, run non-blocking `syncMediaCacheForDeck(deck)`, set `runtimeStatus = "ActiveOnline"`, emit `onDeckUpdated(deck)`, schedule next `30s ± 3s` poll.
     - **`304 Not Modified`:** Decrement `qrTokenRemainingAtCheckInMs` by elapsed time since previous anchor, reset 12-hour offline anchor & `IndexedDB`, evaluate QR remaining vs. `60s` buffer (normally `>= 22.5m` because server rolls `1350s` buckets), set `runtimeStatus = "ActiveOnline"`, schedule next `30s ± 3s` poll.
     - **`401` (`DISPLAY_SESSION_REVOKED`, `DISPLAY_SESSION_EXPIRED`, `DISPLAY_SESSION_INVALID`) OR `403` (`PROMOTION_DISPLAY_REQUIRED`):**
       - Immediately cancel `pollTimer` and `watchdogTimer`, abort any in-flight request, run `await wipeDisplayCache()`, transition `runtimeStatus = "Unpaired"`, and emit `onUnpaired(errorCode)`. Zero Cocktail data remains in memory, `IndexedDB`, or Cache API.
     - **`403` (`FORBIDDEN_SCOPE`):**
       - Log structured diagnostic warning (`console.warn("[promotion] Non-fatal 403 FORBIDDEN_SCOPE; preserving display cache")`), **DO NOT wipe** `IndexedDB`, Cache API, `ObjectURL`s, or `cachedDeck`, and **DO NOT transition to `Unpaired`**; keep current `runtimeStatus` and schedule next poll normally.
     - **Network error / `10s` `AbortError` timeout / `429 RATE_LIMITED` / `5xx` (`500`, `502`, `503`, `504`):**
       - Zero blocking modals. Run `evaluateClockWatchdog()`: if `>= 12h` elapsed → `OfflineCutoffWiped` (wipe cache, clear `etag`, continue polling at `120s` backoff without `If-None-Match` so connectivity recovery fetches `200 OK`); else if QR remaining `<= 60s` or backward clock jump → `DegradedOfflineQrExpired`; else → `DegradedOfflineQrValid`. Schedule next backoff poll.

## Acceptance Criteria

- [ ] With the browser context fully offline, a reload of `/promotion` loads from `homebar-promo-shell-v1` and runs the cold-boot guard; that cache contains only `/promotion` and `/_next/static/*`.
- [ ] The first poll after a backward clock jump sends no `If-None-Match`, and every deck request uses `cache: "no-store"`.
- [ ] `offline-store.ts` persists strictly `{ etag, cachedDeck, lastCheckInClientEpochMs, qrTokenRemainingAtCheckInMs }` in `IndexedDB` (`homebar_promo_cache`), NEVER stores `hb_display` or `performance.now()`, and prunes `homebar-promo-media-v1` on `200 OK` diffs while enforcing separate `<= 100` Hero Photo and `<= 100` avatar ceilings.
- [ ] Within an active document session, QR expiry tracks elapsed time strictly via in-memory `performance.now()` (unaffected by wall-clock shifts) and transitions to `DegradedOfflineQrExpired` once remaining TTL reaches `<= 60,000 ms` (`0` expired QR codes shown); `304 Not Modified` responses reset the 12-hour offline clock while accurately decrementing `qrTokenRemainingAtCheckInMs`.
- [ ] Across a cold reload while offline, `evaluateColdBootCache` computes `offlineElapsedMs = Date.now() - lastCheckInClientEpochMs`: wipes cache **before** rendering any slide when `>= 43,200,000 ms` (`12h`), conservatively treats `Date.now() < lastCheckInClientEpochMs` (backward clock jump) as `DegradedOfflineQrExpired`, and otherwise resumes `DegradedOfflineQrValid` / `DegradedOfflineQrExpired` anchored to in-memory `performance.now()`.
- [ ] Polling runs via chained `setTimeout` at `30s ± 3s` (`10s` `AbortController` timeout), backs off `15s → 30s → 60s → 120s` (`±15%` jitter, honoring larger `Retry-After`) on transient failures, and resets to `30s ± 3s` on next `200`/`304`.
- [ ] `401 DISPLAY_SESSION_REVOKED`, `401 DISPLAY_SESSION_EXPIRED`, `401 DISPLAY_SESSION_INVALID`, and `403 PROMOTION_DISPLAY_REQUIRED` immediately halt polling, wipe `IndexedDB` + Cache API + memory + `ObjectURL`s, and transition to `Unpaired`; `403 FORBIDDEN_SCOPE` logs a warning and NEVER wipes cached slides or unpairs (`REV-002 [D5]`).
- [ ] `5-second` watchdog transitions cleanly to `DegradedOfflineQrExpired` at `<= 60s` remaining and to `OfflineCutoffWiped` (full cache wipe) at `>= 12 hours` offline, while continuing `120s` polling (without `If-None-Match`) to resume on `200 OK`.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Smart-TV wall clock drifts `+40 minutes` behind or ahead of server UTC | `qrTokenRemainingAtCheckInMs` uses server-only `qrTokenExpiresAt - serverTime`, and within-session elapsed time uses monotonic `performance.now()`; QR expires accurately at `60s` safety buffer. |
| TV reboots offline with RTC reset backward (`Date.now() < lastCheckInClientEpochMs`) | Conservative guard immediately enters `DegradedOfflineQrExpired` (`0` expired QRs shown) until connectivity returns. |
| TV reboots offline `12h + 1s` after last check-in | Cold-boot guard executes `wipeDisplayCache()` BEFORE any slide renders, entering `OfflineCutoffWiped` with zero Cocktail data. |
| Offline TV stays on `OfflineCutoffWiped` then Wi-Fi returns | Next `120s` poll omits `If-None-Match` (cleared during wipe): `200 OK` repopulates cache and enters `ActiveOnline`; `401 DISPLAY_SESSION_*` transitions to `Unpaired`. |
| `GET /api/v1/promotion/deck` hangs `> 10 seconds` | `AbortController` aborts request cleanly, enters backoff (`15s → 30s → 60s → 120s`), and avoids overlapping in-flight polls. |
| `429 RATE_LIMITED` returns `Retry-After: 45` while backoff step is `15s` | Next poll waits `>= 45s` (`Math.max(jitteredBackoff, retryAfterMs)`), with zero blocking modal and zero cache wipe. |
| `IndexedDB` or Cache API throws `QuotaExceededError` / disabled in private mode | Storage operations catch and degrade gracefully to in-memory rotation without crashing slide timers or polling. |
| Deck update contains `120` slides (hypothetical burst) | Cache API retains at most `100` Hero Photos and `100` avatars (`<= 100` per separate ceiling) and evicts retired URLs on every `200 OK`. |
| Reconciled review notes *(routed from `STR-032` review `COR-N5` & `STR-031` review `SEC-N1`)* | A `200`/`304` with `<= 60s` of QR lifetime reports `DegradedOfflineQrExpired` (hiding the QR); `If-None-Match` is omitted whenever the QR is expired (`COR-Q1`); `public/promotion-sw.js` parses `/_next/static/` URLs from the fetched `/promotion` HTML and stores all assets before storing the document (`DI-1`); and `wipeDisplayCache()` clears the stored `ETag` and deck on every unpair or re-pair so a re-paired display never receives a stale `304` bound to an old display session (`STR-031 SEC-N1`). |

## Verification

- Verified by `VER-006` (`home-bar-app:tests/promotion/offline-watchdog-polling.test.ts`, Cases `T12`–`T16`, plus end-to-end cold-reload/offline/soak validation in `tests/promotion/display-client.e2e.spec.ts` and `tests/promotion/display-soak.e2e.spec.ts` Cases `T20`–`T22`) executed via `npm run test -- tests/promotion/offline-watchdog-polling.test.ts` in `home-bar-app`; the Playwright commands are in `VER-006`.
