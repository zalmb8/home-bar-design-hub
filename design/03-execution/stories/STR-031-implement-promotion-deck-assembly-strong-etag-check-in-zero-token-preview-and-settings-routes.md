---
id: STR-031
type: str
title: "Implement Promotion Deck Assembly, Strong ETag Check-In, Zero-Token Preview, and Settings Routes"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-24
repos: [home-bar-app]
links:
  parent: [EPC-006]
  implements: [CMP-004, CTR-006, DOM-006]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-006]
  informed_by: [RFC-001]
---

# STR-031: Implement Promotion Deck Assembly, Strong ETag Check-In, Zero-Token Preview, and Settings Routes

## Goal

Implement the server-side Promotion Mode engine (`src/modules/promotion/deck-service.ts`) and all four `CTR-006` external HTTP endpoints (`GET /api/v1/promotion/deck`, `GET /api/v1/promotion/preview`, `GET /api/v1/promotion/settings`, and `PUT /api/v1/promotion/settings`) with display-only `1350s`-bucketed Rolling QR Token minting, deterministic strong `ETag`/`304 Not Modified` check-ins, zero-token Co-Host previews, atomic mutually exclusive settings updates with optional optimistic concurrency, and OpenAPI 3.1 registration.

## Scope

**In Scope:**

