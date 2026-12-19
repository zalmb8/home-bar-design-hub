---
id: DOM-006
type: dom
title: "Promotion Mode Settings and Deck"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [CMP-004]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-002, ADR-004]
---

# DOM-006: Promotion Mode Settings and Deck

## Overview

`DOM-006` models the household's persisted **Promotion Mode Settings** (`PromotionModeSettings` singleton + mutually exclusive per-Cocktail `PromotionCocktailOverride` entries), the derived read-only **Promotion Deck** projection (`PromotionDeck` / `PromotionSlide`) assembled server-side for paired **Promotion Display Sessions**, and the **Display Client Runtime** resilience state machine (`NFR-003`, `ADR-004`).

This model explicitly resolves **`REV-002 [D2]`** by prohibiting simultaneous pin and exclude overrides on the same Cocktail via a single mutually exclusive `overrideType` enum (`pinned` | `excluded`), locking concrete **rotation defaults**, and formalizing deterministic **Promotion Deck** eligibility and ordering invariants. All persisted **Promotion Mode Settings** are included in portable backups (`NFR-004`, `ADR-001`), whereas derived deck snapshots and **Rolling QR Tokens** are ephemeral runtime projections excluded from exports.

## Logical Attributes

### 1. `PromotionModeSettings` (Persisted Singleton — `promotion_mode_settings`)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | Integer (PK) | Yes | Fixed singleton key `1` (`CHECK (id = 1)`) for single-household scope (`conceptual-domain.md` Rule 7). |
| `slideDurationSeconds` | Integer | Yes | Default **`15`**; bounded `CHECK (slide_duration_seconds BETWEEN 5 AND 60)`. Seconds each slide remains visible before transitioning. |
| `rotateCommentsWithinSlide` | Boolean | Yes | Default **`true`**. Controls whether multiple **High-Rater Comments** cycle automatically during a single slide interval. |
| `commentRotationSeconds` | Integer | Yes | Default **`5`**; bounded `CHECK (comment_rotation_seconds BETWEEN 3 AND 20)`. Retained even when `rotateCommentsWithinSlide = false` so re-enabling restores the household's preferred cadence. In-slide rotation timers run only when `rotateCommentsWithinSlide === true && highRaterComments.length >= 2 && commentRotationSeconds < slideDurationSeconds`. |
| `updatedAt` | Timestamp (UTC) | Yes | ISO-8601 UTC timestamp updated on every settings or override mutation; participates in `PromotionDeck` change detection. |

### 2. `PromotionCocktailOverride` (Persisted Entity — `promotion_cocktail_overrides`)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `cocktailId` | UUIDv7 (PK, FK) | Yes | Foreign key to `DOM-003` (`cocktails.id`, `ON DELETE CASCADE`). **Primary key uniqueness guarantees at most one override per Cocktail** (`REV-002 [D2]`). |
| `overrideType` | Enum (`pinned` \| `excluded`) | Yes | Mutually exclusive curation intent (`REV-002 [D2]`). A Cocktail cannot be both pinned and excluded simultaneously. |
| `pinOrder` | Integer \| `null` | Conditional | Required (`>= 0`, dense 0-based ordering) when `overrideType = 'pinned'`; MUST be `null` when `overrideType = 'excluded'`. Database constraint: `CHECK ((override_type = 'pinned' AND pin_order IS NOT NULL AND pin_order >= 0) OR (override_type = 'excluded' AND pin_order IS NULL))`. |
| `updatedAt` | Timestamp (UTC) | Yes | ISO-8601 UTC timestamp of the last override change. |

