---
id: STR-028
type: str
title: "Implement Moderation Queue, Soft-Hide, Retained-Hide Clearance, Hard-Delete, and Step-1 Guest Purge Routes"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-005]
  implements: [CMP-003, CTR-005, DOM-005]
  governed_by: [NFR-001, NFR-003, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-005]
  informed_by: [RFC-001]
---

# STR-028: Implement Moderation Queue, Soft-Hide, Retained-Hide Clearance, Hard-Delete, and Step-1 Guest Purge Routes

## Goal

Implement the transactional Co-Host and `admin`-`API Token` moderation domain service (`home-bar-app:src/modules/reviews/moderation-service.ts`) and all seven `CTR-005` moderation HTTP Route Handlers—Moderation Queue (`GET /api/v1/moderation/reviews`), Retained Hides inspection (`GET /api/v1/moderation/hides`), single-Cocktail retained-hide clearance (`DELETE /api/v1/moderation/hides/[hideId]`), Soft-Hide (`POST /api/v1/reviews/[reviewId]/hide`), Un-Hide (`POST /api/v1/reviews/[reviewId]/unhide`), Hard-Delete (`DELETE /api/v1/reviews/[reviewId]`), and Step-1 per-guest bulk Review/hide removal (`DELETE /api/v1/moderation/users/[userId]/reviews?confirm=true`)—enforcing uniform middleware `403 FORBIDDEN_COHOST_REQUIRED` non-oracle isolation before any database lookup.

## Scope

**In Scope:**

- Moderation service operations in `home-bar-app:src/modules/reviews/moderation-service.ts`: `listModerationReviews`, `listRetainedHides`, `moderateHideReview`, `moderateUnhideReview`, `clearRetainedHide`, `moderateHardDeleteReview`, and `bulkRemoveUserReviews`.
- All 7 Next.js App Router Route Handlers:
  - `home-bar-app:src/app/api/v1/moderation/reviews/route.ts` (`GET`)
  - `home-bar-app:src/app/api/v1/moderation/hides/route.ts` (`GET`)
  - `home-bar-app:src/app/api/v1/moderation/hides/[hideId]/route.ts` (`DELETE`)
  - `home-bar-app:src/app/api/v1/reviews/[reviewId]/hide/route.ts` (`POST`)
  - `home-bar-app:src/app/api/v1/reviews/[reviewId]/unhide/route.ts` (`POST`)
  - `home-bar-app:src/app/api/v1/reviews/[reviewId]/route.ts` (`DELETE`)
  - `home-bar-app:src/app/api/v1/moderation/users/[userId]/reviews/route.ts` (`DELETE`)
- OpenAPI 3.1.0 registration of all 7 endpoints, query/path/body/response Zod schemas, `admin`-scope annotations, and error envelopes in `home-bar-app:src/lib/openapi/registry.ts`.

**Out of Scope:**

