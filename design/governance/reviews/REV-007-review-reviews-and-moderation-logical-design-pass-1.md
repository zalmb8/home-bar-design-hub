---
id: REV-007
type: rev
title: "Review Reviews and Moderation Logical Design Pass 1"
altitude: logical
status: resolved
verdict: changes_requested
owner: "@zalmb8"
updated: 2026-12-18
links:
  affects: [CMP-003, CTR-005, DOM-005]
---

# REV-007: Review Reviews and Moderation Logical Design Pass 1

## Review Summary

Pass 1 advisory review of the Stream 3 logical design evaluated against `glossary.md`, `NFR-001`–`NFR-004`, `ADR-001`–`ADR-004`, the 10,000' context flows (`FLW-002`, `FLW-004`, `FLW-005`), upstream carry-forward items (`REV-002`, `REV-004`), and sibling contracts/domain models (`CTR-002`/`DOM-001`, `CTR-003`/`CTR-004`/`DOM-003`, `CTR-006`, `CTR-007`). The core design—integer half-star storage (`2–10`), live `visible`-only SQL aggregation, separate `review_hides` tombstones preventing author self-unhide bypasses (`REV-002 [B1]`), `API Token` Hard Ban 3 isolation, Promotion Display auth-before-scope checks (`REV-002 [D5]`), and the mobile-first `360px` Review Form featuring notice (`REV-002 [S3]`)—is cohesive and well-aligned with the monolith architecture. Two blockers (a cross-stream `REV-002 [D6]` guest-removal contract and FK contradiction with `CTR-002`/`DOM-001`, and a trapped `DeletedWithRetainedHide` state that cannot be inspected or cleared per Cocktail) plus three logical contract/schema gaps must be resolved before the stream can advance.

## Blockers (Must Fix)

- **[B1] Cross-Stream `REV-002 [D6]` Guest Removal & `UserProfile` Purge Contradiction (`CMP-003`, `CTR-005`, `DOM-005` vs. `CTR-002`, `DOM-001`):**
  - `CMP-003` (*Responsibilities* and *Consumes `CTR-002`*), `CTR-005` (`DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true`, returning `"userProfileCleanupTriggered": true`), and `DOM-005` (`bulkRemoveUserReviews()` transition) assume `CMP-003` invokes an in-process transactional `UserProfile` cleanup callback on `CMP-001`/`CTR-002` inside the same database transaction to delete the guest's `UserProfile` and enqueue avatar deletion.
  - `CTR-002` exposes **no** internal `UserProfile` cleanup callback (its internal service contract defines only `authenticateRequest` and `mintRollingQrToken`). Instead, `DOM-001` Business Invariant 7 and `CTR-002` specify an explicit **two-step HTTP workflow**: first hard-delete the guest's Reviews via `CTR-005`, and *then* call `DELETE /api/v1/users/{userId}?confirm=true` on `CTR-002`, which enforces `isCoHost === false`, `remainingReviews === 0`, and `retainedHides === 0` (`409 REFERENCE_CONFLICT` otherwise). If `CTR-005` automatically deletes `user_profiles`, step 2 in `DOM-001` fails with `404 NOT_FOUND`; `CTR-005` also leaves behavior undefined when `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` targets an allowlisted **Household Co-Host** (`DOM-001` forbids purging active Co-Host profiles).
  - Furthermore, `DOM-005` declares `reviews.author_user_id` and `review_hides.author_user_id` as `ON DELETE CASCADE` referencing `user_profiles.id`, whereas `DOM-001` Invariant 7 / `CTR-002` requires `user_profiles` deletion to fail whenever any `reviews` or `review_hides` row remains so a profile delete can never cascade-wipe a retained moderation hide (`ON DELETE RESTRICT` enforces that guard natively in PostgreSQL).
  - Reconcile Stream 3 with `CTR-002`/`DOM-001`: either scope `CTR-005`'s bulk endpoint strictly to deleting `reviews` and `review_hides` (with the Co-Host UI / `admin` client calling `CTR-002`'s `DELETE /api/v1/users/{userId}?confirm=true` as step 2 and switching `author_user_id` FKs to `ON DELETE RESTRICT`), or formally define the shared internal callback and active-Co-Host guard semantics across both streams.

