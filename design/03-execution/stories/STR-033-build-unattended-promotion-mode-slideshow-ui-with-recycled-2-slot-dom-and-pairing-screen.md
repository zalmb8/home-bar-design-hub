---
id: STR-033
type: str
title: "Build Unattended Promotion Mode Slideshow UI with Recycled 2-Slot DOM and Pairing Screen"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-24
repos: [home-bar-app]
links:
  parent: [EPC-006]
  implements: [CMP-004, CTR-006, DOM-006]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-006]
  informed_by: [RFC-001]
---

# STR-033: Build Unattended Promotion Mode Slideshow UI with Recycled 2-Slot DOM and Pairing Screen

## Goal

Build the full-screen, unattended Promotion Mode Display Client route (`src/app/promotion/page.tsx`) and its client components—covering the zero-data unpaired Pairing Code/QR screen with automatic `10-minute` code regeneration, the recycled 2-slot DOM slideshow with bounded `ObjectURL` preloading and `img.decode()`, conditional in-slide High-Rater Comment rotation, immediate freshness advance on stock/moderation updates, 0-slide standby screen, and `60-second`-buffered QR expiry and `12-hour` offline cutoffs.

## Scope

**In Scope:**

- Server Component gate `home-bar-app:src/app/promotion/page.tsx` enforcing `isPromotionRoute: true`, `isCheckIn: false`, `failureMode: "promotion_pairing_screen"` so unpaired browsers (including Co-Host and Bar Guest sessions without `hb_display`) receive zero Cocktail, Photo, or Review data in SSR HTML.
- Unpaired Pairing Screen component `home-bar-app:src/components/promotion/PairingScreen.tsx` requesting `POST /api/v1/promotion/pairings`, rendering the `XXXX-XXXX` Pairing Code and scannable SVG Pairing QR (`approvalUrl`), polling `POST /api/v1/promotion/pairings/claim` via chained `setTimeout` (`3s`), and auto-regenerating expired `10-minute` challenges silently.
- Pure client-side SVG QR renderer `home-bar-app:src/components/promotion/QrCodeSvg.tsx` (zero third-party QR image URLs, zero leaked `<canvas>` allocations per slide).
- Unattended slideshow orchestrator `home-bar-app:src/components/promotion/PromotionDisplayShell.tsx` integrating `STR-032`'s `offline-store.ts` & `polling.ts`, recycled 2-slot DOM container (`slotA` / `slotB`), `ObjectURL` preload + `img.decode()` and immediate exit revocation (`<= 2` Hero Photos + active slide's avatars), chained `setTimeout` slide & conditional comment rotation timers, immediate freshness advance vs. `pendingDeck` staging, deterministic initials avatar fallback, 0-slide standby screen (`standbyQrUrl`), `"Ask a host for the House Code"` + `"Reconnecting..."` fallback (`DegradedOfflineQrExpired`), and zero-data `"Reconnecting..."` standby (`OfflineCutoffWiped`).

**Out of Scope:**

- Underlying `IndexedDB` (`homebar_promo_cache`), Cache API (`homebar-promo-media-v1`), dual-clock watchdog, and polling/backoff state machine (owned by `STR-032`).
- Pairing backend routes (`/api/v1/promotion/pairings*`, `/displays*`, owned by `CMP-001` in `STR-010`) and Deck API (`STR-031`).
- Co-Host Promotion Mode Settings & Preview UI (owned by `STR-034`).
- Any Google OAuth sign-in, admin controls, or interactive Review forms on `/promotion` (`NFR-001`, `FLW-003`).

## Story Dependencies

`STR-009` (`authenticatePage`), `STR-010` (pairing routes), `STR-016` (gated media), `STR-031` (deck route), `STR-032` (`offline-store.ts`, `polling.ts`, `public/promotion-sw.js`).

## Target Files / Modules