### 3. `PromotionDeck` & `PromotionSlide` (Derived Read-Only Runtime Projection — Non-Persisted)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `deckVersion` | String | Yes | Deterministic strong digest (SHA-256 hex prefix) over ordered slides, Hero Photo IDs, aggregate ratings, eligible High-Rater Comments (including `updatedAt`), `rotationSettings`, and `(accessEpoch, bucketId)` where `bucketId = Math.floor(unixSeconds / 1350)`. Matches HTTP `ETag`. |
| `serverTime` | Timestamp (UTC) | Yes | Authoritative server UTC clock at assembly time; paired with `qrTokenExpiresAt` for TV clock-drift protection (`ADR-004`). |
| `qrTokenExpiresAt` | Timestamp (UTC) \| `null` | Conditional | Exact UTC expiry (`exp = iat + 2700`) of the deterministic `45-minute` **Rolling QR Token** bucket (`bucketId = Math.floor(unixSeconds / 1350)`, `iat = bucketId * 1350`) minted for the requesting `Promotion Display Session` (`ADR-002`), keeping remaining TTL in `[22.5m, 45m]`. Always `null` on Co-Host preview (`CTR-006`). |
| `rotationSettings` | Value Object | Yes | Snapshot of `{ slideDurationSeconds, rotateCommentsWithinSlide, commentRotationSeconds }` from `PromotionModeSettings`. |
| `standbyQrUrl` | URL String \| `null` | Conditional | Auto-unlock URL (`/enter/qr?t=<token>`, sourced directly from `CTR-002` `mintRollingQrTokensForDeck` `redeemUrl`) embedding a Catalog Viewer (`cid: null`) **Rolling QR Token** for the 0-eligible-slides welcome screen (`FLW-003`). Always `null` on Co-Host preview. |
| `slides` | Array of `PromotionSlide` | Yes | Ordered array (`[]` when 0 Cocktails are eligible). Each slide projects `cocktailId`, `name`, `description`, `isPinned`, `tags`, `keyIngredients[]` (Required `RecipeItem`s only, ordered by `displayOrder ASC`, using `StockedBottle.brandName` when `pinnedBottleId !== null` else `CanonicalIngredient.name`, deduplicated preserving first occurrence, capped at top `6`), `heroPhoto` (`photoId`, `displayUrl`, `width`, `height`), `aggregateRating` (`averageRating`, `reviewCount`), `highRaterComments[]` (`{ reviewId, cocktailId, rating, comment, authorDisplayName, authorAvatarUrl, createdAt, updatedAt }`), and `qrUrl` (`/enter/qr?t=<token>` from `CTR-002` `redeemUrl`; `null` on preview). |

### 4. `DisplayClientRuntimeState` (Client-Side IndexedDB + Strictly In-Memory State — `homebar_promo_cache`)

| Attribute | Logical Type | Persistence | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `runtimeStatus` | Enum | In-memory | One of `Unpaired`, `ActiveOnline`, `DegradedOfflineQrValid`, `DegradedOfflineQrExpired`, `OfflineCutoffWiped` (see State Machine 2). |
| `etag` | String \| `null` | Persisted (`IndexedDB`) | Last accepted `ETag` / `deckVersion` sent via `If-None-Match` on `30s ± 3s` check-ins. |
| `cachedDeck` | `PromotionDeck` \| `null` | Persisted (`IndexedDB`) | Last known good deck persisted in `IndexedDB` (`homebar_promo_cache`); wiped immediately on `401 DISPLAY_SESSION_*`, `403 PROMOTION_DISPLAY_REQUIRED`, or `>= 12h` offline (`NFR-003`). |
| `lastCheckInClientEpochMs` | Integer \| `null` | Persisted (`IndexedDB`) | Client `Date.now()` epoch ms captured at the last successful `200`/`304` check-in. Used on cold reload to compute `offlineElapsedMs = Date.now() - lastCheckInClientEpochMs` against the same client clock (eliminating client-vs-server clock drift). Backward clock jumps (`Date.now() < lastCheckInClientEpochMs`) are treated conservatively as QR-expired. |
| `qrTokenRemainingAtCheckInMs` | Integer \| `null` | Persisted (`IndexedDB`) | Computed at check-in as `Date.parse(qrTokenExpiresAt) - Date.parse(serverTime)`; compared against in-memory monotonic elapsed time during a live document session and against `offlineElapsedMs` on cold reload, with a `60-second` safety buffer (`NFR-003`). |
| `lastSuccessfulCheckInMonotonicMs` | Number \| `null` | **In-memory ONLY** *(never persisted)* | `performance.now()` anchor captured within the active document lifecycle for drift-immune within-document elapsed tracking (`monotonicElapsedMs = performance.now() - lastSuccessfulCheckInMonotonicMs`). Never persisted across reloads because `performance.now()` resets to `0` on navigation. |