- **[B2] Trapped `DeletedWithRetainedHide` Tombstone State Cannot Be Inspected or Cleared per Cocktail (`DOM-005`, `CTR-005`, `CMP-003`; `NFR-001`, `FLW-004`):**
  - When a Co-Host or `admin` API Client soft-hides a Review (`Hidden`) and the author subsequently self-deletes it (`DELETE /api/v1/cocktails/{cocktailId}/reviews/me`), `DOM-005` deletes the `reviews` row while keeping `review_hides` (`DeletedWithRetainedHide`), preventing self-unhide bypasses (`REV-002 [B1]`).
  - Once in `DeletedWithRetainedHide`, however, the retained hide becomes invisible and un-clearable at single-Cocktail granularity:
    1. `DOM-005`'s state machine defines **no** single-Cocktail moderator transition (`unhide` or `clearRetainedHide`) from `DeletedWithRetainedHide` back to `NoReview`; the only outbound paths are `authorUpsert() -> Hidden`, hard-deleting the entire Cocktail (`cocktailCascadeDelete()`), or wiping **all** Reviews and hides for that user across every Cocktail (`bulkRemoveUserReviews()`).
    2. `CTR-005`'s `POST /api/v1/reviews/{reviewId}/unhide` and `DELETE /api/v1/reviews/{reviewId}` are keyed solely by `{reviewId}`, which no longer exists (`404 NOT_FOUND`), violating `NFR-001` and `FLW-004`'s rule that a Co-Host or `admin` API Token un-hide/hard-delete can clear a retained hide so the author may submit a visible Review again.
    3. `GET /api/v1/moderation/reviews` queries only `reviews` rows (requiring non-null `id` and `rating`), so orphaned `review_hides` tombstones disappear from the Co-Host Moderation Queue (`CMP-003`)—leaving Co-Hosts unable even to locate a guest's `userId` (since `CTR-002` has no `GET /api/v1/users` endpoint) when `DELETE /api/v1/users/{userId}?confirm=true` is blocked by `retainedHides > 0`.
  - Add an explicit moderator transition `DeletedWithRetainedHide --> NoReview` in `DOM-005`, surface orphaned `review_hides` tombstones in `CTR-005` / `CMP-003`'s Moderation Queue, and expose a moderator clear/un-hide endpoint addressable without an active `reviewId` (e.g., by `{hideId}` or `(cocktailId, userId)`).

## Gaps & Inconsistencies

