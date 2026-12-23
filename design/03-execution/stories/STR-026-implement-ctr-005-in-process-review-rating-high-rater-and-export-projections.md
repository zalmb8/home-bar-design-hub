---
id: STR-026
type: str
title: "Implement CTR-005 In-Process Review, Rating, High-Rater, and Export Projections"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-005]
  implements: [CMP-003, CTR-005, DOM-005]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-003, ADR-004]
  verified_by: [VER-005]
  informed_by: [RFC-001]
---

# STR-026: Implement CTR-005 In-Process Review, Rating, High-Rater, and Export Projections

## Goal

Implement all seven typed `CTR-005` in-process TypeScript read and export projections in `home-bar-app:src/modules/reviews/projections.ts`, providing live PostgreSQL **Aggregate Ratings**, deterministic paginated `visible` Reviews for Cocktail detail SSR, Cocktail total Review counts, user Review/hide counts for Step-2 guest purge, Promotion Mode **High-Rater Comments** (with both `createdAt` and `updatedAt`), gated avatar visibility lookups, and allowlisted portable backup export projections consumed by `CMP-001`, `CMP-002`, `CMP-004`, and `CMP-005`.

## Scope

**In Scope:**

- All 12 canonical `CTR-005` TypeScript interfaces exported verbatim from `home-bar-app:src/modules/reviews/projections.ts`: `AggregateRating`, `ReviewAuthorSummary`, `VisibleReviewItem`, `ViewerReview`, `ListVisibleReviewsOptions`, `VisibleReviewsPage`, `UserReviewAndHideCounts`, `HighRaterComment`, `AvatarReviewVisibility`, `ExportedReview`, `ExportedReviewHide`, and `ReviewsExportProjection`.
- All 7 canonical `CTR-005` projection functions:
  1. `getAggregateRatings(cocktailIds, txOrDb?)`
  2. `listVisibleReviews(cocktailId, opts, txOrDb?)`
  3. `getCocktailTotalReviewCount(txOrDb, cocktailId)`
  4. `getUserReviewAndHideCounts(txOrDb, userId)`
  5. `getEligibleHighRaterComments(cocktailIds, txOrDb?)`
  6. `getAvatarReviewVisibility(userId, txOrDb?)`
  7. `getReviewsExportProjection(txOrDb?)`
- Shared conversion helpers (`halfStarsToRating`, `buildGatedAvatarUrl`) using `formatUtcIso` from `src/lib/http/headers.ts` (`STR-003`) and `getUserProfilesPublic` from `src/modules/access/projections.ts` (`STR-007`) so `CMP-003` never selects `user_profiles.verified_email`.

**Out of Scope:**

- HTTP Route Handlers and write/moderation mutations (`STR-027` and `STR-028`).
- `getUserProfilesPublic` implementation (`EPC-002` / `STR-007`), `CTR-007` binary avatar streaming (`EPC-003` / `STR-016`), `.tar.gz` archive streaming (`EPC-003` / `STR-017`), Catalog Viewer routes (`EPC-004`), and Promotion Deck assembly (`EPC-006`).
- Any in-memory TTL caching of Reviews, Aggregate Ratings, or High-Rater Comments (`CMP-003` holds zero mutable domain cache so moderation and edits take effect immediately and propagate to displays within `<= 60s` per `NFR-003`).

## Target Files / Modules

- `home-bar-app:src/modules/reviews/projections.ts` — All 12 `CTR-005` TypeScript projection interfaces, `halfStarsToRating` / `buildGatedAvatarUrl` helpers, and all 7 typed in-process PostgreSQL projection functions consumed by `CMP-001`, `CMP-002`, `CMP-003`, `CMP-004`, and `CMP-005`.

## Implementation Details

1. **Exact Exported Interfaces & Helpers (`CTR-005` Lines 61–158):**
   - Export `AggregateRating`, `ReviewAuthorSummary`, `VisibleReviewItem`, `ViewerReview`, `ListVisibleReviewsOptions`, `VisibleReviewsPage`, `UserReviewAndHideCounts`, `HighRaterComment`, `AvatarReviewVisibility`, `ExportedReview`, `ExportedReviewHide`, and `ReviewsExportProjection` with field names and nullability matching `CTR-005` verbatim.
   - `halfStarsToRating(ratingHalfStars: number): number`: returns `ratingHalfStars / 2` (exact IEEE-754 half-star decimal for all integers `2..10`: `1.0`, `1.5`, …, `5.0`).
   - `buildGatedAvatarUrl(userId: string, avatarHash16: string | null): string | null`: returns ``avatarHash16 ? `/api/v1/media/avatars/${userId}/${avatarHash16}` : null`` (`ADR-003`; NEVER raw `googleusercontent.com` URLs).
   - Format all timestamps strictly via `formatUtcIso(date)` (`YYYY-MM-DDTHH:MM:SSZ` from `src/lib/http/headers.ts`).
   - Hydrate reviewer `displayName` and `avatarHash16` strictly via `CTR-002` `getUserProfilesPublic(authorUserIds, txOrDb)`, passing the caller's executor so no second pool connection is taken (`src/modules/access/projections.ts`, falling back defensively to `{ displayName: "Bar Guest", avatarHash16: null }` only if a test double omits a row), guaranteeing zero SQL selection or exposure of `verified_email` (`NFR-001`).