## Relationships & Cardinality

- `PromotionModeSettings` **1 : 1** `Home Bar Household` — Exactly one persisted settings singleton exists for the single-household bar (`conceptual-domain.md` Rule 7).
- `PromotionModeSettings` **1 : 0..N** `PromotionCocktailOverride` — Settings govern zero or more per-Cocktail pin/exclude overrides.
- `Cocktail` (`DOM-003`) **1 : 0..1** `PromotionCocktailOverride` — Each Cocktail has at most one override row (`pinned` OR `excluded`, never both); deleting the Cocktail cascades and removes its override.
- `PromotionDeck` **1 : 0..N** `PromotionSlide` — Ephemeral runtime projection derived from `PromotionModeSettings`, `PromotionCocktailOverride`, `DOM-003` (Cocktails & Hero Photos), `DOM-004` (`Makeable` state), `DOM-005` (`Aggregate Rating` & eligible `High-Rater Comments`), and `DOM-002` (`accessEpoch` & `Promotion Display Session` for Rolling QR minting).

## Business Invariants

1. **Mutual Exclusion of Pin and Exclude (`REV-002 [D2]`):** A Cocktail can **never** be both `pinned` and `excluded` simultaneously. Enforced structurally by `cocktail_id` being the primary key of `promotion_cocktail_overrides` with a single `override_type` column (`'pinned' | 'excluded'`). Any `PUT /api/v1/promotion/settings` payload containing the same `cocktailId` in both `pinnedCocktailIds` and `excludedCocktailIds`—or containing duplicate IDs within either list—is rejected atomically with **`422 VALIDATION_ERROR`**.
2. **Concrete Rotation Defaults, Bounds & Timer Guard (`REV-002 [D2]`):** `PromotionModeSettings` initializes with `slideDurationSeconds = 15` (bounded `[5, 60]`), `rotateCommentsWithinSlide = true`, and `commentRotationSeconds = 5` (bounded `[3, 20]`). Out-of-range values are rejected with `422 VALIDATION_ERROR` (never silently clamped). The display client schedules in-slide comment rotation timers **only** when `rotateCommentsWithinSlide === true && highRaterComments.length >= 2 && commentRotationSeconds < slideDurationSeconds`.
3. **Strict Deck Eligibility Formula (`conceptual-domain.md` Rules 6 & 8, `NFR-003`):** A Cocktail is included in `PromotionDeck.slides` if and only if:
   - `isMakeable === true` (computed from `DOM-004` On-Hand Inventory), **AND**
   - `heroPhotoId IS NOT NULL` (at least one `CocktailPhoto` exists in `DOM-003`), **AND**
   - `overrideType != 'excluded'`.
   - Pinning **never** overrides `Makeable` or `Hero Photo` eligibility.