- Core service module `home-bar-app:src/modules/promotion/deck-service.ts` implementing:
  - Authoritative Promotion Deck assembly composing `CTR-003` (`listMakeableCocktailsWithHeroAndKeyIngredients`), `CTR-005` (`getAggregateRatings`, `getEligibleHighRaterComments`), and `CTR-002` (`mintRollingQrTokensForDeck`, strictly on `GET /api/v1/promotion/deck`).
  - Deterministic strong `ETag` (`deckVersion = "deck-<sha256-16hex>"`) hashing `(accessEpoch, bucketId)`, `rotationSettings`, ordered slides, Hero Photo IDs, aggregate ratings, and High-Rater Comments (including `updatedAt`).
  - Zero-token Co-Host deck preview assembly (`qrTokenExpiresAt: null`, `standbyQrUrl: null`, every slide's `qrUrl: null`, `thumbUrl` added, `eligibleCount`, `excludedCount`, `ineligiblePinnedCocktails`).
  - Settings `GET` and atomic transactional `PUT` enforcing `[5, 60]` / `[3, 20]` bounds, `<= 500` ID array caps, zero duplicates, strict `pinnedCocktailIds ∩ excludedCocktailIds === ∅` mutual exclusion (`422 VALIDATION_ERROR`), cocktail existence verification (`422 VALIDATION_ERROR`), atomic last-write-wins default, and optional `If-Match` / `expectedUpdatedAt` optimistic concurrency (`409 CONFLICT`).
  - Injectable cross-module dependencies (defaulting to live `CTR-002`/`CTR-003`/`CTR-005` modules) for isolated unit/integration tests.
- Next.js App Router Route Handlers:
  - `home-bar-app:src/app/api/v1/promotion/deck/route.ts` (`GET`)
  - `home-bar-app:src/app/api/v1/promotion/preview/route.ts` (`GET`)
  - `home-bar-app:src/app/api/v1/promotion/settings/route.ts` (`GET`, `PUT`)
- OpenAPI 3.1.0 registration of all four operations, Zod schemas, security schemes, Hard Ban 2 annotations, and error envelopes through `STR-003`'s registry, appended to `home-bar-app:src/lib/openapi/manifest.ts`.

**Out of Scope:**

- Drizzle schema definitions and `CTR-006` in-process projections for `CMP-005` (owned by `STR-030`).
- Display pairing, listing, revocation, and local-unpair routes (`/api/v1/promotion/pairings*`, `/api/v1/promotion/displays*`, owned by `CMP-001` in `STR-010`).
- `authenticateRequest` middleware, multi-cookie precedence, rate-limit buckets, and `mintRollingQrTokensForDeck` implementation (owned by `CMP-001` in `STR-007` and `STR-009`).
- Browser Display Client offline cache/polling engine and UI pages (owned by `STR-032`, `STR-033`, and `STR-034`).

## Story Dependencies

`STR-003` (errors, headers, OpenAPI manifest), `STR-007` (`mintRollingQrTokensForDeck`), `STR-009` (`authenticateRequest`, `RoutePolicy`), `STR-019` (`CTR-003`), `STR-026` (`CTR-005`), `STR-030` (schema and `CTR-006`).

## Target Files / Modules

- `home-bar-app:src/modules/promotion/deck-service.ts` — Zod schemas, settings `GET`/atomic `PUT`, deterministic Promotion Deck & Preview assembly, strong `ETag` (`deckVersion`) computation, and `If-None-Match` matcher.
- `home-bar-app:src/app/api/v1/promotion/deck/route.ts` — `GET /api/v1/promotion/deck` (`DISPLAY_SESSION` check-in & conditional `304`) + OpenAPI registration.
- `home-bar-app:src/app/api/v1/promotion/preview/route.ts` — `GET /api/v1/promotion/preview` (`COHOST_BROWSER` zero-token preview) + OpenAPI registration.
- `home-bar-app:src/app/api/v1/promotion/settings/route.ts` — `GET` & `PUT /api/v1/promotion/settings` (`COHOST_BROWSER` or `API_TOKEN` `read`/`write`+) + OpenAPI registration.

- `home-bar-app:src/lib/openapi/manifest.ts` — Append all four route registrations.

## Implementation Details

1. **Exact `authenticateRequest` Route Policies (`CTR-002`, `CTR-006`, `STR-009`, `REV-009 [G1]`, `[G3]`):**
   - **`GET /api/v1/promotion/deck`:**
     ```ts
     const DECK_ROUTE_POLICY = {
       allowedPrincipals: ["DISPLAY_SESSION"],
       hardBanReason: "PROMOTION_MODE_FORBIDDEN",
       isPromotionRoute: true,
       isCheckIn: true,
       rateLimitBucket: "promotion_checkin", // 10 req/min per displaySessionId (STR-009)
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
     - Evaluates `hb_display` exclusively (`401 DISPLAY_SESSION_INVALID | DISPLAY_SESSION_REVOKED | DISPLAY_SESSION_EXPIRED` against `COALESCE(last_check_in_at, created_at) > 30 days` clearing `hb_display`; `403 PROMOTION_DISPLAY_REQUIRED` for non-display browser holding `hb_identity` or `hb_guest_pass`; `403 API_TOKEN_ACTION_FORBIDDEN` with `details: { reason: "PROMOTION_MODE_FORBIDDEN" }` for any `API_TOKEN` including `admin`, Hard Ban 2).
     - `isCheckIn: true` triggers `STR-009`'s `15-minute` write-throttled `promotion_display_sessions.last_check_in_at` update on both `200 OK` and `304 Not Modified` (`ADR-004` §3.3).
   - **`GET /api/v1/promotion/preview`:**
     ```ts
     const PREVIEW_ROUTE_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER"],
       hardBanReason: "PROMOTION_MODE_FORBIDDEN",
       isPromotionRoute: false,
       isCoHostOnly: true,
       isCheckIn: false,
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
     - Because `isPromotionRoute: false`, a Co-Host whose browser also carries a paired `hb_display` cookie resolves cleanly as `COHOST_BROWSER` and succeeds (`REV-009 [G1]`). Sole `hb_display` hits auth-before-scope (`401 DISPLAY_SESSION_*` clearing cookie if invalid/revoked/`> 30d` idle, else `403 FORBIDDEN_SCOPE` preserving cookie).
   - **`GET /api/v1/promotion/settings`:**
     ```ts
     const GET_SETTINGS_ROUTE_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER", "API_TOKEN"],
       requiredApiTokenScope: "read",
       isPromotionRoute: false,
       isCoHostOnly: true,
       isCheckIn: false,
       rateLimitBucket: "api_read", // 120 req/min (burst 30) per apiTokenId
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
   - **`PUT /api/v1/promotion/settings`:**
     ```ts
     const PUT_SETTINGS_ROUTE_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER", "API_TOKEN"],
       requiredApiTokenScope: "write",
       isPromotionRoute: false,
       isCoHostOnly: true,
       isCheckIn: false,
       rateLimitBucket: "api_mutation", // 30 req/min (burst 10) per apiTokenId
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
     - Cookie-authenticated `PUT` enforces exact-origin `Origin`/`Referer` CSRF verification via `STR-009`, returning **`400 BAD_REQUEST`** with `details: { reason: "csrf_origin_mismatch" }` on mismatch (never `403 FORBIDDEN_SCOPE`, `REV-009 [G3]`). `read`-scoped `API_TOKEN` receives `403 API_TOKEN_INSUFFICIENT_SCOPE` (`{ requiredScope: "write", actualScope: "read" }`).
   - Forward every `auth.setCookieHeaders` value and `auth.rateLimitHeaders` entry onto outgoing responses.
2. **Deterministic Eligibility, Slide Ordering & Ineligible-Pin Assembly (`src/modules/promotion/deck-service.ts`, `DOM-006`):**
   - Load `promotion_mode_settings` (`id = 1`, via `ensurePromotionModeSettings` or read fallback) and all `promotion_cocktail_overrides` rows, partitioning into `pinnedByCocktailId: Map<string, number>` (sorted by `pinOrder ASC`) and `excludedIds: Set<string>`.
   - Invoke `CTR-003` `listMakeableCocktailsWithHeroAndKeyIngredients({ includeCocktailIds: [...pinnedByCocktailId.keys()] })` (`src/modules/catalog/projections.ts`). Each candidate includes `{ cocktailId, name, description, tags, isMakeable, heroPhoto: { photoId, displayUrl, thumbUrl, width, height } | null, keyIngredients }` (where `CTR-003` guarantees Required `RecipeItem`s ordered by `displayOrder ASC`, pinned `StockedBottle.brandName` else `CanonicalIngredient.name`, deduplicated preserving first occurrence, capped at top `6` per `REV-009 [G2]`).
   - **Strict Eligibility Filter (`DOM-006` Invariant 3):** A candidate enters `slides` iff `c.isMakeable === true && c.heroPhoto !== null && !excludedIds.has(c.cocktailId)`. Pinning NEVER makes an un-Makeable or 0-photo Cocktail eligible.
   - **Deterministic Slide Order (`DOM-006` Invariant 5):**
     - Partition eligible candidates into `pinnedEligible` (`pinnedByCocktailId.has(c.cocktailId)`) and `unpinnedEligible`.
     - Sort `pinnedEligible` by `(pinnedByCocktailId.get(a.cocktailId)! - pinnedByCocktailId.get(b.cocktailId)!) || compareAsciiLower(a.name, b.name) || compareAscii(a.cocktailId, b.cocktailId)`.
     - Sort `unpinnedEligible` by `compareAsciiLower(a.name, b.name) || compareAscii(a.cocktailId, b.cocktailId)`.
     - Final `orderedEligible = [...pinnedEligible, ...unpinnedEligible]`.
   - **Ineligible Pinned Cocktails (`ineligiblePinnedCocktails`, for `/preview` and `GET`/`PUT /settings`):**
     - Iterate `pinnedByCocktailId` entries in `pinOrder ASC` order; for each `cocktailId` found in the `CTR-003` response where `!candidate.isMakeable || candidate.heroPhoto === null`, append `{ cocktailId, name: candidate.name, pinOrder, reasons }` where `reasons` contains `"NOT_MAKEABLE"` (if `!candidate.isMakeable`) and/or `"NO_HERO_PHOTO"` (if `candidate.heroPhoto === null`) in that fixed order.
   - **Reviews & High-Rater Comment Hydration (`CTR-005`):**
     - When `orderedEligible.length > 0`, fetch `getAggregateRatings(eligibleIds)` and `getEligibleHighRaterComments(eligibleIds)` (`src/modules/reviews/projections.ts`) concurrently via `Promise.all`.
     - Map missing keys cleanly to `{ averageRating: null, reviewCount: 0 }` and `[]`, preserving `CTR-005`'s `rating DESC, updatedAt DESC, reviewId ASC` comment order and full `{ reviewId, cocktailId, rating, comment, authorDisplayName, authorAvatarUrl, createdAt, updatedAt }` projection.
     - Fail closed with `503 SERVICE_UNAVAILABLE` (`retryable: true`) if any upstream projection throws a PostgreSQL error.
3. **Display-Only Rolling QR Minting, Strong `ETag` (`deckVersion`) & `304 Not Modified` (`GET /api/v1/promotion/deck`):**
   - **Injectable server clock:** the deck handler in `deck-service.ts` accepts `deps.clock?: () => number` (Unix seconds, default `Math.floor(Date.now() / 1000)`) and passes `nowUnix = clock()` to the minting call, so `VER-006` `T6` controls bucket rollover.
   - Call `CTR-002` `mintRollingQrTokensForDeck(db, authContext, orderedEligible.map((c) => c.cocktailId))` with its `nowUnix` option (`src/modules/access/projections.ts`, `STR-007`). Receives `{ accessEpoch, bucketId, issuedAt, expiresAt, serverTime, standby, byCocktailId }` anchored deterministically to `bucketId = Math.floor(nowUnix / 1350)`, `iat = bucketId * 1350`, `exp = iat + 2700` (`45m` TTL, remaining TTL `[22.5m, 45m]`), with `redeemUrl = "${APP_ORIGIN}/enter/qr?t=<token>"`.
   - Build canonical hash input object (strictly excluding volatile `serverTime`!):
     ```ts
     const etagPayload = {
       accessEpoch: minted.accessEpoch,
       bucketId: minted.bucketId,
       rotationSettings,
       slides: orderedEligible.map((c) => ({
         cocktailId: c.cocktailId,
         name: c.name,
         description: c.description,
         isPinned: pinnedByCocktailId.has(c.cocktailId),
         tags: c.tags,
         keyIngredients: c.keyIngredients,
         heroPhoto: {
           photoId: c.heroPhoto!.photoId,
           displayUrl: c.heroPhoto!.displayUrl,
           width: c.heroPhoto!.width,
           height: c.heroPhoto!.height,
         },
         aggregateRating: ratingsMap.get(c.cocktailId) ?? { averageRating: null, reviewCount: 0 },
         highRaterComments: (commentsMap.get(c.cocktailId) ?? []).map((comment) => ({
           reviewId: comment.reviewId,
           cocktailId: comment.cocktailId,
           rating: comment.rating,
           comment: comment.comment,
           authorDisplayName: comment.authorDisplayName,
           authorAvatarUrl: comment.authorAvatarUrl,
           createdAt: comment.createdAt,
           updatedAt: comment.updatedAt,
         })),
       })),
     };
     ```
   - Compute `deckVersion = "deck-" + sha256Hex(JSON.stringify(etagPayload)).slice(0, 16)` and strong HTTP `etag = \`"\${deckVersion}"\``.
   - Evaluate `If-None-Match` (supporting comma-separated strong ETags and `*`):
     - On match: return **`304 Not Modified`** with empty body and headers `ETag`, `Cache-Control: private, no-cache`, `Vary: Cookie`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`.
     - On miss: return **`200 OK`** JSON matching `CTR-006` verbatim (`deckVersion`, `serverTime: minted.serverTime`, `qrTokenExpiresAt: minted.expiresAt`, `rotationSettings`, `standbyQrUrl: minted.standby.redeemUrl`, `slides` with `heroPhoto` omitting `thumbUrl` and `qrUrl: minted.byCocktailId.get(c.cocktailId)!.redeemUrl`) with identical conditional headers.
4. **Zero-Token Co-Host Deck Preview (`GET /api/v1/promotion/preview`):**
   - Executes the exact same eligibility filter, slide ordering, rating/comment hydration, and `ineligiblePinnedCocktails` computation while **NEVER invoking `mintRollingQrTokensForDeck` or `mintRollingQrToken`**.
   - Returns **`200 OK`** (`Cache-Control: no-store`, `Vary: Cookie`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`) with `{ generatedAt: formatUtcIso(now), qrTokenExpiresAt: null, standbyQrUrl: null, rotationSettings, eligibleCount: slides.length, excludedCount: excludedIds.size, slides, ineligiblePinnedCocktails }` where every slide carries `heroPhoto: { photoId, displayUrl, thumbUrl, width, height }` and `qrUrl: null`.
