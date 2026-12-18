---
id: CMP-004
type: cmp
title: "Promotion Mode Engine and Display Client"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
repos: [home-bar-app]
links:
  parent: [SYS-001]
  consumes: [CTR-002, CTR-003, CTR-005, CTR-007]
  exposes: [CTR-006]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CMP-004: Promotion Mode Engine and Display Client

## Purpose & Boundaries

`CMP-004` owns Home Bar's end-to-end **Promotion Mode** vertical slice inside the containerized full-stack TypeScript monolith (`ADR-001`): server-side **Promotion Deck** assembly, **Promotion Mode Settings** persistence (pin/exclude overrides and rotation defaults), Co-Host deck preview without live tokens, and the two folded UI/client surfaces—the unattended **Promotion Mode Display Client** (for household TVs and tablets) and the **Co-Host Promotion Mode Settings & Deck Preview UI**.

**Explicitly Out of Scope (Owned by Sibling Components):**
- `CMP-004` does **not** own **Promotion Display Session** pairing, approval, revocation, `Access Epoch` management, or **Rolling QR Token** cryptographic signing/redemption (`CMP-001` / `CTR-002` / `DOM-002`).
- `CMP-004` does **not** own Cocktail CRUD, `CocktailPhoto` storage, or `Makeable` inventory calculation (`CMP-002` / `CTR-003` / `DOM-003` / `DOM-004`).
- `CMP-004` does **not** own Review creation, moderation, or `Aggregate Rating` persistence (`CMP-003` / `CTR-005` / `DOM-005`).
- `CMP-004` does **not** own image transcoding, private R2 object streaming, or portable backup archive generation (`CMP-005` / `CTR-007`).

## Responsibilities

### Server-Side Promotion Mode Engine
- **Promotion Mode Settings Management:** Validates and persists the `PromotionModeSettings` singleton (`slideDurationSeconds` default `15` `[5, 60]`, `rotateCommentsWithinSlide` default `true`, `commentRotationSeconds` default `5` `[3, 20]`) and mutually exclusive `PromotionCocktailOverride` entries (`overrideType: 'pinned' | 'excluded'`, rejecting overlap with `422 VALIDATION_ERROR` per `REV-002 [D2]` and `DOM-006`).
- **Authoritative Promotion Deck Assembly:** Computes the ordered **Promotion Deck** strictly server-side from currently `Makeable` Cocktails that have a designated **Hero Photo** (`DOM-003`, `DOM-004`), removing `excluded` Cocktails, prioritizing eligible `pinned` Cocktails first in `pinOrder` (while retaining pins on currently ineligible Cocktails without showing them), attaching `Aggregate Rating` and eligible `visible` `>= 4.0`-star **High-Rater Comments** (`DOM-005`), and emitting relative gated media URLs (`/api/v1/media/cocktails/{photoId}/display` and `/api/v1/media/avatars/{userId}/{avatarHash16}`).
- **Display-Only Rolling QR Token Minting & `ETag` Computation:** Invokes `CMP-001`'s token minting service (`CTR-002`) **exclusively** when serving a verified `Promotion Display Session` (`hb_display`) on `GET /api/v1/promotion/deck`—minting `45-minute` **Rolling QR Tokens** bound to both `accessEpoch` and `displaySessionId` (rotating the token bucket once remaining TTL drops below `50%` ≈ `22.5 minutes`, or immediately on `accessEpoch` increment per `ADR-002` / `ADR-004`). Computes a deterministic strong `ETag` (`deckVersion`) to short-circuit unchanged check-ins with `304 Not Modified`.
- **Check-In Auth-Before-Scope Enforcement (`REV-002 [D5]`):** Enforces `CMP-001` session verification (revocation + 30-day idle check) before endpoint scope checks, triggers `15-minute` write-throttled `last_check_in_at` updates (`ADR-004`), and enforces the `10 req/min` per-`displaySessionId` rate-limit bucket.
- **Zero-Token Co-Host Deck Preview:** Serves `GET /api/v1/promotion/preview` exclusively to `COHOST_BROWSER` sessions, returning the exact live slide ordering plus `ineligiblePinnedCocktails` warnings with `qrUrl: null`, `standbyQrUrl: null`, and zero **Rolling QR Tokens** minted (`NFR-001`, `FLW-004`).