4. **Saved Pin Intent Across Ineligibility (`FLW-004`, `conceptual-domain.md` Rule 8):** A Co-Host or `write`+ `API Client` may pin a Cocktail that is currently un-Makeable or has 0 photos. The `overrideType = 'pinned'` record (and its `pinOrder`) remains persisted while the Cocktail is omitted from `PromotionDeck.slides`, and the Cocktail automatically re-enters the live deck in its pinned position as soon as all Required Recipe Items are `In Stock` and a Hero Photo exists.
5. **Deterministic Slide Ordering & `keyIngredients[]` Derivation:** `PromotionDeck.slides` places all eligible `pinned` Cocktails first, sorted by `(pinOrder ASC, LOWER(name) ASC, cocktailId ASC)`, followed by all remaining eligible non-pinned Cocktails sorted by `(LOWER(name) ASC, cocktailId ASC)`. Each slide's `keyIngredients[]` projects Required `RecipeItem`s only (`isRequired === true`), ordered by `displayOrder ASC`, displaying `StockedBottle.brandName` when `pinnedBottleId !== null` else `CanonicalIngredient.name`, deduplicated preserving first occurrence, and capped at the top `6`.
6. **High-Rater Comment Eligibility (`conceptual-domain.md` Rule 5):** A slide's `highRaterComments` includes only `Review`s (`DOM-005`) for that Cocktail where `visibility = 'visible'`, `rating >= 4.0`, and `TRIM(comment) != ''`, serialized as `{ reviewId, cocktailId, rating, comment, authorDisplayName, authorAvatarUrl, createdAt, updatedAt }` and sorted deterministically (`rating DESC, updatedAt DESC, reviewId ASC`). `updatedAt` participates in `deckVersion` (`ETag`) hashing; hidden or hard-deleted Reviews are excluded immediately on the next deck assembly.
7. **Zero-Token Preview, Display-Only Minting & Deterministic `1350s` Bucket Anchor (`NFR-001`, `ADR-002`, `ADR-004`):** `PromotionDeck` invokes `CTR-002` `mintRollingQrTokensForDeck` strictly when assembled for an authenticated, active `Promotion Display Session` (`CTR-006` `GET /api/v1/promotion/deck`), embedding `CTR-002`'s `redeemUrl` (`/enter/qr?t=<token>`) in `standbyQrUrl` and `slides[].qrUrl`. Token lifetimes anchor deterministically to `bucketId = Math.floor(unixSeconds / 1350)`, `iat = bucketId * 1350`, `exp = iat + 2700`, with `(accessEpoch, bucketId)` hashed into `deckVersion` (`ETag`) so remaining TTL stays in `[22.5m, 45m]` and `304 Not Modified` works cleanly across `30s` polls (rotating immediately on `accessEpoch` increment). Co-Host previews assemble the identical eligible slide ordering with `qrTokenExpiresAt = null`, `standbyQrUrl = null`, and every slide's `qrUrl = null`.
8. **Zero Expired QR Codes & 12-Hour Offline Cutoff Across Reloads (`NFR-003`, `ADR-004`):** Within a live document session, the display client tracks elapsed time via strictly in-memory `performance.now()` (`monotonicElapsedMs = performance.now() - lastSuccessfulCheckInMonotonicMs`) and stops rendering the QR code once `monotonicElapsedMs >= qrTokenRemainingAtCheckInMs - 60_000` (`60s` safety buffer), replacing it with `"Ask a host for the House Code"` plus a subtle reconnecting indicator. Across page reloads, the client never persists `performance.now()`; instead it computes `offlineElapsedMs = Date.now() - lastCheckInClientEpochMs` against the persisted same-clock `lastCheckInClientEpochMs` in `IndexedDB` (treating any backward clock jump `Date.now() < lastCheckInClientEpochMs` conservatively as QR-expired, and enforcing the `60s` buffer against `offlineElapsedMs >= qrTokenRemainingAtCheckInMs - 60_000`). The client MUST wipe `IndexedDB`, Cache API, in-memory deck, and active `ObjectURL`s once `offlineElapsedMs >= 43_200_000` (or in-document `monotonicElapsedMs >= 43_200_000`, `12 hours`) or immediately upon any `401 DISPLAY_SESSION_*` or `403 PROMOTION_DISPLAY_REQUIRED` response.
9. **Scope Violation Non-Wipe Invariant (`REV-002 [D5]`, `ADR-004`):** Receiving `403 FORBIDDEN_SCOPE` from a misrouted request MUST NEVER clear cached slides or transition a healthy display to `Unpaired`.
10. **Portable Export Boundary (`NFR-004`, `ADR-001`):** `PromotionModeSettings` and `PromotionCocktailOverride` are exported in `data.json`; derived `PromotionDeck` snapshots, `ETag`s, and Rolling QR Tokens are never exported.

## State Machines

### State Machine 1: Cocktail Override & Promotion Deck Eligibility Lifecycle

Models the combined curation override (`PromotionCocktailOverride`) and computed deck eligibility of a single `Cocktail` (`DOM-003` + `DOM-004` + `DOM-006`).