5. **Settings Read & Atomic Mutually Exclusive `PUT` (`GET` / `PUT /api/v1/promotion/settings`):**
   - **`GET /api/v1/promotion/settings`:** Returns `200 OK` (`Cache-Control: no-store`, `Vary: Authorization, Cookie`, plus `X-RateLimit-*` for `API_TOKEN`) with `{ rotationSettings, pinnedCocktailIds, excludedCocktailIds, ineligiblePinnedCocktails, updatedAt }` where `pinnedCocktailIds` is ordered by `pinOrder ASC` and `excludedCocktailIds` is ordered deterministically by `cocktailId ASC`.
   - **`PUT /api/v1/promotion/settings`:**
     - Parse JSON body (malformed JSON → `400 BAD_REQUEST`).
     - Validate via Zod (failures → `422 VALIDATION_ERROR` with `details.fields`, never silently clamping):
       - `rotationSettings.slideDurationSeconds`: required integer in `[5, 60]`
       - `rotationSettings.rotateCommentsWithinSlide`: required boolean
       - `rotationSettings.commentRotationSeconds`: required integer in `[3, 20]`
       - `pinnedCocktailIds`: required array of `<= 500` UUID strings (`z.string().uuid()`)
       - `excludedCocktailIds`: required array of `<= 500` UUID strings (`z.string().uuid()`)
       - `expectedUpdatedAt`: optional ISO-8601 UTC timestamp string (`z.string().datetime().optional()`)
     - Validate domain invariants (`422 VALIDATION_ERROR` with structured `details.fields`):
       - Reject duplicate UUIDs inside `pinnedCocktailIds` or inside `excludedCocktailIds`.
       - Reject any `cocktailId` present in both `pinnedCocktailIds` and `excludedCocktailIds` (`REV-002 [D2]`).
       - Extract optional concurrency token from `If-Match` header (strip surrounding `"..."`) and/or body `expectedUpdatedAt`; if both are supplied and resolve to different timestamps, return `422 VALIDATION_ERROR`.
     - Execute inside **one PostgreSQL transaction** (`db.transaction`):
       1. Ensure row `id = 1` exists (`ensurePromotionModeSettings(tx)`) and acquire row lock `SELECT * FROM promotion_mode_settings WHERE id = 1 FOR UPDATE`.
       2. If optional `If-Match` / `expectedUpdatedAt` was supplied and `formatUtcIso(currentRow.updatedAt) !== normalizeExpectedUpdatedAt(expectedToken)`: abort transaction and throw **`409 CONFLICT`** (`details: { currentUpdatedAt: formatUtcIso(currentRow.updatedAt) }`, `retryable: false`).
       3. Verify every UUID in `allIds = [...pinnedCocktailIds, ...excludedCocktailIds]` exists through `CTR-003` `listMakeableCocktailsWithHeroAndKeyIngredients({ includeCocktailIds: allIds }, tx)`, which returns every requested Cocktail that exists (never query `cocktails` directly). If any requested ID is absent from the result, abort the transaction and throw **`422 VALIDATION_ERROR`** with one `{ field, code: "unknown_cocktail", message }` entry per unknown ID in `details.fields`.
       4. Update `promotion_mode_settings` (`slide_duration_seconds`, `rotate_comments_within_slide`, `comment_rotation_seconds`) with `updated_at = date_trunc('second', GREATEST(NOW(), updated_at + INTERVAL '1 second'))`, `RETURNING updated_at`. `formatUtcIso` drops sub-second digits, so this guarantees that consecutive saves, even within one second, always produce distinct `If-Match` / `expectedUpdatedAt` tokens.
       5. Execute `DELETE FROM promotion_cocktail_overrides` and bulk-insert all `pinned` rows (`pin_order = index`, `0..N-1`) and `excluded` rows (`pin_order = null`) with `updated_at` set to the value returned in step 4.
     - After commit, assemble `ineligiblePinnedCocktails` and return `200 OK` with `{ rotationSettings, pinnedCocktailIds, excludedCocktailIds, ineligiblePinnedCocktails, updatedAt: formatUtcIso(returnedUpdatedAt) }`.