### Folded UI Surface 1: Unattended Promotion Mode Display Client (TV / Tablet Route)
- **Unpaired Pairing Screen (`NFR-001`, `FLW-003`):** Any browser opening the Promotion Mode route without a valid `hb_display` session (including an authenticated Co-Host or Bar Guest browser) renders **only** the minimal unpaired Pairing Code / Pairing QR screen (requesting a `<= 10m` challenge via `CTR-002`) with **zero** Cocktail data, Hero Photos, or Reviews. Automatically regenerates a fresh Pairing Code if one expires before approval.
- **Conditional Check-In Loop & Backoff (`NFR-003`, `ADR-004`):** Polls `GET /api/v1/promotion/deck` via chained `setTimeout` every **`30s ± 3s`** (`10s` `AbortController` timeout) with `If-None-Match`. On transient network, timeout, `429`, or `5xx` failures, shows **zero blocking modals**, continues rotating cached slides, and applies bounded backoff **`15s → 30s → 60s → 120s`** (`±15%` jitter; honoring `Retry-After` if larger), resetting to `30s ± 3s` on the next `200`/`304`.
- **Monotonic Clock QR Expiry Watchdog (`NFR-003`, `ADR-004`):** Computes `qrTokenRemainingAtCheckInMs = Date.parse(qrTokenExpiresAt) - Date.parse(serverTime)` at check-in and tracks elapsed time via `performance.now()` on every slide transition and a `5-second` local watchdog. Once remaining TTL reaches the **`60-second` safety buffer**, immediately stops rendering the QR code (`0` expired QR codes shown) and displays `"Ask a host for the House Code"` alongside a subtle `"Reconnecting..."` indicator until the next successful check-in.
- **Offline Storage & Strict 12-Hour Cache Wipe (`NFR-003`, `ADR-004`):** Persists only non-credential deck metadata in `IndexedDB` (`homebar_promo_cache`) and gated `display` Hero Photo responses in Cache API (`homebar-promo-media-v1`, pruned on every `200 OK` diff and capped at `100` entries ≈ `<= 60 MB`). Never stores `hb_display` outside the `HttpOnly` cookie. On cold boot (before rendering any slide), failed polls, and `5s` watchdog ticks, if `>= 12 hours` (`43,200,000 ms`) have elapsed since the last successful check-in, immediately wipes `homebar_promo_cache`, `homebar-promo-media-v1`, in-memory state, and active `ObjectURL`s, showing a zero-data `"Reconnecting..."` standby screen while continuing `120s` polling.
- **Revocation vs. Scope-Violation Handling (`REV-002 [D5]`):** On `401` (`DISPLAY_SESSION_REVOKED`, `DISPLAY_SESSION_EXPIRED`, `DISPLAY_SESSION_INVALID`), immediately halts backoff, runs the full cache wipe, and returns to the unpaired Pairing Code screen. On `403 FORBIDDEN_SCOPE`, logs a diagnostic warning and **never wipes** cached slides or unpairs the display.
- **Memory-Safe `>= 8 Hour` Slide Rendering (`NFR-003`, `ADR-004`):** Preloads slide `N+1`'s `display` Hero Photo from `homebar-promo-media-v1` (or `CTR-007` on cache miss) into a temporary `ObjectURL` and awaits `img.decode()` before transitioning; maintains **`<= 2` active `ObjectURL`s** (revoking retired slides immediately via `URL.revokeObjectURL`); renders into a **recycled 2-slot DOM container** using **chained `setTimeout`** handles (never overlapping `setInterval`); stages updated decks into `pendingDeck` for clean transition swaps **except** when the currently displayed Cocktail becomes ineligible (out of stock, excluded, deleted, or 0 photos) or a displayed High-Rater Comment is hidden/deleted, in which case the client advances immediately (`<= 60s` freshness guarantee).