```mermaid
stateDiagram-v2
    [*] --> DefaultIneligible : createCocktail()
    DefaultIneligible --> DefaultEligible : becomeMakeableAndHasHero()
    DefaultEligible --> DefaultIneligible : loseStockOrLastPhoto()

    DefaultEligible --> PinnedEligible : setOverride(pinned)
    DefaultIneligible --> PinnedIneligible : setOverride(pinned)

    PinnedEligible --> PinnedIneligible : loseStockOrLastPhoto()
    PinnedIneligible --> PinnedEligible : becomeMakeableAndHasHero()

    PinnedEligible --> DefaultEligible : clearOverride()
    PinnedIneligible --> DefaultIneligible : clearOverride()

    DefaultEligible --> Excluded : setOverride(excluded)
    DefaultIneligible --> Excluded : setOverride(excluded)
    PinnedEligible --> Excluded : setOverride(excluded)
    PinnedIneligible --> Excluded : setOverride(excluded)

    Excluded --> PinnedEligible : setOverride(pinned) [eligible]
    Excluded --> PinnedIneligible : setOverride(pinned) [ineligible]
    Excluded --> DefaultEligible : clearOverride() [eligible]
    Excluded --> DefaultIneligible : clearOverride() [ineligible]

    DefaultEligible --> [*] : deleteCocktail()
    DefaultIneligible --> [*] : deleteCocktail()
    PinnedEligible --> [*] : deleteCocktail()
    PinnedIneligible --> [*] : deleteCocktail()
    Excluded --> [*] : deleteCocktail()
```

### State Machine 2: Display Client Runtime & Offline Resilience Lifecycle

Models the unattended Promotion Mode browser client (`CMP-004`) across pairing, online check-ins, transient network drops, expired Rolling QR Token fallback, 12-hour offline cache wipe, and explicit revocation (`NFR-003`, `ADR-004`, `REV-002 [D5]`).

```mermaid
stateDiagram-v2
    [*] --> Unpaired : coldBoot() [401 DISPLAY_SESSION_* or 403 PROMOTION_DISPLAY_REQUIRED -> wipe()]
    [*] --> ActiveOnline : coldBoot() [valid hb_display & checkIn 200/304]
    [*] --> DegradedOfflineQrValid : coldBoot() [offline, cachedDeck present, 0 <= offlineElapsedMs < 12h & QR > 60s]
    [*] --> DegradedOfflineQrExpired : coldBoot() [offline, cachedDeck present, offlineElapsedMs < 12h & QR <= 60s or backward clock jump]
    [*] --> OfflineCutoffWiped : coldBoot() [offline, offlineElapsedMs >= 12h -> wipe()]

    Unpaired --> ActiveOnline : pairingClaimed() + firstCheckInSuccess()

    ActiveOnline --> ActiveOnline : checkIn200or304() / 403_FORBIDDEN_SCOPE [log only, no wipe]
    ActiveOnline --> DegradedOfflineQrValid : checkInTransientFailure() [QR remaining > 60s]
    ActiveOnline --> DegradedOfflineQrExpired : checkInTransientFailure() [QR remaining <= 60s]

    DegradedOfflineQrValid --> ActiveOnline : backoffCheckIn200or304()
    DegradedOfflineQrValid --> DegradedOfflineQrValid : backoffFailure() [elapsed < 12h & QR > 60s]
    DegradedOfflineQrValid --> DegradedOfflineQrExpired : qrWatchdogTick() [QR remaining <= 60s]
    DegradedOfflineQrValid --> OfflineCutoffWiped : offlineWatchdogTick() [elapsed >= 12h -> wipe()]

    DegradedOfflineQrExpired --> ActiveOnline : backoffCheckIn200or304()
    DegradedOfflineQrExpired --> DegradedOfflineQrExpired : backoffFailure() [elapsed < 12h]
    DegradedOfflineQrExpired --> OfflineCutoffWiped : offlineWatchdogTick() [elapsed >= 12h -> wipe()]

    OfflineCutoffWiped --> ActiveOnline : backoffCheckIn200() [repopulate cache]
    OfflineCutoffWiped --> OfflineCutoffWiped : backoffFailure()

    ActiveOnline --> Unpaired : 401_DISPLAY_SESSION_* / 403_PROMOTION_DISPLAY_REQUIRED [wipe()]
    DegradedOfflineQrValid --> Unpaired : 401_DISPLAY_SESSION_* / 403_PROMOTION_DISPLAY_REQUIRED [wipe()]
    DegradedOfflineQrExpired --> Unpaired : 401_DISPLAY_SESSION_* / 403_PROMOTION_DISPLAY_REQUIRED [wipe()]
    OfflineCutoffWiped --> Unpaired : 401_DISPLAY_SESSION_* / 403_PROMOTION_DISPLAY_REQUIRED [wipe()]
```