- **[G1] Cross-Stream Projection & Backup Schema Drift (`CMP-003`, `CTR-005`, `DOM-005` vs. `CTR-006`, `CTR-007`, `ADR-001`):**
  - **Promotion Mode `HighRaterComment` shape (`CTR-005`/`DOM-005` vs. `CTR-006`):** `DOM-005` defines `HighRaterComment` (returned by `CTR-005`'s `getEligibleHighRaterComments`) as `{ reviewId, rating, comment, author: { userId, displayName, avatarUrl }, updatedAt }`—omitting `createdAt`—whereas `CTR-006` (`GET /api/v1/promotion/deck` `slides[].highRaterComments[]`) serializes `{ reviewId, rating, comment, reviewerDisplayName, reviewerAvatarUrl, createdAt }`. Because `CMP-004` reads Reviews exclusively through `CTR-005`, `getEligibleHighRaterComments` must include `createdAt` (unless `CTR-006` standardizes on `updatedAt`) while retaining `updatedAt` for `ADR-004` strong `ETag` invalidation on edits. `CTR-005` should also explicitly define the TypeScript shapes for `HighRaterComment`, `VisibleReviewsPage`, and `AggregateRating` (including whether `getAggregateRatings` populates `{ averageRating: null, reviewCount: 0 }` entries for input `cocktailIds` with zero visible Reviews).
  - **Portable backup `data.json` projection (`CMP-003`/`DOM-005` vs. `CTR-007`):**
    1. `CMP-003` states it supplies `CMP-005`'s export builder with an allowlisted projection of `reviews` and `review_hides`, yet `CTR-005`'s *In-Process Read Projections* table defines no export projection function for `CMP-005`.
    2. `DOM-005` Invariant 9 specifies `reviews` (`id`, `cocktailId`, `authorUserId`, `authorDisplayName`, `authorAvatarPath`, `rating`, `comment`, `visibility`, `createdAt`, `updatedAt`) and `reviewHides` (`id`, `cocktailId`, `authorUserId`, `hiddenAt`, `reason`), whereas `CTR-007` specifies `reviews[]` (`reviewId`, `cocktailId`, `userId`, ...) normalized against `userProfiles[]` and `retainedModerationHides[]` (`userId`, `cocktailId`, `hiddenAt`, omitting `id` and `reason`).
    3. `DOM-005` Invariant 9 omits `hiddenByActorType` (`'cohost' | 'api_token'`) from the backup projection even though `review_hides.hidden_by_actor_type` is `NOT NULL` (`DOM-005` Entity 2) and non-sensitive (`CTR-005` exposes it in moderation responses), preventing lossless restore without fabricating actor types.

- **[G2] Auth Precedence Edge Cases: Expired `hb_identity` with Active `Guest Pass`, and `FORBIDDEN_NOT_OWNER` Hidden-Review Oracle (`CTR-005`, `CMP-003`; `NFR-001`, `ADR-002`):**
  - **Active `hb_guest_pass` + expired/revoked `hb_identity`:** Because Bar Guests and Co-Hosts share the `hb_identity` cookie (`ADR-002`), a returning Bar Guest may present a valid 24-hour `hb_guest_pass` alongside an expired (`> 7d` idle / `> 14d` max) or generation-invalidated `hb_identity` cookie. `CTR-005` maps expired `hb_identity` broadly to `401 COHOST_SESSION_EXPIRED`, which would block `GET /api/v1/cocktails/{cocktailId}/reviews` for a valid Guest Pass holder (`NFR-001`) and return a Co-Host error code instead of `401 GOOGLE_AUTH_REQUIRED` on `PUT`/`DELETE .../reviews/me`. Specify that when a valid `hb_guest_pass` is present and `hb_identity` is expired/revoked, `GET .../reviews` succeeds (`200 OK` with `viewerReview: null` and cleared `hb_identity`) while `PUT`/`DELETE .../reviews/me` returns `401 GOOGLE_AUTH_REQUIRED`.
  - **Non-Co-Host rejection on `DELETE /api/v1/reviews/{reviewId}`:** `CTR-005`'s endpoint matrix states that a non-Co-Host calling `DELETE /api/v1/reviews/{reviewId}` receives `403 FORBIDDEN_NOT_OWNER` when targeting another user's Review vs. `403 FORBIDDEN_COHOST_REQUIRED` on their own Review. Distinguishing those two errors requires looking up `{reviewId}` before rejecting a non-Co-Host caller, contradicting `CMP-003`/`CTR-002`'s centralized route-level `COHOST_BROWSER | API_TOKEN(admin)` middleware and creating an existence/ownership oracle for hidden `reviewId`s if unknown IDs return `404 NOT_FOUND`. Reject all non-Co-Host browser callers uniformly at the middleware boundary with `403 FORBIDDEN_COHOST_REQUIRED` (matching `POST .../hide` and `POST .../unhide`, as author self-delete uses `/reviews/me`).

- **[G3] Moderation `reason` Normalization, Re-Hide Semantics, and Bulk-Delete Retry Contract (`CTR-005`, `DOM-005`, `CMP-003`):**
  - **Empty `reason` DB `CHECK` failure:** `CTR-005` normalizes empty/whitespace-only `comment` values to `null`, but omits that normalization for `POST /api/v1/reviews/{reviewId}/hide`'s optional `reason` field ("Trimmed plain text, max `250` Unicode code points"). Submitting `{ "reason": "" }` or `{ "reason": "   " }` passes `<= 250` validation and violates PostgreSQL's `CHECK (reason IS NULL OR char_length(reason) BETWEEN 1 AND 250)` (`DOM-005`). Normalize empty/whitespace-only `reason` strings to `null` (and strip ASCII control characters consistently with `comment`), and specify whether re-posting `POST .../hide` on an already-`Hidden` Review with `{}` (omitted `reason`) preserves the stored `reason` while `{ "reason": null }` clears it.
  - **Moderation list schema & bulk-delete retryability:** In `CTR-005` `GET /api/v1/moderation/reviews`, state explicitly that `moderation` serializes as `null` on `visibility: "visible"` items and list the `hiddenByActorType` enum values (`"cohost" | "api_token"`). In `CTR-005` *Compatibility & Versioning*, specify the retry/idempotency behavior of `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` (reconciling `CMP-003`'s claim that callers may safely re-run confirmed bulk delete after transient failures with `CTR-005`'s `404 NOT_FOUND` rule).

## Suggestions (Non-Blocking)

- **[S1] Symmetric `governed_by` Traceability on `CTR-005` and `DOM-005` (`CTR-005`, `DOM-005`):**
  - `CMP-003` links all four NFRs and all four ADRs, whereas `CTR-005` omits `NFR-002`, `ADR-001`, and `ADR-003` (despite citing `NFR-002` on `listVisibleReviews`, `ADR-001` on monolith projections, and emitting `ADR-003` `/api/v1/media/avatars/...` paths), and `DOM-005` omits `ADR-002`, `ADR-003`, and `ADR-004` (despite citing `ADR-004` on UUIDv7 identifiers and Promotion Deck `ETag` ordering, enforcing `ADR-002` principal/hard-ban guards, and referencing `ADR-003` avatar paths). Adding those links keeps contract and domain governance symmetric with `CMP-003`.

- **[S2] Deterministic Pagination Tie-Breakers, Line-Ending Normalization, and Error-Table Alignment (`CTR-005`):**
  - Add a deterministic secondary sort tie-breaker (e.g., `updated_at DESC, id ASC`, matching `DOM-005`'s `HighRaterComment` ordering and `CTR-003`'s rating sort) on `GET /api/v1/cocktails/{cocktailId}/reviews` and `GET /api/v1/moderation/reviews` so `offset` pagination never skips or duplicates rows across identical star ratings or timestamps.
  - Normalize `\r\n` and `\r` line endings in `comment` to `\n` prior to checking the `1000`-code-point cap so browser form submissions match the client's live `0 / 1000` counter.
  - Align malformed path-UUID status (`400 BAD_REQUEST` vs. `422 VALIDATION_ERROR` on query UUIDs), cookie CSRF `Origin`/`Referer` rejection (`403`), non-JSON `Content-Type` (`415 UNSUPPORTED_MEDIA_TYPE`), and `504 GATEWAY_TIMEOUT` in `CTR-005`'s Error & Failure Contract with sibling contracts `CTR-003`, `CTR-004`, and `CTR-007`.

## Deferred to Lower Altitude

- **[D1]** How are the Stream 3 implementation modules (Drizzle schema and SQL migrations for `reviews` and `review_hides`, transactional service layer and in-process projections, `/api/v1/` Route Handlers, and mobile-first Review Form / Moderation Queue React components) mapped to concrete `home-bar-app:path/to/file` targets and sliced into atomic implementation stories? → `EPC` / `STR` (Reviews and Moderation epic and stories)
- **[D2]** What deterministic integration, concurrency, and UI verification tests cover the Review and retained-hide moderation lifecycle (simultaneous author `PUT`/`DELETE .../reviews/me` racing against Co-Host `hide`/`unhide`/`hard-delete`, zero self-unhide bypasses across self-delete and resubmission, `API Token` Hard Ban 3 rejection across all scopes, Promotion Display `401` vs. `403 FORBIDDEN_SCOPE` isolation, XSS and control-character sanitization, `360px` half-star selector usability, and portable backup/restore preservation of `review_hides`)? → `VER` (Reviews and Moderation verification harness)

## Resolution Log

| Finding | Status | Notes / Linked QST or ADR |
| :--- | :--- | :--- |
| `REV-002 D5` | Answered | Enforced in `CTR-005` (*Auth-Before-Scope Invariant* & *Error Contract*) and `CMP-003` (*Failure Modes*): `Promotion Display Sessions` validate revocation and 30-day idle expiry first (`401 DISPLAY_SESSION_*`) before active sessions receive `403 FORBIDDEN_SCOPE`. |
| `REV-002 D6` | Answered | Reconciled via explicit two-step purge (`CTR-005` `DELETE .../moderation/users/{id}/reviews?confirm=true` → `CTR-002` `DELETE .../users/{id}?confirm=true`) and `ON DELETE RESTRICT` on `author_user_id` (`B1` fixed). |
| `REV-004 D3` | Answered | Enforced in `CTR-005` (*Mandatory Response Headers* & *Error Contract*) via `ADR-004` / `CTR-002`: `120 req/min` reads, `30 req/min` mutations, `<= 20 / 15m` failed token attempts, `X-RateLimit-*` + `Retry-After` headers, and `5m`-throttled `last_used_at` writes. |
| `REV-004 D4` | Answered | Enforced in `CTR-005` and `CMP-003` via `ADR-004`: `/api/v1/` path versioning, `camelCase` JSON, Zod-backed gated OpenAPI 3.1 publication, and strict `422 VALIDATION_ERROR` pagination, sorting, and filtering bounds. |
| `REV-004 D6` | Answered | Enforced in `CTR-005` (`DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` returning `409 CONFIRMATION_REQUIRED` when omitted) and `getCocktailTotalReviewCount(cocktailId)` supporting `CTR-004`'s `?confirmDeleteReviews=true` guard. |
| B1 | Fixed | Switched `reviews`/`review_hides` `author_user_id` FKs to `ON DELETE RESTRICT`, removed auto-purge callback, and aligned `CTR-005` bulk delete (`profilePurgeEligible`, `getUserReviewAndHideCounts`) with `CTR-002`/`DOM-001`. |
| B2 | Fixed | Added `DeletedWithRetainedHide --> NoReview : clearRetainedHide()` in `DOM-005` and `GET`/`DELETE /api/v1/moderation/hides` in `CTR-005`/`CMP-003`. |
| G1 | Fixed | Aligned `HighRaterComment` (`createdAt` + `updatedAt`) with `CTR-006`, defined all `CTR-005` in-process projections (including `getReviewsExportProjection`), and normalized `DOM-005` Invariant 9 with `CTR-007` (preserving `hiddenByActorType`). |
| G2 | Fixed | Clarified valid `hb_guest_pass` + expired `hb_identity` precedence and enforced uniform middleware-level `403 FORBIDDEN_COHOST_REQUIRED` on `DELETE /api/v1/reviews/{reviewId}`. |
| G3 | Fixed | Added moderation `reason` normalization & re-hide semantics, `moderation: null` / `hiddenByActorType` schema notes, and idempotent bulk-delete retry contract in `CTR-005`. |
| S1 | Fixed | Added `NFR-002`, `ADR-001`, `ADR-003` to `CTR-005` `governed_by` and `ADR-002`, `ADR-003`, `ADR-004` to `DOM-005` `governed_by`. |
| S2 | Fixed | Added `id ASC` tie-breakers, `\r\n` -> `\n` comment normalization, and `400`/`403`/`415`/`504` error-table alignment in `CTR-005`. |
| D1 | Deferred | `EPC` / `STR` (Reviews and Moderation epic and stories) |
| D2 | Deferred | `VER` (Reviews and Moderation verification harness) |