### Folded UI Surface 2: Co-Host Promotion Mode Settings & Deck Preview UI
- **Override & Rotation Controls (`FLW-004`):** Authenticated Co-Host view allowing pin/exclude toggles (enforcing mutual exclusion client- and server-side), drag/order adjustment for pinned Cocktails, and rotation defaults editing (`slideDurationSeconds`, `rotateCommentsWithinSlide`, `commentRotationSeconds`).
- **Live Preview Without Live QR Tokens (`FLW-004`, `NFR-001`):** Renders the server-assembled deck preview from `GET /api/v1/promotion/preview` showing exact slide order, Hero Photo previews (`CTR-007`), eligible High-Rater Comments, a non-scannable placeholder graphic in place of a live QR code (zero **Rolling QR Tokens** minted), and explicit badges on any pinned Cocktails currently withheld because they are un-Makeable or lack a Hero Photo.

## Tech Stack & Runtime

- **Language / Framework:** TypeScript (`strict`), Next.js App Router (Route Handlers for `/api/v1/promotion/*`, React 19 + Tailwind CSS for the dedicated minimal TV/tablet display route and Co-Host settings/preview UI), Zod schema validation (`ADR-001`, `ADR-004`).
- **Data Store:** Railway Managed PostgreSQL 16+ via Drizzle ORM (`promotion_mode_settings`, `promotion_cocktail_overrides`) on the private internal network (`ADR-001`); browser-side `IndexedDB` (`homebar_promo_cache`) + Cache API (`homebar-promo-media-v1`) on the TV/tablet client (`ADR-004`).
- **Deployment Unit:** Home Bar containerized full-stack monolith (`home-bar-app`, Node.js 22 LTS on Railway Hobby, `>= 512 MB` RAM, always-on to serve `30s` check-ins without cold-start or CU-hour cliffs per `ADR-001`).

## Interfaces

- **Exposes:**
  - `CTR-006` (*Promotion Deck, Check-In, and Settings API*): `GET /api/v1/promotion/deck` (display check-in & deck), `GET /api/v1/promotion/preview` (Co-Host zero-token preview), and `GET`/`PUT /api/v1/promotion/settings` (Co-Host and `read`/`write`+ `API Client` settings).
- **Consumes:**
  - `CTR-002` (*Guest Access, Auth, Pairing, and API Token API*): Server-side in-process auth/scope middleware (`hb_display`, `COHOST_BROWSER`, `API Token`), `accessEpoch` lookup, `15m`-throttled `last_check_in_at` recording, and `45-minute` Rolling QR Token minting; client-side unpaired Pairing Code challenge/claim endpoints from the TV/tablet display UI.
  - `CTR-003` (*Catalog Viewer and Search API*): Server-side in-process catalog read interface querying currently `Makeable` Cocktails, Hero Photo metadata, Required Canonical Ingredient display names, and Cocktail list for Co-Host pin/exclude selection.
  - `CTR-005` (*Reviews and Moderation API*): Server-side in-process review read interface querying `Aggregate Rating` (`averageRating`, `reviewCount`) and eligible `visible` `>= 4.0`-star High-Rater Comments with reviewer display names and gated avatar paths.
  - `CTR-007` (*Gated Media and Backup Export API*): Client-side HTTPS fetches from the Display Client (Hero Photo `display` variants and eligible High-Rater `avatar` images via `hb_display`) and Co-Host Preview UI (`thumb`/`display` and `avatar` images via `hb_identity`).

## Owned Data & State

- **`DOM-006` (*Promotion Mode Settings and Deck*):** Exclusively owns `promotion_mode_settings` (singleton rotation defaults), `promotion_cocktail_overrides` (mutually exclusive `pinned` / `excluded` rows), the ephemeral `PromotionDeck` runtime projection, and the display client's `homebar_promo_cache` / `homebar-promo-media-v1` offline resilience state.
- **No Overlap:** Never mutates `DOM-002` (display sessions / epochs), `DOM-003` (Cocktails / photos), `DOM-004` (On-Hand Inventory), or `DOM-005` (Reviews).

## Failure Modes & Resilience