6. **OpenAPI 3.1.0 Registration (`src/lib/openapi/manifest.ts`):**
   - Register `GET /api/v1/promotion/deck`, `GET /api/v1/promotion/preview`, `GET /api/v1/promotion/settings`, and `PUT /api/v1/promotion/settings` through `STR-003`'s registry and append all four to `src/lib/openapi/manifest.ts`, with complete request/response Zod schemas, `DisplaySessionCookie` / `CoHostCookie` / `BearerAuth` security annotations, Hard Ban 2 notes on `deck` & `preview`, and `400`/`401`/`403`/`409`/`422`/`429`/`503` envelopes.

## Acceptance Criteria

- [ ] `GET /api/v1/promotion/deck` returns `200 OK` exclusively for active `DISPLAY_SESSION` (`hb_display`), with strong `ETag`, `Cache-Control: private, no-cache`, `Vary: Cookie`, `/enter/qr?t=<token>` URLs anchored to `1350s` buckets, and `304 Not Modified` on unchanged `If-None-Match` while still triggering `15m`-throttled `last_check_in_at` updates.
- [ ] `GET /api/v1/promotion/deck` `ETag` changes immediately (returning `200 OK`) upon stock toggle, Hero Photo change, override/rotation update, High-Rater Comment edit (`updatedAt`)/hide/delete, House Code rotation (`accessEpoch++`), or `1350s` bucket boundary rollover.
- [ ] `GET /api/v1/promotion/deck` enforces exact auth-before-scope and Hard Ban 2 outcomes: `401 DISPLAY_SESSION_REVOKED | DISPLAY_SESSION_EXPIRED | DISPLAY_SESSION_INVALID` (against `COALESCE(last_check_in_at, created_at) > 30d`, clearing `hb_display`), `403 PROMOTION_DISPLAY_REQUIRED` for non-display browsers, `403 API_TOKEN_ACTION_FORBIDDEN` (`PROMOTION_MODE_FORBIDDEN`) for any `API_TOKEN`, and `429 RATE_LIMITED` (`Retry-After`) above `10 req/min`.
- [ ] `GET /api/v1/promotion/preview` succeeds (`200 OK`) for `COHOST_BROWSER` (including when paired with `hb_display`), returns identical slide order plus `thumbUrl`, `eligibleCount`, `excludedCount`, and `ineligiblePinnedCocktails`, and mints **zero** Rolling QR Tokens (`qrTokenExpiresAt: null`, `standbyQrUrl: null`, every `slide.qrUrl: null`).
- [ ] `GET` / `PUT /api/v1/promotion/settings` enforce `COHOST_BROWSER` / `API_TOKEN` (`read` / `write`+), reject overlap/duplicates/out-of-bounds/`> 500` IDs/unknown Cocktails with `422 VALIDATION_ERROR`, enforce `400 BAD_REQUEST` (`csrf_origin_mismatch`) on cookie CSRF mismatch, apply atomic last-write-wins by default, return `409 CONFLICT` (`details: { currentUpdatedAt }`) on stale `If-Match` / `expectedUpdatedAt`, and preserve saved pin intent for ineligible Cocktails.
- [ ] `GET /api/v1/openapi.json` publishes all four `CTR-006` routes with accurate schemas and security requirements.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `0` eligible Cocktails (none Makeable with Hero Photo, or all excluded) | `GET /api/v1/promotion/deck` returns `200 OK` with `slides: []` and valid `standbyQrUrl`; `GET /api/v1/promotion/preview` returns `200 OK` with `slides: []`, `eligibleCount: 0`, `standbyQrUrl: null`. |
| Cocktail has `0` visible Reviews or `0` High-Rater Comments | `aggregateRating` is `{ averageRating: null, reviewCount: 0 }`; `highRaterComments` is `[]`. |
| Same `cocktailId` submitted in both `pinnedCocktailIds` and `excludedCocktailIds` | Atomic rejection with `422 VALIDATION_ERROR` (`details.fields`); zero rows mutated (`REV-002 [D2]`). |
| `pinnedCocktailIds` or `excludedCocktailIds` contains `501` items or duplicate UUIDs | Rejected fast at validation with `422 VALIDATION_ERROR`; zero DB writes. |
| `slideDurationSeconds: 4` or `61`, or `commentRotationSeconds: 2` or `21` | Rejected with `422 VALIDATION_ERROR` (never silently clamped). |
| Stale `If-Match` header or `expectedUpdatedAt` on `PUT /api/v1/promotion/settings` | Transaction aborts with `409 CONFLICT` and `details: { currentUpdatedAt }` (`retryable: false`). |
| Cookie-authenticated `PUT /api/v1/promotion/settings` fails `Origin`/`Referer` check | Rejected with `400 BAD_REQUEST` (`details: { reason: "csrf_origin_mismatch" }`; never `403 FORBIDDEN_SCOPE`). |
| Sole active `hb_display` calls `GET /api/v1/promotion/preview` or `/settings` | Returns `403 FORBIDDEN_SCOPE` preserving `hb_display` (revoked/expired `hb_display` returns `401 DISPLAY_SESSION_*` first). |
| Co-Host browser paired with `hb_display` calls `preview` or `settings` vs. `deck` | `preview` and `settings` (`isPromotionRoute: false`) resolve as `COHOST_BROWSER` and succeed; `deck` (`isPromotionRoute: true`) evaluates `hb_display` exclusively. |
| PostgreSQL error during deck assembly or settings `PUT` | Transaction rolls back cleanly; returns `503 SERVICE_UNAVAILABLE` (`retryable: true`). |
| Calling `listMakeableCocktailsWithHeroAndKeyIngredients` *(routed from `STR-019` review `SEC-N2`)* | Authorize every request before calling projections, and never populate `includeCocktailIds` from untrusted guest or display input. |
| Same-second Review edit ETag invalidation *(routed from `VER-005` audit `DI-N1`)* | `CTR-005` `getEligibleHighRaterComments` formats `updatedAt` at 1-second UTC precision (`formatUtcIso`); keep `rating` and `comment` inside `etagPayload.slides[].highRaterComments` (as specified above) so two edits within the same second still invalidate the strong `ETag`, and include a same-second edit test. |
| High-Rater Comment payload size per Cocktail *(routed from `STR-026` review `RES-N2`)* | `getEligibleHighRaterComments` has no per-Cocktail cap; check overall deck payload size in deck assembly and consider a cap if needed. |
| `ensurePromotionModeSettings` transaction isolation *(routed from `STR-030` review `DI-N1`)* | `ensurePromotionModeSettings` raises SQLSTATE `40001` under `REPEATABLE READ` if another session writes row `id = 1`; keep the settings `PUT` transaction at default `READ COMMITTED` or retry on `40001`. |

## Verification

- Verified by `VER-006` (`home-bar-app:tests/promotion/deck-preview-settings.integration.test.ts`, Cases `T4`–`T11`) executed via `DATABASE_URL="$TEST_DATABASE_URL" npm run test:integration -- tests/promotion/deck-preview-settings.integration.test.ts` in `home-bar-app`.