- Step-2 `UserProfile` purge (`DELETE /api/v1/users/{userId}?confirm=true`, owned by `EPC-002` / `STR-011`, which consumes `STR-026`'s `getUserReviewAndHideCounts`).
- Guest/Co-Host author endpoints (`GET /api/v1/cocktails/{cocktailId}/reviews`, `PUT`/`DELETE .../reviews/me`, owned by `STR-027`).
- Co-Host Moderation Dashboard UI (`STR-029`).
- Reviewer blocking or banning (out of scope per `SYS-001`).

## Target Files / Modules

- `home-bar-app:src/modules/reviews/moderation-service.ts` — Transactional moderation queries and mutations reusing `normalizePlainText`, `lockAuthorReviews`, and `lockReviewPair` from `STR-027` (`review-service.ts`), `getAggregateRatings` / `halfStarsToRating` / `buildGatedAvatarUrl` from `STR-026` (`projections.ts`), `CTR-002` (`getUserProfilePublic`, `getUserProfilesPublic`, `isAllowlistedCoHost`), and `CTR-003` (`getCocktailSummary`, `getCocktailSummaries`).
- `home-bar-app:src/app/api/v1/moderation/reviews/route.ts` — `GET /api/v1/moderation/reviews` + OpenAPI registration.
- `home-bar-app:src/app/api/v1/moderation/hides/route.ts` — `GET /api/v1/moderation/hides` + OpenAPI registration.
- `home-bar-app:src/app/api/v1/moderation/hides/[hideId]/route.ts` — `DELETE /api/v1/moderation/hides/{hideId}` + OpenAPI registration.
- `home-bar-app:src/app/api/v1/reviews/[reviewId]/hide/route.ts` — `POST /api/v1/reviews/{reviewId}/hide` + OpenAPI registration.
- `home-bar-app:src/app/api/v1/reviews/[reviewId]/unhide/route.ts` — `POST /api/v1/reviews/{reviewId}/unhide` + OpenAPI registration.
- `home-bar-app:src/app/api/v1/reviews/[reviewId]/route.ts` — `DELETE /api/v1/reviews/{reviewId}` + OpenAPI registration.
- `home-bar-app:src/app/api/v1/moderation/users/[userId]/reviews/route.ts` — `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` + OpenAPI registration.
- `home-bar-app:src/lib/openapi/manifest.ts` — Appends the seven moderation route registrations.

## Implementation Details

1. **Uniform Co-Host & `admin` `API Token` Auth Policies (Zero Existence Oracles — `CTR-005`, `REV-007 [G2]`):**
   - Every moderation Route Handler invokes `authenticateRequest(req, policy)` (`STR-009`) **strictly as its first step before reading path params, query params, or touching PostgreSQL**:
     ```ts
     const MODERATION_READ_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER", "API_TOKEN"],
       requiredApiTokenScope: "admin",
       isCoHostOnly: true,
       isPromotionRoute: false,
       isCheckIn: false,
       rateLimitBucket: "api_read",
       failureMode: "api_json",
     } satisfies RoutePolicy;

     const MODERATION_MUTATION_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER", "API_TOKEN"],
       requiredApiTokenScope: "admin",
       isCoHostOnly: true,
       isPromotionRoute: false,
       isCheckIn: false,
       rateLimitBucket: "api_mutation",
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
   - **Mandatory Non-Oracle Outcomes:**
     - **Every non-Co-Host browser caller** (`GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED`, `BAR_GUEST_AUTH_LOCKED`—including the Review's own author calling `DELETE /api/v1/reviews/{reviewId}`—or a user removed from `COHOST_ALLOWLIST`) receives **`403 FORBIDDEN_COHOST_REQUIRED`** uniformly before any database lookup (eliminating hidden-review existence/ownership oracles; authors must use `DELETE .../reviews/me`).
     - **Expired/revoked `hb_identity` without valid Co-Host session:** `401 COHOST_SESSION_EXPIRED` (clearing stale `hb_identity`).
     - **`API_TOKEN` with `read` or `write` scope:** `403 API_TOKEN_INSUFFICIENT_SCOPE` (`details: { requiredScope: "admin", actualScope }`).
     - **Sole `hb_display`:** `401 DISPLAY_SESSION_*` (clearing `hb_display`) if invalid/revoked/`> 30d` idle, else `403 FORBIDDEN_SCOPE` (preserving `hb_display`).
     - **Cookie-authenticated `POST`/`DELETE` CSRF mismatch:** `400 BAD_REQUEST` (`details: { reason: "csrf_origin_mismatch" }`, never `403 FORBIDDEN_SCOPE`).
   - Emit `buildApiJsonHeaders(requestId, auth.rateLimitHeaders)` (`Cache-Control: no-store`, `Vary: Authorization, Cookie`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, plus `X-RateLimit-*` on `API_TOKEN` `2xx`) and any `auth.setCookieHeaders`. Every `422` uses `details.fields` entries shaped `{ field, code, message }`.
2. **`GET /api/v1/moderation/reviews` (`listModerationReviews`):**
   - Query validation (strict `422 VALIDATION_ERROR` on invalid query params per `CTR-005`):
     - `cocktailId`: optional UUID string (malformed UUID → `422 VALIDATION_ERROR`).
     - `visibility`: enum `"all" | "visible" | "hidden"`, default `"all"` (unknown → `422`).
     - `authorId`: optional UUID string (malformed UUID → `422 VALIDATION_ERROR`).
     - `limit`: `1..100` (default `50`), `offset`: `>= 0` (default `0`) via `parsePaginationParams`.
     - `sort`: allowlist `["-updatedAt", "updatedAt", "-createdAt", "createdAt", "-rating", "rating"]`, default `"-updatedAt"`, **always** appending secondary tie-breaker **`id ASC`** (`ORDER BY <col> <dir>, reviews.id ASC`).
   - Left-join `reviews` with `review_hides` on `(reviews.cocktail_id = review_hides.cocktail_id AND reviews.author_user_id = review_hides.author_user_id)`.
   - Hydrate distinct authors via `getUserProfilesPublic` (`CTR-002`) and distinct Cocktail names with one `getCocktailSummaries(cocktailIds)` call (`CTR-003`, `STR-019`; no per-Cocktail `N+1`).
   - Serialize each item matching `CTR-005` verbatim:
     - When `visibility === "visible"`: `moderation: null` explicitly.
     - When `visibility === "hidden"`: `moderation: { hiddenAt, hiddenByActorType, reason }` (`hiddenByActorType: "cohost" | "api_token"`, `reason: string | null`; NEVER exposing `hidden_by_api_token_id` or emails).
   - Return `200 OK` `{ items, pagination }`.
3. **`GET /api/v1/moderation/hides` (`listRetainedHides`):**
   - Query validation (strict `422 VALIDATION_ERROR` on invalid query params):
     - `cocktailId`: optional UUID (malformed → `422`).
     - `authorUserId`: optional UUID (malformed → `422`).
     - `orphanedOnly`: optional boolean query param `"true" | "false"`, default `false` (any other string → `422 VALIDATION_ERROR`).
     - `limit`: `1..100` (default `50`), `offset`: `>= 0` (default `0`).
     - `sort`: allowlist `["-hiddenAt", "hiddenAt"]`, default `"-hiddenAt"`, appending deterministic **`id ASC`** tie-breaker (`idx_review_hides_hidden_at`).
   - Left-join `review_hides` with `reviews` on `(review_hides.cocktail_id = reviews.cocktail_id AND review_hides.author_user_id = reviews.author_user_id)`. When `orphanedOnly === true`, filter `WHERE reviews.id IS NULL` (returning only `DeletedWithRetainedHide` tombstones).
   - Hydrate `authorDisplayName` via `getUserProfilesPublic` (`CTR-002`) and `cocktailName` via one batched `getCocktailSummaries(cocktailIds)` call (`CTR-003`).
   - Return `200 OK` `{ items, pagination }` where each item is `{ id, cocktailId, cocktailName, authorUserId, authorDisplayName, hasActiveReview: reviewId !== null, reviewId: reviewId ?? null, hiddenAt, hiddenByActorType, reason }`.
4. **`POST /api/v1/reviews/[reviewId]/hide` (`moderateHideReview`):**
   - Path param `reviewId`: malformed UUID → `400 BAD_REQUEST`.
   - **Optional Body & Re-Hide `reason` Semantics (`CTR-005`, `DOM-005`, `REV-007 [G3]`):**
     - Read raw body text. If non-empty: require `Content-Type` starting with `application/json` (`415 UNSUPPORTED_MEDIA_TYPE` otherwise), parse JSON (`400 BAD_REQUEST` on invalid JSON or non-object).
     - Inspect `Object.prototype.hasOwnProperty.call(body, "reason")`:
       - **Key omitted** (empty body or `{}`): `reasonAction = { mode: "preserve" }` — inserts `NULL` on first hide (`Visible -> Hidden`), and **preserves** the existing stored `review_hides.reason` on re-hide (`Hidden -> Hidden`).
       - **`reason === null`**: `reasonAction = { mode: "clear" }` — sets `review_hides.reason = NULL`.
       - **`typeof reason === "string"`**: call `normalizePlainText(reason, 250, "reason")` (`\r\n`/`\r` → `\n`, strip control chars except `\n`, trim, NFC, `<= 250` Unicode code points → `422` if `> 250`). If normalized result is `null` (empty/whitespace-only), `reasonAction = { mode: "clear" }`; else `reasonAction = { mode: "replace", value: normalized }`.
       - Any other type for `reason` (number/object/array/boolean) → `422 VALIDATION_ERROR`.
   - **Atomic Transaction:**
     1. Look up `reviews` by `id = $reviewId` (`404 NOT_FOUND` if absent) to obtain `(cocktailId, authorUserId)`.
     2. `await lockAuthorReviews(tx, authorUserId, "shared")`, then `await lockReviewPair(tx, cocktailId, authorUserId)`, and re-fetch `reviews` by `id` (`404` if concurrently deleted).
     3. Derive moderator attribution:
        - `COHOST_BROWSER`: `hiddenByActorType = "cohost"`, `hiddenByUserId = auth.userProfileId`, `hiddenByApiTokenId = null`.
        - `API_TOKEN (admin)`: `hiddenByActorType = "api_token"`, `hiddenByUserId = null`, `hiddenByApiTokenId = auth.apiTokenId`.
     4. Upsert `review_hides` on `(cocktail_id, author_user_id)`:
        - Insert uses `id: uuidv7()`, `hiddenAt: now`, attribution, and `reason = reasonAction.mode === "replace" ? reasonAction.value : null`.
        - Conflict update updates `hidden_at = now`, `hidden_by_actor_type`, `hidden_by_user_id`, `hidden_by_api_token_id`, and sets `reason` to `review_hides.reason` when `preserve`, `NULL` when `clear`, or `reasonAction.value` when `replace`.
     5. Execute `UPDATE reviews SET visibility = 'hidden' WHERE id = $reviewId` — **strictly NOT mutating `reviews.updated_at`** (`DOM-005`: moderation updates `review_hides.hidden_at`, never author content timestamps).
     6. Recompute `aggregate` via `getAggregateRatings([cocktailId], tx)`, hydrate `author` (`getUserProfilePublic(authorUserId, tx)`) & `cocktailName` (`getCocktailSummary(cocktailId, tx)`), return `200 OK` `{ review, aggregate }`.
5. **`POST /api/v1/reviews/[reviewId]/unhide` (`moderateUnhideReview`):**
   - Path param `reviewId`: malformed UUID → `400 BAD_REQUEST`.
   - **Atomic Transaction (Idempotent on `Visible -> Visible` and `Hidden -> Visible`):**
     1. Look up `reviews` by `id = $reviewId` (`404 NOT_FOUND` if absent), call `lockAuthorReviews(tx, authorUserId, "shared")` then `lockReviewPair(tx, cocktailId, authorUserId)`, re-verify Review exists (`404` if concurrently deleted).
     2. `DELETE FROM review_hides WHERE cocktail_id = $cocktailId AND author_user_id = $authorUserId`.
     3. `UPDATE reviews SET visibility = 'visible' WHERE id = $reviewId` (preserving `reviews.updated_at`).
     4. Recompute `aggregate` via `getAggregateRatings([cocktailId], tx)`, hydrate `author` & `cocktailName` (both passing `tx`), return `200 OK` `{ review, aggregate }` with `review.moderation = null`.
6. **`DELETE /api/v1/moderation/hides/[hideId]` (`clearRetainedHide`):**
   - Path param `hideId`: malformed UUID → `400 BAD_REQUEST`.
   - **Atomic Transaction (`DeletedWithRetainedHide -> NoReview` or `Hidden -> Visible`):**
     1. Look up `review_hides` by `id = $hideId` (`404 NOT_FOUND` if absent) to get `(cocktailId, authorUserId)`.
     2. `await lockAuthorReviews(tx, authorUserId, "shared")`, then `await lockReviewPair(tx, cocktailId, authorUserId)`.
     3. `DELETE FROM review_hides WHERE id = $hideId RETURNING id`; if `0` rows deleted → throw `404 NOT_FOUND`.
     4. `UPDATE reviews SET visibility = 'visible' WHERE cocktail_id = $cocktailId AND author_user_id = $authorUserId AND visibility = 'hidden' RETURNING id` (preserving `reviews.updated_at`).
     5. Return `200 OK` `{ clearedHideId: hideId, cocktailId, authorUserId, restoredReviewVisibility: updatedRows.length > 0 }`.
7. **`DELETE /api/v1/reviews/[reviewId]` (`moderateHardDeleteReview`):**
   - Path param `reviewId`: malformed UUID → `400 BAD_REQUEST`.
   - **Atomic Transaction (`Visible -> NoReview` or `Hidden -> NoReview`):**
     1. Look up `reviews` by `id = $reviewId` (`404 NOT_FOUND` if absent) to get `(cocktailId, authorUserId)`.
     2. `await lockAuthorReviews(tx, authorUserId, "shared")`, then `await lockReviewPair(tx, cocktailId, authorUserId)`.
     3. `DELETE FROM reviews WHERE id = $reviewId RETURNING id`; if `0` rows deleted → throw `404 NOT_FOUND`.
     4. `DELETE FROM review_hides WHERE cocktail_id = $cocktailId AND author_user_id = $authorUserId RETURNING id` → `clearedRetainedHide = deletedHides.length > 0`.
     5. Recompute `aggregate` via `getAggregateRatings([cocktailId], tx)`.
     6. Return `200 OK` `{ deleted: true, reviewId, cocktailId, clearedRetainedHide, aggregate }`.
8. **`DELETE /api/v1/moderation/users/[userId]/reviews?confirm=true` (`bulkRemoveUserReviews` — Step 1 of `REV-002 [D6]`):**
   - Path param `userId`: malformed UUID → `400 BAD_REQUEST`.
   - Query param `confirm`: MUST equal `"true"` strictly; otherwise return **`409 CONFIRMATION_REQUIRED`** (`details: { requiredField: "confirm", impact: "permanently_deletes_all_user_reviews_and_retained_hides" }`).
   - **Atomic Transaction (Idempotent for Existing `userId`, Never Deletes `user_profiles`):**
     0. `await lockAuthorReviews(tx, userId, "exclusive")` first. It waits for in-flight upserts and hides by this author and blocks new ones until commit, so no hidden Review can be left without its tombstone and no tombstone can appear after the purge reports success. No pair locks are needed.
     1. Verify `userId` exists via `getUserProfilePublic(userId, tx)` (`CTR-002`); if `null` → return **`404 NOT_FOUND`**.
     2. `DELETE FROM reviews WHERE author_user_id = $userId RETURNING id` → `deletedReviews`.
     3. `DELETE FROM review_hides WHERE author_user_id = $userId RETURNING id` → `deletedHides`.
     4. Compute `const profilePurgeEligible = !(await isAllowlistedCoHost(userId, tx))` via `CTR-002` (`src/modules/access/projections.ts`).
     5. **NEVER** delete `user_profiles` or `user_sessions` (Step 2 is strictly `CTR-002` `DELETE /api/v1/users/{userId}?confirm=true`).
   - Return `200 OK` `{ userId, deletedReviews, deletedHides, profilePurgeEligible }` — calling again on the same existing `userId` returns `200 OK` with `deletedReviews: 0, deletedHides: 0` (`CTR-005`).
9. **OpenAPI 3.1.0 Registration (`src/lib/openapi/registry.ts` + `manifest.ts`):**
   - Register all 7 moderation endpoints with exact Zod query/path/body/response schemas, `admin` `API_TOKEN` scope requirement, `COHOST_BROWSER` support, and `ADR-004` error codes.

## Acceptance Criteria

- [ ] Every non-Co-Host browser caller (`GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED` including the Review's own author) receives uniform `403 FORBIDDEN_COHOST_REQUIRED` at middleware before any DB lookup across all 7 moderation routes (including `DELETE /api/v1/reviews/{reviewId}` for both existing and nonexistent `reviewId`s).
- [ ] `API_TOKEN` with `read` or `write` scope receives `403 API_TOKEN_INSUFFICIENT_SCOPE` (`{ requiredScope: "admin", actualScope }`) on all 7 moderation routes, while `API_TOKEN (admin)` succeeds with `X-RateLimit-*` headers and records `hidden_by_actor_type = 'api_token'` + `hidden_by_api_token_id` on soft-hides (never exposing `hidden_by_api_token_id` in JSON responses).
- [ ] `POST /api/v1/reviews/{reviewId}/hide` creates/updates `review_hides` and sets `visibility = 'hidden'` without mutating `reviews.updated_at`; on re-hide, omitting `reason` preserves stored `reason`, `{ "reason": null }` or `{ "reason": "  " }` clears `reason` to `null`, and non-empty text (normalized `\r\n` → `\n`, NFC, control chars stripped, `<= 250` code points) replaces `reason`.
- [ ] `POST /api/v1/reviews/{reviewId}/unhide` idempotently clears `review_hides`, restores `visibility = 'visible'`, returns `moderation: null`, and recomputes `aggregate`.
- [ ] `GET /api/v1/moderation/hides?orphanedOnly=true` lists `DeletedWithRetainedHide` tombstones (`hasActiveReview: false, reviewId: null`), and `DELETE /api/v1/moderation/hides/{hideId}` transitions `DeletedWithRetainedHide -> NoReview` (`restoredReviewVisibility: false`, allowing a fresh `visible` Review on that Cocktail) or `Hidden -> Visible` (`restoredReviewVisibility: true`).
- [ ] `DELETE /api/v1/reviews/{reviewId}` atomically removes both `reviews` and `review_hides` (`clearedRetainedHide: true` when a hide existed), allowing the user to submit a fresh `visible` Review later.
- [ ] `DELETE /api/v1/moderation/users/{userId}/reviews` returns `409 CONFIRMATION_REQUIRED` without `?confirm=true`, `404 NOT_FOUND` only when `userId` does not exist, and with `?confirm=true` idempotently removes all `reviews` and `review_hides` (`200 OK` with `0`/`0` on repeat calls) without deleting `user_profiles`, returning accurate `profilePurgeEligible` (`false` for allowlisted Co-Host, `true` for Bar Guest) so Step 2 `DELETE /api/v1/users/{userId}?confirm=true` (`STR-011`) succeeds.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Author (`BAR_GUEST_AUTH_UNLOCKED`) calls `DELETE /api/v1/reviews/{theirOwnOrHiddenReviewId}` | Rejected uniformly by middleware before DB lookup with `403 FORBIDDEN_COHOST_REQUIRED` (zero hidden-review oracle; author must use `DELETE .../reviews/me`). |
| `POST /api/v1/reviews/{reviewId}/hide` called with `{ "reason": "<251 code points>" }` or non-JSON `Content-Type` with body | `422 VALIDATION_ERROR` (`field: "reason"`) or `415 UNSUPPORTED_MEDIA_TYPE`; empty body `{}` / zero-length body succeeds without requiring `Content-Type: application/json`. |
| `GET /api/v1/moderation/reviews?cocktailId=not-a-uuid` or `GET /api/v1/moderation/hides?orphanedOnly=yes` | Strict `422 VALIDATION_ERROR` (`details.fields`); malformed UUID in path (`/reviews/not-a-uuid/hide`) returns `400 BAD_REQUEST`. |
| `DELETE /api/v1/moderation/hides/{hideId}` called twice sequentially | First call returns `200 OK`; second call returns `404 NOT_FOUND`. |
| `DELETE /api/v1/moderation/users/{existingUserId}/reviews?confirm=true` retried after `0` Reviews and `0` hides remain | Idempotent `200 OK` `{ userId, deletedReviews: 0, deletedHides: 0, profilePurgeEligible }` (never `404` for an existing user). |
| `bulkRemoveUserReviews` races a `PUT .../reviews/me` or `POST .../hide` for the same author | Author lock serializes them; afterwards every `hidden` Review has a `review_hides` row and vice versa, or the purge ran last and both are gone. |
| Cookie-authenticated Co-Host calls any moderation `POST`/`DELETE` with mismatched or missing `Origin`/`Referer` | `400 BAD_REQUEST` (`details: { reason: "csrf_origin_mismatch" }`, never `403 FORBIDDEN_SCOPE`). |
| Concurrent `POST .../hide` and `PUT .../reviews/me` on the same `(cocktail_id, author_user_id)` | Serialized via `lockReviewPair` inside PostgreSQL transaction, guaranteeing `reviews.visibility = 'hidden'` iff `review_hides` exists (`DOM-005` Invariant 2). |
| `getCocktailSummaries` map key casing *(routed from `STR-019` review `COR-N2`)* | `getCocktailSummaries` keys its `Map` by PostgreSQL's lowercase UUIDs; always look up using lowercase DB-sourced IDs (or normalized lowercase UUIDs). |
| `review_hides` insert racing a concurrent guest purge (`23503`) *(routed from `STR-011` review `DI-N3`)* | Handle PG `23503` cleanly if a `review_hides` insert waits on a concurrent Step-2 guest purge lock that deletes `user_profiles` before commit. |
| Lock order & post-lock re-read *(routed from `STR-027` review `DI-N1`)* | Every `STR-028` writer of `reviews` or `review_hides` must take `lockAuthorReviews` first, then `lockReviewPair`, and routes keyed by `reviewId` or `hideId` must look up the pair, take both locks, then re-read the row before mutating. |

## Verification

- Story prerequisites: `STR-003`, `STR-007`, `STR-009`, `STR-019`, `STR-025`, `STR-026`, `STR-027` (lock and normalization helpers).
- Verified by `VER-005` cases `T15`–`T21` in `home-bar-app:tests/reviews/moderation-routes.integration.test.ts` (Moderation Queue filtering/sorting, `GET /moderation/hides?orphanedOnly=true`, soft-hide re-hide `reason` omit/clear/replace & untouched `reviews.updated_at`, un-hide idempotency, `DELETE /moderation/hides/{hideId}` `DeletedWithRetainedHide -> NoReview` & `Hidden -> Visible`, hard-delete + uniform `403` non-oracle, Step-1 bulk purge `409`/idempotency/`profilePurgeEligible` + Step-2 `DELETE /api/v1/users/{userId}?confirm=true` integration, `read`/`write`/`admin` `API_TOKEN` scoping, and CSRF `400`).