| Dependency / Failure | Expected Behavior | Fallback / Retry Policy |
| :--- | :--- | :--- |
| **0 eligible Cocktails** (none Makeable with a Hero Photo, or all excluded) | Server returns `200 OK` with `slides: []` and valid `standbyQrUrl` (Catalog Viewer Rolling QR). | Display renders styled bar welcome/standby screen with auto-unlock Catalog Viewer QR code (never a blank screen or crash loop, `NFR-003`, `FLW-003`). |
| **Cocktail has 0 High-Rater Comments** | Slide payload includes `highRaterComments: []` and current `aggregateRating` (or `reviewCount: 0`). | Display renders Hero Photo, key ingredients, Aggregate Rating (or `"Be the first to rate!"`), and QR code cleanly with zero empty comment boxes (`FLW-003`, `NFR-003`). |
| **Reviewer avatar missing (`null`) or `CTR-007` image fetch fails** | Comment still renders with `reviewerDisplayName` and star rating. | Display substitutes a clean deterministic initials avatar badge without blocking slide rotation (`FLW-003`, `ADR-003`). |
| **Next slide Hero Photo preload fails (transient offline cache miss)** | Avoid blank or broken `<img>` frame. | Skip failed uncached slide for this cycle, log non-blocking diagnostic warning, advance to next cached slide, and retry fetch on the next check-in cycle (`NFR-003`). |
| **Transient Wi-Fi drop, `10s` timeout, `429 RATE_LIMITED`, or `5xx` from server/DB** | Zero blocking error modals; display stays in `DegradedOfflineQrValid` rotating cached slides from `IndexedDB` + `homebar-promo-media-v1`. | Retry `GET /api/v1/promotion/deck` with bounded backoff `15s → 30s → 60s → 120s` (`±15%` jitter, honoring `Retry-After` if larger); reset to `30s ± 3s` immediately on next `200`/`304` (`ADR-004`). |
| **Outage outlasts cached Rolling QR Token TTL (`60s` safety buffer)** | `5s` monotonic watchdog detects expiry (`DegradedOfflineQrExpired`). | Stop showing QR code (`0` expired QR codes displayed); swap QR area to `"Ask a host for the House Code"` + subtle `"Reconnecting..."` indicator while slides keep rotating; restore live QR on next `200`/`304` (`NFR-003`). |
| **No successful check-in for `>= 12 hours` (`43,200,000 ms`)** | Watchdog or cold-boot guard triggers `OfflineCutoffWiped`. | Immediately wipe `IndexedDB` (`homebar_promo_cache`), Cache API (`homebar-promo-media-v1`), in-memory deck, and active `ObjectURL`s; render zero-data `"Reconnecting..."` standby screen; continue `120s` polling to resume on `200 OK` or show pairing screen on `401` (`NFR-003`). |
| **Display revoked or 30-day idle-expired (`401 DISPLAY_SESSION_*`)** | Server rejects `hb_display` before scope checks and clears cookie (`REV-002 [D5]`). | Halt polling backoff immediately, execute full cache wipe (`IndexedDB` + Cache API + memory + `ObjectURL`s), and render the clean unpaired Pairing Code/QR screen with zero Cocktail data (`NFR-001`, `NFR-003`). |
| **Client bug calls non-Promotion endpoint (`403 FORBIDDEN_SCOPE`)** | Valid `hb_display` rejected with `403 FORBIDDEN_SCOPE` (`REV-002 [D5]`). | **Never wipe** cached slides or unpair; log diagnostic warning and keep rotating normally. |
| **Active slide becomes ineligible or displayed comment is moderated** | Next `30s` check-in delivers updated `200 OK` deck (`ETag` changed). | Bypass `pendingDeck` wait and immediately advance slide / remove hidden comment so unavailable drinks and moderated reviews vanish within `<= 60s` (`NFR-003`, `ADR-004`). |
| **House Code rotated while displays are running** | `accessEpoch` increments in `CMP-001`; `hb_display` stays valid (`NFR-001`, `NFR-003`). | Next `30s` check-in detects `ETag` change (new `accessEpoch` + fresh Rolling QR Tokens), updating all slide QR codes seamlessly within `<= 60s`. |
| **Pairing Code expires (`> 10m`) on unpaired display before Co-Host approves** | `CTR-002` returns expired challenge status. | Automatically request and render a fresh Pairing Code/QR with zero error modal (`FLW-003`). |
| **PostgreSQL unavailable during Co-Host `PUT /api/v1/promotion/settings`** | Transaction aborts cleanly with zero partial override updates. | Return `503 SERVICE_UNAVAILABLE` (`retryable: true`) via standard error envelope (`ADR-004`); Co-Host UI preserves unsaved form state for retry. |