## Transition Rules

### Transition Rules: Cocktail Override & Deck Eligibility (State Machine 1)

| From | To | Trigger | Guard Condition |
| :--- | :--- | :--- | :--- |
| `[*]` | `DefaultIneligible` | `createCocktail()` | New Cocktail persisted in `DOM-003`; initially lacks Hero Photo or is un-Makeable (or transitions immediately to `DefaultEligible` if Makeable with a Hero Photo). |
| `DefaultIneligible` | `DefaultEligible` | `becomeMakeableAndHasHero()` | `DOM-004` `isMakeable == true` AND `DOM-003` `heroPhotoId IS NOT NULL` AND no override row exists. |
| `DefaultEligible` | `DefaultIneligible` | `loseStockOrLastPhoto()` | `isMakeable == false` OR last Cocktail Photo deleted (`heroPhotoId IS NULL`). |
| `DefaultEligible` / `DefaultIneligible` | `PinnedEligible` / `PinnedIneligible` | `setOverride(pinned)` | Caller is `COHOST_BROWSER` or `write`+ `API Token`; `cocktailId` is not also in `excludedCocktailIds` (`REV-002 [D2]`); persists `overrideType = 'pinned'` with `pinOrder >= 0`. Target state reflects live `isMakeable && heroPhotoId != null`. |
| `PinnedEligible` | `PinnedIneligible` | `loseStockOrLastPhoto()` | `isMakeable == false` OR `heroPhotoId IS NULL`; `pinned` row and `pinOrder` remain persisted; Cocktail omitted from `PromotionDeck.slides` and listed in `ineligiblePinnedCocktails`. |
| `PinnedIneligible` | `PinnedEligible` | `becomeMakeableAndHasHero()` | `isMakeable == true` AND `heroPhotoId IS NOT NULL`; Cocktail automatically resumes at its `pinOrder` position on next deck assembly. |
| Any non-`Excluded` | `Excluded` | `setOverride(excluded)` | Caller is `COHOST_BROWSER` or `write`+ `API Token`; `cocktailId` is not also in `pinnedCocktailIds`; atomically replaces any existing `pinned` override with `overrideType = 'excluded'` and `pinOrder = null`. |
| `Excluded` | `PinnedEligible` / `PinnedIneligible` | `setOverride(pinned)` | Caller is `COHOST_BROWSER` or `write`+ `API Token`; atomically replaces `excluded` row with `pinned` and `pinOrder >= 0` (mutually exclusive, never dual-state). |
| `Pinned*` / `Excluded` | `DefaultEligible` / `DefaultIneligible` | `clearOverride()` | `cocktailId` omitted from both `pinnedCocktailIds` and `excludedCocktailIds` in `PUT /api/v1/promotion/settings`; override row deleted. |
| Any state | `[*]` | `deleteCocktail()` | `COHOST_BROWSER` or `admin` `API Token` hard-deletes Cocktail (`DOM-003`); `ON DELETE CASCADE` removes `promotion_cocktail_overrides` row automatically. |

### Transition Rules: Display Client Runtime & Offline Resilience (State Machine 2)

