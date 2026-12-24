---
id: STR-027
type: str
title: "Implement Review List, Author Upsert, and Self-Delete Routes Preserving Retained Hides"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-005]
  implements: [CMP-003, CTR-005, DOM-005]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-005]
  informed_by: [RFC-001]
---

# STR-027: Implement Review List, Author Upsert, and Self-Delete Routes Preserving Retained Hides

## Goal

Implement the transactional author Review domain service (`home-bar-app:src/modules/reviews/review-service.ts`) and the three public/author HTTP Route Handlers (`GET /api/v1/cocktails/[cocktailId]/reviews`, `PUT /api/v1/cocktails/[cocktailId]/reviews/me`, and `DELETE /api/v1/cocktails/[cocktailId]/reviews/me`), enforcing `0.5`-star and `\r\n`-normalized `1000`-code-point plain-text validation, transactional `(cocktail_id, author_user_id)` locking that preserves retained `review_hides` across edits and self-deletes (`DeletedWithRetainedHide`), Hard Ban 3 (`API_TOKEN` → `403 API_TOKEN_ACTION_FORBIDDEN`), stale `hb_identity` + valid `hb_guest_pass` precedence, Makeable/un-Makeable Cocktail independence, and `400 BAD_REQUEST` cookie CSRF verification.

## Scope

**In Scope:**

- Shared plain-text normalization (`normalizePlainText`) and half-star validation (`parseRatingToHalfStars`) plus transactional `upsertOwnReview` and `deleteOwnReview` services in `home-bar-app:src/modules/reviews/review-service.ts`.
- Next.js App Router Route Handler `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/reviews/route.ts` (`GET`).
- Next.js App Router Route Handler `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/reviews/me/route.ts` (`PUT`, `DELETE`).
- OpenAPI 3.1.0 registration of all three endpoints, Zod request/response schemas, error envelopes, and Hard Ban 3 annotations in `home-bar-app:src/lib/openapi/registry.ts`.

**Out of Scope:**

- Co-Host / `admin` `API Token` moderation queue, soft-hide, un-hide, retained-hide clearance, hard-delete, and Step-1 guest bulk removal routes (`STR-028`).
- In-process projections (`STR-026`) and Drizzle schema (`STR-025`).
- Centralized `authenticateRequest` middleware (`EPC-002` / `STR-009`) and `getCocktailSummary` (`EPC-004` / `STR-019`).
- Cocktail detail Review Form UI (`STR-029`).

## Target Files / Modules

- `home-bar-app:src/modules/reviews/review-service.ts` — Shared `normalizePlainText`, `parseRatingToHalfStars`, lock helpers `lockAuthorReviews(tx, authorUserId, mode)` and `lockReviewPair(tx, cocktailId, authorUserId)`, `upsertOwnReview`, and `deleteOwnReview`.
- `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/reviews/route.ts` — `GET /api/v1/cocktails/{cocktailId}/reviews` handler + OpenAPI registration.
- `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/reviews/me/route.ts` — `PUT` and `DELETE /api/v1/cocktails/{cocktailId}/reviews/me` handlers + OpenAPI registration.
- `home-bar-app:src/lib/openapi/manifest.ts` — Appends the three Review route registrations.

## Implementation Details