2. **`getAggregateRatings(cocktailIds: string[], txOrDb: DbExecutor = db): Promise<Map<string, AggregateRating>>` (`CMP-002`, `CMP-004`):**
   - Deduplicate `cocktailIds`. If empty, return `new Map()` without executing a query.
   - Initialize `result = new Map<string, AggregateRating>()` populating `{ averageRating: null, reviewCount: 0 }` for **every** requested `cocktailId` so unrated Cocktails always receive an explicit zero entry (`CTR-005`, `DOM-005` Invariant 7).
   - Execute one indexed SQL aggregation over `reviews` using `idx_reviews_cocktail_visible`:
     ```sql
     SELECT
       cocktail_id,
       ROUND(AVG(rating_half_stars::numeric / 2.0), 1)::float8 AS average_rating,
       COUNT(*)::int AS review_count
     FROM reviews
     WHERE visibility = 'visible'
       AND cocktail_id = ANY($1::uuid[])
     GROUP BY cocktail_id
     ```
   - PostgreSQL `ROUND(numeric, 1)` performs exact half-up rounding for positive star ratings (e.g., `(4.5 + 4.0) / 2 = 4.25 -> 4.3`, `(3.5 + 4.0) / 2 = 3.75 -> 3.8`). Co-Host and Bar Guest Reviews are weighted identically, zero minimum count applies, and `visibility = 'hidden'` Reviews are strictly excluded.
3. **`listVisibleReviews(cocktailId: string, opts: ListVisibleReviewsOptions, txOrDb: DbExecutor = db): Promise<VisibleReviewsPage>` (`CMP-002`, `STR-027`, `STR-029`):**
   - Compute live `aggregate` via `getAggregateRatings([cocktailId], txOrDb)` (`const aggregate = aggMap.get(cocktailId) ?? { averageRating: null, reviewCount: 0 }`; `total = aggregate.reviewCount`).
   - Map `opts.sort` deterministically, ALWAYS appending secondary tie-breaker **`id ASC`** so `offset` pagination never skips or duplicates rows (`CTR-005`, `DOM-005`):
     - `"-updatedAt"` → `ORDER BY updated_at DESC, id ASC`
     - `"updatedAt"` → `ORDER BY updated_at ASC, id ASC`
     - `"-rating"` → `ORDER BY rating_half_stars DESC, id ASC`
     - `"rating"` → `ORDER BY rating_half_stars ASC, id ASC`
   - Query `reviews` where `cocktail_id = $cocktailId AND visibility = 'visible'` with `LIMIT opts.limit OFFSET opts.offset`.
   - Batch-hydrate distinct `authorUserId`s via `getUserProfilesPublic(...)` and map each row to `VisibleReviewItem` (`{ id, cocktailId, author: { userId, displayName, avatarUrl }, rating, comment, createdAt, updatedAt }`).
   - If `opts.viewerUserId` is a non-empty string: query `reviews` for `(cocktail_id = $cocktailId, author_user_id = $viewerUserId)` (regardless of `visibility`, so a moderated author's Review Form still prefills for edit/self-delete) and map strictly to `ViewerReview` (`{ id, rating, comment, visibility, createdAt, updatedAt }` — NEVER exposing internal `review_hides.reason` or other users' hidden Reviews). When `opts.viewerUserId` is `null`/`undefined`, set `viewerReview = null`.
   - Return `{ cocktailId, aggregate, viewerReview, items, pagination: { limit: opts.limit, offset: opts.offset, total, hasMore: opts.offset + items.length < total } }`.