- `home-bar-app:src/app/promotion/page.tsx` — Dedicated full-screen TV/tablet Promotion Mode Server Component entry route (`isPromotionRoute: true`, `isCheckIn: false`, zero-data SSR gate).
- `home-bar-app:src/components/promotion/PromotionDisplayShell.tsx` — Client orchestrator for `STR-032` runtime states, recycled 2-slot DOM renderer, bounded `ObjectURL` lifecycle (`img.decode()`), conditional comment rotation, immediate freshness swap, and standby/fallback views.
- `home-bar-app:src/components/promotion/PairingScreen.tsx` — Zero-data unpaired Pairing Code (`XXXX-XXXX`) + Pairing QR view with `3s` claim polling and silent `10m` auto-regeneration.
- `home-bar-app:src/components/promotion/QrCodeSvg.tsx` — Deterministic local SVG QR code renderer for Pairing QR, slide `qrUrl`, and `standbyQrUrl`.

## Implementation Details

0. **Offline Shell Registration & Boot:**
   - `PromotionDisplayShell` registers `/promotion-sw.js` with `{ scope: "/promotion" }`. After the first successful `200` check-in in each document it awaits `navigator.serviceWorker.ready` and posts `{ type: "CACHE_SHELL", assetUrls }` with the `/_next/static/*` URLs from `performance.getEntriesByType("resource")`, `document.scripts`, and stylesheets. Registration failure is logged and non-fatal.
   - When `initialPaired` is `true` (including the cached offline document), run `evaluateColdBootCache` before rendering anything, then start polling.

1. **Zero-Data Server Gate (`src/app/promotion/page.tsx`, `NFR-001`, `CTR-002`):**
   - Export `dynamic = "force-dynamic"` and `metadata = { title: "Home Bar — Promotion Mode", robots: { index: false, follow: false } }`.
   - Call `STR-009`'s `authenticatePage({ allowedPrincipals: ["DISPLAY_SESSION"], isPromotionRoute: true, isCheckIn: false, failureMode: "promotion_pairing_screen" } satisfies RoutePolicy)`, which reads Next.js `headers()` / `cookies()`. (`isCheckIn: false` guarantees HTML navigation never writes `last_check_in_at`; only `GET /api/v1/promotion/deck` counts as a check-in per `CTR-002`.)
   - **Strict Zero-Data SSR Rule:** NEVER query or pass Cocktails, Hero Photos, Reviews, or Rolling QR Tokens from the Server Component. Pass only `{ initialPaired: boolean }` (`true` when `DISPLAY_SESSION` is verified, or when the server cannot decide (`503`/`429`), so an outage never wipes a working display and the deck route settles it; `false` for anonymous, revoked/expired display, Co-Host without `hb_display`, or Guest Pass without `hb_display`). A Server Component never emits `Set-Cookie`; a stale `hb_display` is cleared by the pairing Route Handler (§2).
   - Render a clean full-viewport (`h-dvh w-screen overflow-hidden bg-neutral-950 text-neutral-100 select-none`) container hosting `<PromotionDisplayShell initialPaired={initialPaired} />` with zero main-app navigation chrome.