| From | To | Trigger | Guard Condition |
| :--- | :--- | :--- | :--- |
| `[*]` | `Unpaired` | `coldBoot()` | Initial check-in returns `401 DISPLAY_SESSION_*` or `403 PROMOTION_DISPLAY_REQUIRED` (browser without `hb_display`, including Co-Host/Guest Pass sessions), or cold start with no cached deck and server reports unpaired; executes `wipe()` on any stale local cache and renders Pairing Code/QR with zero Cocktail data. |
| `[*]` | `DegradedOfflineQrValid` / `DegradedOfflineQrExpired` | `coldBoot()` | Network unreachable at boot, `cachedDeck` present, and `offlineElapsedMs = Date.now() - lastCheckInClientEpochMs` is `< 43_200_000 ms` (`12 hours`). Enters `DegradedOfflineQrValid` if `offlineElapsedMs >= 0` AND `qrTokenRemainingAtCheckInMs - offlineElapsedMs > 60_000` (initializing in-memory `performance.now()` tracking from the remaining budget); enters `DegradedOfflineQrExpired` if `Date.now() < lastCheckInClientEpochMs` (conservative backward-clock-jump guard) or `qrTokenRemainingAtCheckInMs - offlineElapsedMs <= 60_000`. |
| `[*]` | `OfflineCutoffWiped` | `coldBoot()` | Network unreachable at boot and `offlineElapsedMs = Date.now() - lastCheckInClientEpochMs >= 43_200_000 ms` (`12 hours`); client executes `wipe()` **before** rendering any slide. |
| `Unpaired` | `ActiveOnline` | `pairingClaimed()` + `firstCheckInSuccess()` | Co-Host or `admin` `API Token` approved Pairing Code (`CTR-002`), display claimed `hb_display` cookie, and `GET /api/v1/promotion/deck` returned `200 OK`. |
| `ActiveOnline` | `ActiveOnline` | `checkIn200or304()` | `200 OK` or `304 Not Modified` received; resets backoff to `30s ± 3s`, captures fresh in-memory `lastSuccessfulCheckInMonotonicMs = performance.now()`, persists `lastCheckInClientEpochMs = Date.now()` and `qrTokenRemainingAtCheckInMs` in `IndexedDB`; swaps `pendingDeck` at next slide transition (or immediately if current slide/comment became ineligible or moderated). |
| `ActiveOnline` | `ActiveOnline` | `403_FORBIDDEN_SCOPE` | Server returned `403 FORBIDDEN_SCOPE` (valid `hb_display` hit wrong endpoint, `REV-002 [D5]`); log diagnostic warning, **do NOT wipe cache**, keep rotating normally. |
| `ActiveOnline` | `DegradedOfflineQrValid` | `checkInTransientFailure()` | Network error, `10s` timeout, `429 RATE_LIMITED`, or `5xx` error while `qrTokenRemainingAtCheckInMs - monotonicElapsedMs > 60_000`; start backoff `15s → 30s → 60s → 120s` with zero blocking modals. |
| `DegradedOfflineQrValid` | `DegradedOfflineQrExpired` | `qrWatchdogTick()` | `5s` watchdog or slide transition observes `monotonicElapsedMs >= qrTokenRemainingAtCheckInMs - 60_000` (`60s` safety buffer) while `elapsed < 12h`; immediately stops rendering QR code and shows `"Ask a host for the House Code"` + subtle `"Reconnecting..."` indicator. |
| `DegradedOfflineQrValid` / `DegradedOfflineQrExpired` | `OfflineCutoffWiped` | `offlineWatchdogTick()` | `monotonicElapsedMs >= 43_200_000` (or `offlineElapsedMs >= 43_200_000` after reload, `12 hours`); executes `wipe()` (`IndexedDB`, Cache API, in-memory deck, `URL.revokeObjectURL`) and renders zero-data `"Reconnecting..."` standby screen while continuing `120s` polling. |
| `DegradedOfflineQrValid` / `DegradedOfflineQrExpired` / `OfflineCutoffWiped` | `ActiveOnline` | `backoffCheckIn200or304()` | Connectivity restored and server accepts `hb_display` (`200 OK` or `304 Not Modified` when cache intact; `200 OK` after `OfflineCutoffWiped` because `If-None-Match` is omitted after wipe); resets backoff to `30s ± 3s`, refreshes in-memory monotonic and persisted `lastCheckInClientEpochMs` anchors, and restores live QR codes. |
| `ActiveOnline` / `Degraded*` / `OfflineCutoffWiped` | `Unpaired` | `401_DISPLAY_SESSION_*` / `403_PROMOTION_DISPLAY_REQUIRED` | Server returns `401` (`DISPLAY_SESSION_REVOKED`, `DISPLAY_SESSION_EXPIRED`, or `DISPLAY_SESSION_INVALID`) or `403 PROMOTION_DISPLAY_REQUIRED` (`REV-002 [D5]`, `NFR-001`); stops backoff immediately, executes full `wipe()`, and renders the unpaired Pairing Code/QR screen with zero Cocktail data. |