4. **`getCocktailTotalReviewCount(txOrDb: DbExecutor, cocktailId: string): Promise<number>` (`CMP-002` / `CTR-004`):**
   - Execute `SELECT COUNT(*)::int AS total FROM reviews WHERE cocktail_id = $cocktailId` inside the caller's `txOrDb` (counting **both** `visible` and `hidden` Reviews for `CMP-002`'s `FOR UPDATE` Cocktail deletion `?confirmDeleteReviews=true` / `?expectedReviewCount=<n>` guard per `REV-006 [G3]`).
5. **`getUserReviewAndHideCounts(txOrDb: DbExecutor, userId: string): Promise<UserReviewAndHideCounts>` (`CMP-001` / `STR-011`):**
   - Execute inside the caller's `txOrDb` (`STR-011`'s `SELECT ... FOR UPDATE` guest purge transaction):
     ```sql
     SELECT
       (SELECT COUNT(*)::int FROM reviews WHERE author_user_id = $1) AS remaining_reviews,
       (SELECT COUNT(*)::int FROM review_hides WHERE author_user_id = $1) AS retained_hides
     ```
   - Return `{ remainingReviews, retainedHides }` matching `CTR-002` / `STR-011`'s `409 REFERENCE_CONFLICT` `details` fields verbatim.
6. **`getEligibleHighRaterComments(cocktailIds: string[], txOrDb: DbExecutor = db): Promise<Map<string, HighRaterComment[]>>` (`CMP-004` / `CTR-006`):**
   - Deduplicate `cocktailIds`. If empty, return `new Map()` without executing a query.
   - Initialize every requested `cocktailId` to `[]` in the returned `Map`.
   - Query `reviews` with the exact `DOM-005` predicate and deterministic ordering:
     ```sql
     SELECT id, cocktail_id, author_user_id, rating_half_stars, comment, created_at, updated_at
     FROM reviews
     WHERE cocktail_id = ANY($1::uuid[])
       AND visibility = 'visible'
       AND rating_half_stars >= 8
       AND comment IS NOT NULL
       AND char_length(btrim(comment)) > 0
     ORDER BY rating_half_stars DESC, updated_at DESC, id ASC
     ```
   - Batch-hydrate authors via `getUserProfilesPublic(...)` and map each row to `HighRaterComment` containing **both** `createdAt` (for slide display) and `updatedAt` (for `ADR-004` strong `ETag` invalidation on comment edits), plus `authorDisplayName` and gated `authorAvatarUrl` (`/api/v1/media/avatars/{userId}/{avatarHash16}` or `null`).
7. **`getAvatarReviewVisibility(userId: string, txOrDb: DbExecutor = db): Promise<AvatarReviewVisibility>` (`CMP-005` / `STR-016`):**
   - Query `reviews` for `author_user_id = $userId AND visibility = 'visible'` selecting `cocktail_id`, `rating_half_stars`, and `comment`:
     - `hasVisibleReview = rows.length > 0` (authorizes `GUEST_PASS` and `API_TOKEN (read | write)` avatar requests in `STR-016`).
     - `eligibleHighRaterCocktailIds`: deduplicated list of `cocktail_id` values sorted lexicographically `ASC` where `ratingHalfStars >= 8 && comment !== null && comment.trim().length > 0` (authorizes `DISPLAY_SESSION` High-Rater avatar requests in `STR-016`).
   - Return `{ hasVisibleReview, eligibleHighRaterCocktailIds }`.
8. **`getReviewsExportProjection(txOrDb: DbExecutor = db): Promise<ReviewsExportProjection>` (`CMP-005` / `STR-017`):**
   - Designed to execute inside `STR-017`'s `REPEATABLE READ READ ONLY` snapshot transaction (`txOrDb`).
   - Query all `reviews` (both `visible` and `hidden`) ordered deterministically by `id ASC` and map using an explicit allowlist:
     - `{ id, cocktailId, authorUserId, rating: halfStarsToRating(r.ratingHalfStars), comment: r.comment, visibility: r.visibility, createdAt: formatUtcIso(r.createdAt), updatedAt: formatUtcIso(r.updatedAt) }`.
   - Query all `review_hides` (both active hides and `DeletedWithRetainedHide` tombstones with no active Review) ordered deterministically by `id ASC` and map using an explicit allowlist:
     - `{ id, cocktailId, authorUserId, hiddenAt: formatUtcIso(h.hiddenAt), hiddenByActorType: h.hiddenByActorType, hiddenByUserId: h.hiddenByUserId, reason: h.reason }`.
   - **Strictly omit** `hidden_by_api_token_id` and any `verified_email` / OAuth fields (`DOM-005` Invariant 10, `NFR-001`, `NFR-004`).

## Acceptance Criteria