2. **Minimal Unpaired Pairing Code / Pairing QR Screen (`PairingScreen.tsx`, `FLW-003`, `CTR-002`):**
   - On mount in `Unpaired` state, call `wipeDisplayCache()` first to guarantee zero stale cached Cocktail data remains, then issue `POST /api/v1/promotion/pairings` (`credentials: "same-origin"`, body `{}`). If that **initial** request returns `401 DISPLAY_SESSION_*` (the response clears the stale `hb_display` cookie), retry exactly once.
   - Display **only**: household header (`"Home Bar — Pair Display"`), large monospace `pairingCode` (`XXXX-XXXX`), high-contrast scannable `<QrCodeSvg value={approvalUrl} />` (encoding `CTR-002`'s `/admin/displays/pair?code=XXXX-XXXX`), concise pairing instructions (`"Scan with a Co-Host phone or enter this code under Admin → Paired Displays"`), and a subtle countdown timer to `expiresAt` (`<= 10m`). Zero Cocktail data, zero admin links, zero Google sign-in button.
   - Poll `POST /api/v1/promotion/pairings/claim` (`credentials: "same-origin"`, body `{}`) via **chained `setTimeout`** every **`3,000 ms`** (`20 req/min`, safely inside `CTR-002`'s `30 req/min` ceiling):
     - `200 OK` `{ status: "claimed" }` → cancel claim timer and invoke `onPaired()`, triggering the polling controller's first `GET /api/v1/promotion/deck` check-in (`Unpaired -> ActiveOnline`).
     - `200 OK` `{ status: "pending" }` → schedule next `3s` claim poll.
     - `401 PAIRING_CODE_INVALID` or local `expiresAt` elapsed before approval → **silently and automatically** request a fresh `POST /api/v1/promotion/pairings` challenge and render the new code/QR with **zero error modal** (`FLW-003`).
     - `429 RATE_LIMITED` or transient network/`5xx` failure → honor `Retry-After` or bounded backoff silently with a subtle `"Waiting to connect..."` line.
3. **Recycled 2-Slot DOM Container & Bounded `ObjectURL` Preload Lifecycle (`PromotionDisplayShell.tsx`, `NFR-003`, `ADR-003`, `ADR-004` §4.5):**
   - Render **strictly two** permanent recycled slide container elements in the DOM (`slot-0` and `slot-1`, fixed JSX array `[0, 1]`), alternating `activeSlot: 0 | 1` with CSS opacity transition (`transition-opacity duration-500`) so DOM node count remains flat over `>= 8 hours` (`0` unbounded element accumulation).
   - **Explicit `ObjectURL` Slot Registry:**
     - Maintain `slotUrlsRef = { 0: { hero: string | null, avatars: string[] }, 1: { hero: string | null, avatars: string[] } }`.
     - Helper `revokeSlotUrls(slotIndex: 0 | 1)` calls `URL.revokeObjectURL(...)` on `hero` and every URL in `avatars`, resetting them to `null` / `[]`.
     - Register `revokeAllObjectUrls = () => { revokeSlotUrls(0); revokeSlotUrls(1); }` with `STR-032`'s `wipeDisplayCache` and invoke it in React `useEffect` unmount cleanup.
   - **Preload + `img.decode()` Before Transition:**
     - Before advancing from active slide `N` (in `activeSlot`) to incoming slide `N+1` (in `incomingSlot = 1 - activeSlot`):
       1. Revoke any leftover `ObjectURL`s on `incomingSlot`.
       2. Fetch `slideNext.heroPhoto.displayUrl` via `getCachedMediaBlob(url)` (`homebar-promo-media-v1` → gated `CTR-007` fallback).
       3. Create `heroObjectUrl = URL.createObjectURL(blob)`, preload via `const img = new Image(); img.src = heroObjectUrl; await img.decode();` (with `AbortSignal` / generation counter check so cancelled preloads immediately revoke `heroObjectUrl` without leaking).
       4. Resolve `slideNext.highRaterComments`'s unique non-null `authorAvatarUrl`s via `getCachedMediaBlob(avatarUrl)` into managed `ObjectURL`s for `incomingSlot` (any `null` or cache-miss avatar resolves to `null`, triggering the deterministic initials badge without blocking transition).
       5. Commit `incomingSlot` state and flip `activeSlot = incomingSlot`.
       6. Immediately after the transition completes (`550 ms` chained `setTimeout` or `transitionend` with fallback timer), call `revokeSlotUrls(retiredSlot)` so active unrevoked `ObjectURL`s stay strictly bounded at **`<= 2` Hero Photos + active slide's avatars** (at steady state, the visible slide and the preloaded next slide, per `ADR-004` §4.5).
     - **Uncached/Corrupt Hero Photo Preload Failure (`CMP-004` Failure Modes):** If `getCachedMediaBlob` returns `null` or `img.decode()` rejects, revoke any allocated `ObjectURL`, log a non-blocking warning, skip that slide for the current cycle, and try the next slide in the deck (up to `slides.length` attempts before falling back to standby without displaying a broken/blank `<img>` or tight crash loop).
4. **Chained Slide Rotation, Conditional In-Slide Comment Rotation & Immediate Freshness Swap (`NFR-003`, `DOM-006` Invariants 2 & 8):**
   - **Slide Rotation Timer:** Strictly chained `setTimeout(..., deck.rotationSettings.slideDurationSeconds * 1000)` scheduled **after** the current slide finishes transitioning (never `setInterval`). When `deck.slides.length === 1`, hold the single slide without pointless decode churn while still applying `pendingDeck` / QR updates on check-in.
   - **Conditional In-Slide Comment Rotation (`DOM-006` Invariant 2):**
     - Schedule a chained `setTimeout(..., deck.rotationSettings.commentRotationSeconds * 1000)` cycling `activeCommentIndex` **if and only if**:
       ```ts
       deck.rotationSettings.rotateCommentsWithinSlide === true &&
         activeSlide.highRaterComments.length >= 2 &&
         deck.rotationSettings.commentRotationSeconds < deck.rotationSettings.slideDurationSeconds
       ```
     - Otherwise run **zero** comment timers: render comment `0` statically when `length >= 1`, or omit the comment panel completely when `length === 0` (`FLW-003`, zero empty comment boxes).
   - **Deck Update Handling (`pendingDeck` vs. Immediate Freshness Advance — `<= 60s` Guarantee):**
     - When `STR-032` emits `onDeckUpdated(newDeck)`:
       - Inspect the currently rendered slide (`currentSlide`) and displayed comment (`currentComment`):
         - `activeSlideBecameIneligible = currentSlide !== null && !newDeck.slides.some((s) => s.cocktailId === currentSlide.cocktailId)`
         - `matchingNewSlide = currentSlide ? newDeck.slides.find((s) => s.cocktailId === currentSlide.cocktailId) ?? null : null`
         - `displayedCommentModeratedOrChanged = currentComment !== null && (!matchingNewSlide || !matchingNewSlide.highRaterComments.some((c) => c.reviewId === currentComment.reviewId && c.updatedAt === currentComment.updatedAt))`
         - `standbyFlip = (currentDeck.slides.length === 0) !== (newDeck.slides.length === 0)`
       - **If `activeSlideBecameIneligible || displayedCommentModeratedOrChanged || standbyFlip`:** Cancel active slide/comment timers and apply `newDeck` **immediately** (advancing to the next valid slide or updated comment set so out-of-stock Cocktails and moderated Reviews vanish within `<= 60s`).
       - **Always prune the active slide's whole comment list:** if any comment in it (displayed or not) is missing from `matchingNewSlide` or has a new `updatedAt`, replace the list with the new one at once and restart the comment timer, so a hidden comment can never rotate into view.
       - **Always re-check the preloaded incoming slide:** if it is absent from `newDeck`, discard it, call `revokeSlotUrls(incomingSlot)`, and preload from `newDeck` instead; if present, use its new data.
       - **Otherwise:** Stage `newDeck` into `pendingDeck` for clean application at the next slide transition, **and** update the visible slide's `qrUrl` (and `standbyQrUrl`) in place immediately if `matchingNewSlide.qrUrl !== currentSlide.qrUrl` (ensuring House Code rotations refresh the on-screen QR code within `<= 60s` without jarring the photo transition).
5. **Visual States, Standby Screen, QR Fallback & Deterministic Initials Avatar (`FLW-003`, `NFR-003`):**
   - **Active Slide View:** Hero Photo (`alt={slide.name}`), Cocktail name (`text-4xl lg:text-6xl font-semibold`), short description, `keyIngredients[]` badges (up to 6), `aggregateRating` (`"${averageRating.toFixed(1)} ★ (${reviewCount})"` when `reviewCount > 0`, else `"Be the first to rate!"`), optional High-Rater Comment card (`rating.toFixed(1) ★`, plain-text `comment`, `authorDisplayName`, avatar `<img>` or deterministic initials badge `computeInitials(authorDisplayName)`), and crisp high-contrast QR card (`<QrCodeSvg value={slide.qrUrl} />` + `"Scan for recipe & menu"`).
   - **0-Eligible-Slides Standby Screen (`slides.length === 0`):** Full-screen styled welcome view (`"Home Bar"`, `"Ask a host or scan to explore the bar menu"`) displaying `<QrCodeSvg value={deck.standbyQrUrl} />` (Catalog Viewer Rolling QR) when QR is valid, or the `DegradedOfflineQrExpired` prompt if expired.
   - **`DegradedOfflineQrExpired` (`60s` Safety Buffer):** Immediately unmounts `<QrCodeSvg />` (`0` expired QR codes in DOM on both active slides and standby screen) and renders `"Ask a host for the House Code"` inside the QR card alongside a subtle non-blocking `"Reconnecting..."` indicator in the corner while slides keep rotating.
   - **`DegradedOfflineQrValid`:** Slides and valid QR keep rotating with zero blocking modals (subtle corner indicator only).
   - **`OfflineCutoffWiped` (`>= 12 hours` offline):** Unmounts both slide slots and renders **only** a zero-data `"Home Bar — Reconnecting..."` standby screen (`0` Cocktail names, `0` photos, `0` comments, `0` QR codes in DOM).

## Acceptance Criteria

- [ ] A hidden comment that is not currently displayed is removed from the active slide at once, and a preloaded slide absent from the new deck is never shown.
- [ ] `PairingScreen` retries its initial pairing request once on `401 DISPLAY_SESSION_*`, and the Service Worker is registered so a fully offline reload resumes the slideshow.
- [ ] Unpaired visits to `/promotion` (including authenticated `COHOST_BROWSER` or `GUEST_PASS` browsers without `hb_display`) serialize zero Cocktail, Photo, Review, or Rolling QR data in SSR HTML/DOM, wipe any stale local cache, render the `XXXX-XXXX` Pairing Code + SVG Pairing QR, and auto-regenerate a fresh code when `10m` expires without showing an error modal.
- [ ] Paired `/promotion` renders slides inside a fixed recycled 2-slot DOM container (`slot-0` and `slot-1`), preloading slide `N+1` via `ObjectURL` + `img.decode()` and revoking retired Hero Photo and avatar `ObjectURL`s immediately after exit so active `ObjectURL`s remain strictly `<= 2` Hero Photos + active slide's avatars.
- [ ] In-slide comment rotation schedules a chained `setTimeout` **only** when `rotateCommentsWithinSlide === true && highRaterComments.length >= 2 && commentRotationSeconds < slideDurationSeconds`; 0-comment slides render no empty comment box; `null` or uncached reviewer avatars render a deterministic initials badge.
- [ ] When a `200 OK` check-in removes the currently visible Cocktail (stock toggle/exclude/delete/0 photos) or hides/edits the displayed High-Rater Comment, the display advances/updates **immediately** (`<= 60s` freshness); when the House Code rotates, the on-screen QR URL updates to the new-epoch token immediately without interrupting the display session.
- [ ] When `slides` is `[]`, the display renders the styled standby welcome screen with `standbyQrUrl` (Catalog Viewer QR).
- [ ] In `DegradedOfflineQrExpired` (`<= 60s` remaining or backward clock jump), `<QrCodeSvg />` unmounts completely (`0` expired QRs in DOM) and `"Ask a host for the House Code"` + subtle `"Reconnecting..."` render while slides keep rotating; in `OfflineCutoffWiped` (`>= 12h`), zero Cocktail data appears in DOM.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Co-Host opens `/promotion` in a browser with `hb_identity` but no `hb_display` | SSR sets `initialPaired = false`; client wipes any stale cache and shows `<PairingScreen />` with zero Cocktail data (`NFR-001`, `FLW-003`). |
| Pairing Code expires (`> 10m`) before Co-Host approves | `401 PAIRING_CODE_INVALID` or countdown reaching `0` automatically requests a fresh `POST /api/v1/promotion/pairings` challenge with zero error modal. |
| Single eligible Cocktail (`slides.length === 1`) | Displays slide steadily without redundant fade/decode loop while applying `pendingDeck` and QR refreshes cleanly on check-ins. |
| Slide `N+1` Hero Photo is missing from Cache API while offline (or fails `img.decode()`) | Revokes any allocated `ObjectURL`, skips slide `N+1` cleanly for this cycle, advances to next cached slide with `naturalWidth > 0`, never showing a broken `<img>`. |
| Reviewer `authorDisplayName` has 1 word, multiple spaces, or non-ASCII characters | `computeInitials` safely extracts 1–2 uppercase grapheme/code-point initials (fallback `"?"`) with zero runtime exceptions. |
| Reviewer `comment` contains HTML-like characters (`<script>`, `<b>`) | Rendered strictly via React text nodes (plain text only, zero `dangerouslySetInnerHTML`). |
| Display transitions from `ActiveOnline` to `Unpaired` mid-preload (revoked while `img.decode()` pending) | Cancellation generation counter revokes the orphaned `ObjectURL` immediately and unmounts slide slots cleanly. |
| Integration notes from `STR-032` & `STR-031` reviews *(routed `SEC-N1`, `SEC-N2`, `COR-N1`–`COR-N4`, `RES-N1`, `RES-N4`–`RES-N6`, `STR-031 SEC-N1`)* | (1) `/promotion` SSR must serialize ONLY `{ initialPaired }` since `homebar-promo-shell-v1` survives wipes (`SEC-N1`); (2) Pass `onAuthWipeRequired` wired to `handleExternalStatusCode(401, code)` and an `AbortSignal` to `getCachedMediaBlob` (`SEC-N2`); (3) Do NOT mount `PairingScreen` while `state.isBooting === true` because `PairingScreen` wipes cache on mount (`COR-N1`); (4) `onPaired()` must call `controller.start()` after unpair (`triggerCheckInNow()` is a no-op while stopped) and wait for `onUnpaired` before restarting (`COR-N2`, `RES-N4`); (5) `onDeckUpdated` also fires for the cached deck on cold boot — do NOT use it as the "first `200`" trigger for `CACHE_SHELL`, and stage decks from `onDeckUpdated` rather than `onStateChange` (`COR-N3`); (6) `PairingScreen` must wipe `ETag`/deck on mount/re-pair so a new display session never gets a stale `304` (`STR-031 SEC-N1`); (7) Avoid lazy/dynamic `import()` chunks inside the `/promotion` display shell so SW HTML asset scraping captures all required chunks (`RES-N5`), and consider re-posting `CACHE_SHELL` on subsequent `200` check-ins if an earlier attempt had a transient asset failure (`RES-N1`); (8) For `T23`, block slide `N+1`'s media URL from the initial `200` prefetch or delete its Cache API entry before going offline (`COR-N4`), and alongside `T20` add a hung-server offline reload test verifying the SW's 10s navigation timeout fallback in a real browser (`RES-N6`). |

## Verification

- Verified by `VER-006` (`home-bar-app:tests/promotion/display-client.e2e.spec.ts`, Cases `T17`–`T21`, and `home-bar-app:tests/promotion/display-soak.e2e.spec.ts`, Cases `T22`–`T23`) executed via `DATABASE_URL="$TEST_DATABASE_URL" npx playwright test --project=display-1080p tests/promotion/display-client.e2e.spec.ts tests/promotion/display-soak.e2e.spec.ts` in `home-bar-app`.