1. **Shared Text Normalization, Half-Star Validation & Pair Locking (`src/modules/reviews/review-service.ts`):**
   - **`normalizePlainText(raw: string | null | undefined, maxCodePoints: number, fieldName: string): string | null`** *(exported for reuse by `STR-028`'s moderation `reason` field)*:
     1. If `raw === null || raw === undefined`, return `null`.
     2. Normalize line endings **prior to** length checks: `raw.replace(/\r\n/g, "\n").replace(/\r/g, "\n")` (`CTR-005`, `DOM-005`).
     3. Strip ASCII control characters except `\n`: `.replace(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/g, "")`.
     4. Trim leading and trailing whitespace (`.trim()`).
     5. Apply Unicode NFC normalization (`.normalize("NFC")`).
     6. If empty (`normalized.length === 0`), return `null` (satisfying PostgreSQL `CHECK (comment IS NULL OR char_length(comment) BETWEEN 1 AND 1000)`).
     7. Count Unicode code points via `Array.from(normalized).length` (NOT UTF-16 `.length`, matching PostgreSQL `char_length()`). If `> maxCodePoints` (`1000` for `comment`), throw ``validationError([{ field: fieldName, code: "too_big", message: `Must be at most ${maxCodePoints} characters.` }])`` (`422 VALIDATION_ERROR`). Every validation issue has the shape `{ field, code, message }`.
     8. Store strictly as plain text (zero HTML sanitization mutations that alter user text; XSS prevention is enforced via plain-text storage + React output escaping in `STR-029`).
   - **`parseRatingToHalfStars(rating: unknown): number`:**
     - Require `typeof rating === "number" && Number.isFinite(rating)` and compute `halfStars = rating * 2`.
     - Require `Number.isInteger(halfStars) && halfStars >= 2 && halfStars <= 10`; otherwise throw `422 VALIDATION_ERROR` (`details.fields` with `field: "rating"`). Rejects `0.5`, `3.3`, `5.5`, `NaN`, strings, and `null`.
   - **Two-level advisory lock order (`DOM-005` Invariant 2):** every transaction that mutates `reviews` or `review_hides` takes the author lock **first**, then the pair lock, always in that order.
     - **`lockAuthorReviews(tx: DbTransaction, authorUserId: string, mode: "shared" | "exclusive"): Promise<void>`** *(exported for `STR-028`)*: `SELECT pg_advisory_xact_lock_shared(hashtextextended($1, 0))` (shared) or `pg_advisory_xact_lock(...)` (exclusive) with key `'author:' || authorUserId`. Single-pair mutations take it `shared`, so they do not block each other; `STR-028`'s `bulkRemoveUserReviews` takes it `exclusive`, so no upsert or hide for that author can interleave with a purge, including on pairs that do not exist yet.
   - **`lockReviewPair(tx: DbTransaction, cocktailId: string, authorUserId: string): Promise<void>`** *(exported for reuse by `STR-028`)*:
     - Executes `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))` with deterministic key `` `${cocktailId}:${authorUserId}` ``. Acquiring a transaction-scoped advisory lock serializes concurrent duplicate `PUT .../reviews/me`, `DELETE .../reviews/me`, `moderateHide`, `moderateUnhide`, `clearRetainedHide`, and `moderateHardDelete` on the same `(cocktail_id, author_user_id)` pair even when neither `reviews` nor `review_hides` row exists yet (`DOM-005` Invariant 2).
     - Wrap transactional mutations in a 1-retry helper for transient PostgreSQL serialization/deadlock errors (`SQLSTATE 40001` / `40P01`), mapping unrecovered transient DB errors to `503 SERVICE_UNAVAILABLE` (`retryable: true`).
2. **Route 1: `GET /api/v1/cocktails/[cocktailId]/reviews` (`src/app/api/v1/cocktails/[cocktailId]/reviews/route.ts`):**
   - **Auth Policy (`authenticateRequest(req, policy)` from `STR-009`):**
     ```ts
     const LIST_REVIEWS_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER", "GUEST_PASS", "BAR_GUEST_AUTH_UNLOCKED", "API_TOKEN"],
       requiredApiTokenScope: "read",
       isPromotionRoute: false,
       isCheckIn: false,
       rateLimitBucket: "api_read",
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
     - **Stale `hb_identity` + valid `hb_guest_pass` (`CTR-005`, `STR-009`):** `authenticateRequest` clears stale `hb_identity` (`Set-Cookie: hb_identity=; Max-Age=0`), resolves `principalType: "GUEST_PASS"` (`userProfileId: null`), and returns `200 OK` with `viewerReview: null` while forwarding all `auth.setCookieHeaders`.
     - **Active `DISPLAY_SESSION`:** rejected with `403 FORBIDDEN_SCOPE` strictly after `401 DISPLAY_SESSION_*` auth-before-scope check.
   - **Parameter Validation:**
     - Validate `cocktailId` path param is a valid UUID (`400 BAD_REQUEST` if malformed).
     - Parse `limit` (`1..100`, default `50`) and `offset` (`>= 0`, default `0`) via `parsePaginationParams` (`STR-003`, strict `422`, never clamped).
     - Parse `sort` via `parseSortParam(searchParams, ["-updatedAt", "updatedAt", "-rating", "rating"], "-updatedAt")` (`422` on unknown key).
   - **Execution & Response (`200 OK`):**
     - Verify Cocktail exists via `CTR-003` `getCocktailSummary(cocktailId)` (no transaction is open here; `src/modules/catalog/projections.ts`) — works identically on Makeable and un-Makeable Cocktails. If `null`, return `404 NOT_FOUND`.
     - Determine `viewerUserId = auth.principalType === "COHOST_BROWSER" || auth.principalType === "BAR_GUEST_AUTH_UNLOCKED" ? auth.userProfileId : null`.
     - Call `listVisibleReviews(cocktailId, { limit, offset, sort, viewerUserId })` (`STR-026`).
     - Emit `200 OK` with `buildApiJsonHeaders(requestId, auth.rateLimitHeaders)` (`Cache-Control: no-store`, `Vary: Authorization, Cookie`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, plus `X-RateLimit-*` for `API_TOKEN` callers) and any `auth.setCookieHeaders`.
3. **Route 2: `PUT /api/v1/cocktails/[cocktailId]/reviews/me` (`src/app/api/v1/cocktails/[cocktailId]/reviews/me/route.ts`):**
   - **Auth & Hard Ban 3 Policy (`authenticateRequest(req, policy)`):**
     ```ts
     const AUTHOR_REVIEW_MUTATION_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER", "BAR_GUEST_AUTH_UNLOCKED", "GUEST_PASS"],
       hardBanReason: "review_authorship_requires_google_profile",
       isPromotionRoute: false,
       isCheckIn: false,
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
     - `GUEST_PASS` is listed only so the handler can answer it precisely: immediately after `authenticateRequest`, if `auth.principalType === "GUEST_PASS"`, throw `401 GOOGLE_AUTH_REQUIRED` with `auth.setCookieHeaders` forwarded on the error response. No database work runs.
     - **Any `API_TOKEN` (`read`, `write`, or `admin`):** returns **`403 API_TOKEN_ACTION_FORBIDDEN`** with `details: { reason: "review_authorship_requires_google_profile" }` (`ADR-002` Hard Ban 3).
     - **Anonymous `GUEST_PASS` or valid `GUEST_PASS` + stale/expired/revoked `hb_identity`:** returns **`401 GOOGLE_AUTH_REQUIRED`** (clearing stale `hb_identity` while preserving `hb_guest_pass`).
     - **Expired/epoch-revoked `hb_guest_pass` (even with valid `hb_identity`):** returns `401 GUEST_PASS_EXPIRED` or `401 GUEST_PASS_REVOKED` (preserving `hb_identity`).
     - **Cookie CSRF `Origin`/`Referer` mismatch:** returns **`400 BAD_REQUEST`** with `details: { reason: "csrf_origin_mismatch" }` (never `403 FORBIDDEN_SCOPE`, `REV-009 [G3]`).
   - **Payload Validation:**
     - Validate `cocktailId` path param UUID (`400 BAD_REQUEST` if malformed).
     - Enforce `Content-Type` starts with `application/json` (`415 UNSUPPORTED_MEDIA_TYPE` otherwise); parse JSON body (`400 BAD_REQUEST` on malformed JSON or non-object payload).
     - Validate `rating` via `parseRatingToHalfStars(body.rating)` and optional `comment` (`string | null | undefined`, rejecting non-string/non-null types with `422`) via `normalizePlainText(body.comment, 1000, "comment")`.
   - **Transactional Upsert (`upsertOwnReview`):**
     - Inside `db.transaction(async (tx) => { ... })`:
       1. `await lockAuthorReviews(tx, auth.userProfileId, "shared")`, then `await lockReviewPair(tx, cocktailId, auth.userProfileId)`.
       2. Check Cocktail existence (`getCocktailSummary(cocktailId, tx)` — zero Makeable filter!). If missing → throw `404 NOT_FOUND`.
       3. Query `review_hides` for `(cocktail_id = $cocktailId, author_user_id = $authorUserId)`:
          - `const visibility: "visible" | "hidden" = existingHide ? "hidden" : "visible"`.
       4. Query existing `reviews` row for `(cocktail_id, author_user_id)`:
          - If absent (**`NoReview -> Visible`** OR **`DeletedWithRetainedHide -> Hidden`**): insert new `reviews` row with `id: uuidv7()`, `ratingHalfStars`, `comment`, `visibility`, `createdAt: now`, `updatedAt: now`; `created = true`.
          - If present (**`Visible -> Visible`** OR **`Hidden -> Hidden`**): update `rating_half_stars`, `comment`, `visibility`, and `updated_at = now` in place (strictly preserving `id` and `created_at`); `created = false`.
          - Map PostgreSQL FK violation `23503` by constraint name: `reviews_cocktail_id_fkey` (concurrent Cocktail hard-delete) → `404 NOT_FOUND`; `reviews_author_user_id_fkey` (concurrent Step-2 guest purge, `STR-011`) → `401 GOOGLE_AUTH_REQUIRED`. Never `500`.
       5. Recompute `aggregate` via `getAggregateRatings([cocktailId], tx)` and hydrate `author` via `getUserProfilePublic(auth.userProfileId, tx)` (`CTR-002`; all lookups use `tx`, never a second pool connection).
     - Return **`201 Created`** when `created === true` or **`200 OK`** when `created === false` with exact `CTR-005` body `{ review: { id, cocktailId, author, rating, comment, visibility, createdAt, updatedAt }, aggregate }`, `buildApiJsonHeaders(requestId)`, and any `auth.setCookieHeaders`.
4. **Route 3: `DELETE /api/v1/cocktails/[cocktailId]/reviews/me` (`src/app/api/v1/cocktails/[cocktailId]/reviews/me/route.ts`):**
   - Uses identical `AUTHOR_REVIEW_MUTATION_POLICY` (Hard Ban 3, `401 GOOGLE_AUTH_REQUIRED`, CSRF `400`).
   - Validates `cocktailId` path param UUID (`400 BAD_REQUEST` if malformed).
   - **Transactional Self-Delete (`deleteOwnReview`):**
     - Inside `db.transaction(async (tx) => { ... })`:
       1. `await lockAuthorReviews(tx, auth.userProfileId, "shared")`, then `await lockReviewPair(tx, cocktailId, auth.userProfileId)`.
       2. Check Cocktail existence (`getCocktailSummary(cocktailId, tx)` → `404 NOT_FOUND` if missing).
       3. Execute `DELETE FROM reviews WHERE cocktail_id = $cocktailId AND author_user_id = $authorUserId RETURNING id`. **NEVER** delete or mutate `review_hides` (`Visible -> NoReview`, **`Hidden -> DeletedWithRetainedHide`** per `DOM-005` Invariant 3 & `REV-002 [B1]`).
       4. If `0` rows deleted → throw `404 NOT_FOUND`.
       5. Recompute `aggregate` via `getAggregateRatings([cocktailId], tx)`.
     - Return `200 OK` with exact `CTR-005` body `{ deleted: true, cocktailId, aggregate }`, `buildApiJsonHeaders(requestId)`, and any `auth.setCookieHeaders`.
5. **OpenAPI 3.1.0 Registration (`src/lib/openapi/registry.ts` + `manifest.ts`):**
   - Register `GET /api/v1/cocktails/{cocktailId}/reviews`, `PUT /api/v1/cocktails/{cocktailId}/reviews/me`, and `DELETE /api/v1/cocktails/{cocktailId}/reviews/me` with exact Zod request/response schemas, query parameters, `ADR-004` error codes, and explicit `API Token` Hard Ban 3 annotation on `/reviews/me`.

## Acceptance Criteria

- [ ] `GET /api/v1/cocktails/{cocktailId}/reviews` returns `200 OK` with `aggregate`, `viewerReview`, `items` (`visible` only), and strict `pagination` for `COHOST_BROWSER`, `GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED`, and `API_TOKEN (read|write|admin)`, emitting `X-RateLimit-*` for tokens and `404 NOT_FOUND` for unknown `cocktailId`.
- [ ] When a browser sends a valid `hb_guest_pass` plus an expired/revoked `hb_identity`, `GET .../reviews` returns `200 OK` with `viewerReview: null` and emits `Set-Cookie: hb_identity=; Max-Age=0`, while `PUT` and `DELETE .../reviews/me` return `401 GOOGLE_AUTH_REQUIRED` (clearing stale `hb_identity` while preserving `hb_guest_pass`).
- [ ] `PUT .../reviews/me` creates a single Review (`201 Created`) on both Makeable and un-Makeable Cocktails, updates in place (`200 OK`, preserving `id` and `createdAt`) on subsequent submissions, enforces exact `0.5`-star steps in `[1.0, 5.0]`, normalizes `\r\n`/`\r` → `\n` before checking the `1000`-code-point cap, strips control chars except `\n`, applies NFC, and stores whitespace-only comments as `null`.
- [ ] Editing an existing `hidden` Review keeps `visibility: "hidden"`; self-deleting a `hidden` Review (`DELETE .../reviews/me`) removes the `reviews` row while strictly retaining `review_hides` (`DeletedWithRetainedHide`), and resubmitting a new Review via `PUT .../reviews/me` inserts it directly with `visibility: "hidden"` (`0` self-unhide bypasses).
- [ ] Any `API_TOKEN` (`read`, `write`, or `admin`) calling `PUT` or `DELETE .../reviews/me` receives `403 API_TOKEN_ACTION_FORBIDDEN` (`details: { reason: "review_authorship_requires_google_profile" }`).
- [ ] Cookie-authenticated `PUT` / `DELETE .../reviews/me` with mismatched or missing `Origin`/`Referer` returns `400 BAD_REQUEST` (`details: { reason: "csrf_origin_mismatch" }`, never `403 FORBIDDEN_SCOPE`).
- [ ] Active sole `DISPLAY_SESSION` receives `403 FORBIDDEN_SCOPE` (after `401 DISPLAY_SESSION_*` auth-before-scope check) on all three endpoints.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `PUT .../reviews/me` receives `rating: 3.3`, `0.5`, `5.5`, or `"4.5"` | `422 VALIDATION_ERROR` with `details.fields` identifying `rating`; zero DB writes. |
| `comment` contains `500` lines joined by `\r\n` totaling `1000` chars after `\r\n` → `\n` (which was `1499` chars with `\r\n`) | `\r\n` normalized to `\n` BEFORE length check → accepted (`201`/`200`) with `1000` code points stored. |
| `comment` contains `1001` Unicode code points (after `\r\n` → `\n` and trimming) | `422 VALIDATION_ERROR` with `details.fields` (`field: "comment"`). |
| `PUT .../reviews/me` sent with `Content-Type: text/plain` or malformed JSON | `415 UNSUPPORTED_MEDIA_TYPE` (non-JSON `Content-Type`) or `400 BAD_REQUEST` (malformed JSON). |
| Concurrent duplicate `PUT .../reviews/me` or simultaneous `PUT .../reviews/me` vs. Co-Host `POST .../hide` | `lockReviewPair` serializes transactions on `(cocktail_id, author_user_id)`, guaranteeing `<= 1` Review row and `0` visibility–tombstone drift. |
| `DELETE .../reviews/me` called twice sequentially | First call returns `200 OK` `{ deleted: true, cocktailId, aggregate }`; second call returns `404 NOT_FOUND`. |
| Author's `user_profiles` row purged (Step 2) while `PUT .../reviews/me` is in flight | `23503` on `reviews_author_user_id_fkey` → `401 GOOGLE_AUTH_REQUIRED`; nothing persisted. |
| Target Cocktail hard-deleted concurrently during `PUT .../reviews/me` | Transaction detects missing Cocktail / FK `23503`, rolls back cleanly, and returns `404 NOT_FOUND`. |
| `GET .../reviews` called with `?limit=101`, `?offset=-1`, or `?sort=dropTable` | Strict `422 VALIDATION_ERROR` via `parsePaginationParams` / `parseSortParam` (never clamped). |
| Non-space whitespace comments (`"\n\t\u00A0"`) *(routed from `STR-026` review `DI-N1`)* | Preserve `normalizePlainText` order (strip control characters, `.trim()`, empty → `null`) and add a test proving `"\n\t\u00A0"` stores as `null` so SQL `btrim` and JS `.trim()` never disagree. |
| Concurrent guest purge `23503` & OpenAPI `T24` filter *(routed from `STR-011` review `DI-N3`, `COR-N3`)* | Keep explicit `23503` handling when a Review insert waits on a concurrent guest purge lock; if this is the first story after `EPC-002` to register routes in `src/lib/openapi/manifest.ts`, filter `T24` in `tests/access/routes-tokens-purge-openapi.integration.test.ts` to `EPC-002` paths. |
| Concurrent Cocktail hard-delete `23503` → `404` *(routed from `STR-021` PR #87 review `DI-N1`)* | A concurrent `PUT .../reviews/me` waiting on `DELETE /api/v1/cocktails/{id}` fails with SQLSTATE `23503` (`reviews_cocktail_id_fkey`) once the delete commits; ensure `STR-027` maps that FK violation to `404 NOT_FOUND` and `VER-005` exercises the HTTP-level race alongside `VER-004`'s SQL probe. |

## Verification

- Story prerequisites: `STR-003`, `STR-007`, `STR-009`, `STR-019` (`getCocktailSummary`), `STR-025`, `STR-026`.
- Verified by `VER-005` cases `T8`–`T14` in `home-bar-app:tests/reviews/review-routes.integration.test.ts` (1-per-user upsert `201`/`200`, `0.5`-star & `\r\n` `1000`-code-point normalization, un-Makeable Cocktail review, retained hide persistence across edit & self-delete/resubmit, concurrent upsert vs. hide locking, Hard Ban 3 for all `API_TOKEN` scopes, stale `hb_identity` + valid `hb_guest_pass` precedence, CSRF `400`, and `DISPLAY_SESSION` auth-before-scope).