- [ ] `getAggregateRatings([c1, c2])` returns `{ averageRating: null, reviewCount: 0 }` for unrated `c2`, excludes `visibility = 'hidden'` Reviews, weights Co-Host and Bar Guest Reviews identically with zero minimum count, and rounds half-up to 1 decimal place (`4.25 -> 4.3`, `3.75 -> 3.8`).
- [ ] `listVisibleReviews(cocktailId, opts)` returns only `visibility = 'visible'` rows in `items` with deterministic `id ASC` tie-breaking across all 4 `sort` modes, returns the caller's own Review in `viewerReview` even when `visibility === 'hidden'` (without moderation `reason`), and returns `viewerReview: null` when `viewerUserId` is omitted/null.
- [ ] `getCocktailTotalReviewCount(tx, cocktailId)` returns the exact sum of `visible` + `hidden` Reviews inside the caller's transaction.
- [ ] `getUserReviewAndHideCounts(tx, userId)` returns exact `{ remainingReviews, retainedHides }` counts inside the caller's transaction (including orphaned `DeletedWithRetainedHide` tombstones).
- [ ] `getEligibleHighRaterComments(cocktailIds)` includes strictly `visible` Reviews with `rating >= 4.0` and non-empty trimmed comments, orders deterministically by `rating DESC, updatedAt DESC, reviewId ASC`, returns both `createdAt` and `updatedAt`, populates `[]` for requested Cocktails without eligible comments, and exposes gated `/api/v1/media/avatars/{userId}/{avatarHash16}` (or `null`) with zero emails.
- [ ] `getAvatarReviewVisibility(userId)` returns `{ hasVisibleReview: false, eligibleHighRaterCocktailIds: [] }` when a user has only `hidden` Reviews or `0` Reviews, and returns accurate `hasVisibleReview` and deduplicated `eligibleHighRaterCocktailIds` when `visible` / `>= 4.0` commented Reviews exist.
- [ ] `getReviewsExportProjection(tx)` returns deterministic `id ASC`-ordered `reviews[]` and `reviewHides[]` preserving `hiddenByActorType` and `DeletedWithRetainedHide` tombstones while strictly omitting `hidden_by_api_token_id` and any email fields.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `getAggregateRatings([])` or `getEligibleHighRaterComments([])` called with empty array | Returns empty `Map` immediately with zero PostgreSQL queries executed. |
| Duplicate `cocktailIds` passed to `getAggregateRatings` or `getEligibleHighRaterComments` | Deduplicated before querying; returned `Map` contains one canonical entry per unique `cocktailId`. |
| Review has `rating = 4.0` (`rating_half_stars = 8`) with `comment = null` vs. `rating = 3.5` (`7`) with non-empty comment | Both are excluded from `getEligibleHighRaterComments` and `eligibleHighRaterCocktailIds` (while both still count in `hasVisibleReview` and `getAggregateRatings` if `visible`). |
| Two High-Rater Comments on the same Cocktail share identical `rating` and identical `updatedAt` | Ordered deterministically by `reviewId ASC` (`id ASC`) so `CMP-004` strong `ETag` hashing is byte-identical across queries (`ADR-004`). |
| Cocktail has `3` `visible` Reviews and `2` `hidden` Reviews | `getAggregateRatings` reports `reviewCount: 3`; `getCocktailTotalReviewCount` reports `5` so `CTR-004` Cocktail deletion guard accounts for hidden Reviews (`REV-006 [G3]`). |
| PostgreSQL query fails or hits `3s` `statement_timeout` | Propagates database error cleanly to caller (so `CMP-002` fails closed with `503 SERVICE_UNAVAILABLE` rather than fabricating `{ averageRating: null, reviewCount: 0 }` per `REV-006 [G4]`). |

## Verification

- Story prerequisites: `STR-003`, `STR-007` (`getUserProfilesPublic`), `STR-025`.
- Verified by `VER-005` cases `T3` (`getAggregateRatings` half-up rounding, hidden exclusion, Co-Host parity, unrated `{ null, 0 }`), `T4` (`listVisibleReviews` deterministic `id ASC` tie-breaker across sorts & `viewerReview` visibility isolation), `T5` (`getCocktailTotalReviewCount` & `getUserReviewAndHideCounts` inside transactions), `T6` (`getEligibleHighRaterComments` predicate, ordering, `createdAt`+`updatedAt`, and `getAvatarReviewVisibility`), and `T7` (`getReviewsExportProjection` preserving `hiddenByActorType` & `DeletedWithRetainedHide` with zero `hidden_by_api_token_id`/email leakage) in `home-bar-app:tests/reviews/projections.integration.test.ts`.
