---
id: STR-011
type: str
title: "Implement Co-Host API Token Management, Two-Step Guest Purge, and Gated OpenAPI Routes"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-002]
  implements: [CMP-001, CTR-002, DOM-001, DOM-002]
  governed_by: [NFR-001, NFR-004, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-002]
  informed_by: [RFC-001]
---

# STR-011: Implement Co-Host API Token Management, Two-Step Guest Purge, and Gated OpenAPI Routes

## Goal
Implement `COHOST_BROWSER`-only API Token CRUD and revocation (`/api/v1/tokens*`), Step-2 explicit two-step guest `UserProfile` purge (`DELETE /api/v1/users/{userId}?confirm=true` with row locking, `CTR-005` Review/hide count verification, and `CMP-005` avatar outbox cleanup), and the gated OpenAPI 3.1.0 discovery route (`GET /api/v1/openapi.json`). Prerequisites: `STR-007`, `STR-009`, `STR-015` (`enqueueMediaDeletions`, `triggerOutboxDrain`), `STR-026` (`getUserReviewAndHideCounts`).

## Scope
**In Scope:**

- API Token creation, paginated audit listing (with dynamic `creatorIsFormerCoHost` computation omitting `verifiedEmail`), individual revocation, and in-app revoke-all logic in `home-bar-app:src/modules/access/token-purge-service.ts`.
- Step-2 guest `UserProfile` purge logic in `home-bar-app:src/modules/access/token-purge-service.ts` invoking `CTR-005` `getUserReviewAndHideCounts(tx, userId)` (`src/modules/reviews/projections.ts`) and `CMP-005` `enqueueMediaDeletions(tx, ...)` / `triggerOutboxDrain()` (`src/modules/media/outbox.ts`).
- Next.js Route Handlers: `src/app/api/v1/tokens/route.ts` (`POST`, `GET`, `DELETE`), `src/app/api/v1/tokens/[id]/route.ts` (`DELETE`), `src/app/api/v1/users/[userId]/route.ts` (`DELETE`), and `src/app/api/v1/openapi.json/route.ts` (`GET`).
- Registering all API Token, Guest Purge, and OpenAPI schemas in `src/lib/openapi/manifest.ts` with `BearerAuth` security scheme and explicit hard-ban annotations.

**Out of Scope:**

- Step-1 bulk Review and retained-hide hard-deletion (`DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true`) and `getUserReviewAndHideCounts` implementation (owned by `EPC-005` / `CMP-003`).
- `media_deletion_outbox` worker/drain implementation (owned by `EPC-003` / `CMP-005`).
- Emergency CLI revocation (`homebar auth revoke-all-api-tokens`, owned by `EPC-001` / `STR-005`) and startup `API_TOKEN_GENERATION` reconciliation (owned by `STR-007`).
- Co-Host API Token Management UI (owned by `STR-012`).

## Target Files / Modules
- `home-bar-app:src/modules/access/token-purge-service.ts` — `createApiToken`, `listApiTokens`, `revokeApiToken`, `revokeAllApiTokens`, and `purgeGuestUserProfile`. This story does not edit `STR-010`'s `access-service.ts`.
- `home-bar-app:src/lib/openapi/manifest.ts` — appends this story's route registrations.
- `home-bar-app:src/app/api/v1/tokens/route.ts` — `POST`, `GET`, and `DELETE /api/v1/tokens` (`COHOST_BROWSER` ONLY).
- `home-bar-app:src/app/api/v1/tokens/[id]/route.ts` — `DELETE /api/v1/tokens/{id}` (`COHOST_BROWSER` ONLY).
- `home-bar-app:src/app/api/v1/users/[userId]/route.ts` — `DELETE /api/v1/users/{userId}?confirm=true` (`COHOST_BROWSER` or `API_TOKEN (admin)`).
- `home-bar-app:src/app/api/v1/openapi.json/route.ts` — `GET /api/v1/openapi.json` (`COHOST_BROWSER` or `API_TOKEN (read | write | admin)`).

## Implementation Details
1. **API Token Management (`POST`/`GET`/`DELETE /api/v1/tokens` & `DELETE /api/v1/tokens/[id]`, `CTR-002`, `DOM-002`, `REV-004 [D1]`, `[D2]`, `[D5]`):**
   - **Hard Ban 1 Authorization Policy:** `allowedPrincipals: ["COHOST_BROWSER"]`, `hardBanReason: "API_TOKEN_MANAGEMENT_REQUIRES_COHOST_BROWSER"`, `isCoHostOnly: true`, `isPromotionRoute: false`, `failureMode: "api_json"`, written `satisfies RoutePolicy`. Any `API_TOKEN` (including `admin`) returns **`403 API_TOKEN_ACTION_FORBIDDEN`**; non-Co-Host browser returns `403 FORBIDDEN_COHOST_REQUIRED` (or `401 COHOST_SESSION_EXPIRED`); active sole `DISPLAY_SESSION` returns `403 FORBIDDEN_SCOPE`.
   - **`POST /api/v1/tokens` (`201 Created`, ZERO `Idempotency-Key` Caching):**
     - Do **not** invoke `idempotency.ts` so raw secrets are never cached in `idempotency_keys` (`CTR-002`).
     - Request Zod schema:
       - `label`: required string, trimmed, `1..80` chars.
       - `scope`: required enum `"read" | "write" | "admin"`.
       - `ttlSeconds`: optional integer in `[3600, 31536000]` (`[1h, 365d]`, default `7776000` = `90d` when both `ttlSeconds` and `expiresAt` are omitted).
       - `expiresAt`: optional ISO-8601 UTC string within `[now + 3600s, now + 31536000s]`.
       - Passing **both** `ttlSeconds` and `expiresAt`, or values outside `[1h, 365d]`, MUST return **`422 VALIDATION_ERROR`** with structured `details.fields` (never clamped).
     - Generates `{ rawToken, tokenPrefix, maskedToken, tokenHash }` via `STR-007`, inserts `api_tokens` capturing `deploymentGen: getEnv().API_TOKEN_GENERATION`, `createdByUserId: auth.userProfileId`, `createdByDisplayName: auth.displayName`, `lastUsedAt: null`, `revokedAt: null`, `revokedReason: null`.
     - Returns `201 Created` with raw `token` **once** plus `{ id, label, token, tokenPrefix, maskedToken, scope, status: "active", createdAt, expiresAt, lastUsedAt: null, createdByDisplayName, creatorIsFormerCoHost: false }`. Never log `rawToken`.
   - **`GET /api/v1/tokens` (`200 OK`):**
     - Strict pagination (`limit` `1..100` default `50`, `offset` `>= 0` default `0` → `422` outside bounds) and `status` filter (`active | expired | revoked | all`, default `active`).
     - Left-joins `user_profiles` on `api_tokens.created_by_user_id = user_profiles.id` selecting `user_profiles.verified_email` **strictly server-side** (never serialized!) to compute:
       - `creatorIsFormerCoHost = row.createdByUserId === null || row.creatorVerifiedEmail === null || !getEnv().COHOST_ALLOWLIST.has(row.creatorVerifiedEmail)`.
       - Derived `status`: `"revoked"` if `revokedAt !== null || deploymentGen !== getEnv().API_TOKEN_GENERATION`; else `"expired"` if `now >= expiresAt`; else `"active"`.
     - Deterministic default sort: `created_at DESC, id DESC`.
     - Returns `ADR-004` `{ items, pagination }` with `maskedToken: "hb_tok_" + tokenPrefix + "…"` (never returning `tokenHash`, `rawToken`, or `verifiedEmail`).
   - **`DELETE /api/v1/tokens/[id]` (`200 OK`, idempotent):**
     - Validates UUIDv7 syntax (`400 BAD_REQUEST` if malformed).
     - Looks up row: nonexistent → `404 NOT_FOUND`; already revoked (`revokedAt !== null`) → `200 OK` `{ id, status: "revoked", alreadyRevoked: true, revokedAt }`; active or `Expired` → updates `revoked_at = now, revoked_reason = 'individual'`, returns `200 OK` `{ id, status: "revoked", alreadyRevoked: false, revokedAt }`.
   - **`DELETE /api/v1/tokens` (`200 OK`, idempotent):**
     - Updates all rows `WHERE revoked_at IS NULL` to `revoked_at = now, revoked_reason = 'revoke_all'`, returns `200 OK` `{ revokedCount, revokedAt }`.
2. **Step-2 Explicit Two-Step Guest `UserProfile` Purge (`DELETE /api/v1/users/[userId]?confirm=true`, `DOM-001` Invariant 7, `REV-002 [D6]`):**
   - Authorization: `allowedPrincipals: ["COHOST_BROWSER", "API_TOKEN"]`, `requiredApiTokenScope: "admin"`, `isCoHostOnly: true`, `isPromotionRoute: false`, `failureMode: "api_json"`.
   - Validate `userId` UUIDv7 syntax (`400 BAD_REQUEST` if malformed).
   - Require query parameter `confirm === "true"`; if absent or any other value, return **`409 CONFIRMATION_REQUIRED`** (`details: { requiredField: "confirm", impact: "permanently_purges_guest_profile_sessions_and_avatar" }`).
   - Execute inside a single ACID PostgreSQL transaction (`db.transaction(async (tx) => { ... })`):
     1. Lock target profile row: `SELECT id, verified_email, avatar_hash16 FROM user_profiles WHERE id = $userId FOR UPDATE`. If zero rows → throw `404 NOT_FOUND`.
     2. Evaluate `isActiveCoHost = row.verifiedEmail !== null && getEnv().COHOST_ALLOWLIST.has(row.verifiedEmail)`.
     3. Invoke `const { remainingReviews, retainedHides } = await getUserReviewAndHideCounts(tx, userId)` (`CTR-005` / `src/modules/reviews/projections.ts`).
     4. If `isActiveCoHost || remainingReviews > 0 || retainedHides > 0`, rollback and return **`409 REFERENCE_CONFLICT`** with `details: { isActiveCoHost, remainingReviews, retainedHides }` (never revealing `verifiedEmail`).
     5. Delete all `user_sessions` where `user_profile_id = $userId` (capturing `sessionsRevoked` count).
     6. Delete the `user_profiles` row (`ON DELETE RESTRICT` on `reviews`/`review_hides` acts as DB-level safety net; `ON DELETE SET NULL` preserves `api_tokens` audit rows with `created_by_user_id = NULL` and intact `created_by_display_name`).
     7. If `row.avatarHash16 !== null`, invoke `await enqueueMediaDeletions(tx, ["avatars/${userId}/${row.avatarHash16}.webp"])` and set `avatarCleanupEnqueued = true` (else `false`).
   - After transaction commits cleanly, if `avatarCleanupEnqueued`, invoke `triggerOutboxDrain()`.
   - Return `200 OK` `{ id: userId, purged: true, sessionsRevoked, avatarCleanupEnqueued }`.
3. **Gated OpenAPI 3.1.0 Discovery (`GET /api/v1/openapi.json`, `CTR-002`, `ADR-004` §1.5, `REV-004 [D4]`):**
   - Authorization: `allowedPrincipals: ["COHOST_BROWSER", "API_TOKEN"]`, `requiredApiTokenScope: "read"`, `isCoHostOnly: true`.
     - Unauthenticated → `401 AUTH_REQUIRED`.
     - Bar Guest (`GUEST_PASS` / `BAR_GUEST_AUTH_UNLOCKED`) → `403 FORBIDDEN_COHOST_REQUIRED`.
     - Active sole `DISPLAY_SESSION` → `403 FORBIDDEN_SCOPE` (after auth-before-scope check).
     - `COHOST_BROWSER` or `API_TOKEN (read | write | admin)` → `200 OK`.
   - Emits `Content-Type: application/json; charset=utf-8`, **`Cache-Control: private, no-cache`**, `Vary: Authorization, Cookie`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id` (plus `X-RateLimit-*` for `API_TOKEN` callers).
   - Generates OpenAPI `3.1.0` JSON with `buildOpenApiDocument()` imported from `src/lib/openapi/manifest.ts` (so no route depends on another having been loaded), containing strictly static schemas, `BearerAuth` security scheme, scope requirements, error taxonomy, and API Token hard-ban annotations — **zero** live household data, emails, House Codes, or secrets.

## Acceptance Criteria
- [ ] `POST`, `GET`, and `DELETE /api/v1/tokens*` reject every `API_TOKEN` (including `admin`) with `403 API_TOKEN_ACTION_FORBIDDEN` (`details.reason` populated).
- [ ] `POST /api/v1/tokens` defaults `ttlSeconds` to `7776000` (`90d`), strictly enforces `[3600, 31536000]` (`422 VALIDATION_ERROR` outside bounds or when both `ttlSeconds` and `expiresAt` are supplied), returns the raw `hb_tok_*` secret once, and writes zero rows to `idempotency_keys`.
- [ ] `GET /api/v1/tokens` returns `creatorIsFormerCoHost: true` when the creating Co-Host is removed from `COHOST_ALLOWLIST` or their `UserProfile` was purged (`created_by_user_id IS NULL`), while keeping `createdByDisplayName` intact and exposing zero emails or hashes.
- [ ] `DELETE /api/v1/tokens/{id}` and `DELETE /api/v1/tokens` immediately invalidate target tokens (`0` subsequent requests accepted), revoke `Expired` rows cleanly, and return `200 OK` (`alreadyRevoked: true`) on repeat deletion of an existing revoked token.
- [ ] `DELETE /api/v1/users/{userId}` returns `409 CONFIRMATION_REQUIRED` without `?confirm=true`, returns `409 REFERENCE_CONFLICT` with `{ isActiveCoHost, remainingReviews, retainedHides }` when target is an active Co-Host or has `> 0` Reviews or `> 0` retained hides, and when eligible atomically deletes `user_sessions` + `user_profiles` + enqueues `avatars/{userId}/{avatarHash16}.webp` into `media_deletion_outbox` + preserves historical `api_tokens` rows via `ON DELETE SET NULL`.
- [ ] `GET /api/v1/openapi.json` returns `200 OK` valid OpenAPI `3.1.0` JSON with `Cache-Control: private, no-cache` for `COHOST_BROWSER` and `read`/`write`/`admin` `API_TOKEN`s, `401 AUTH_REQUIRED` for unauthenticated callers, `403 FORBIDDEN_COHOST_REQUIRED` for Bar Guests, and `403 FORBIDDEN_SCOPE` for sole `DISPLAY_SESSION`.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Guest submits a new Review concurrently while Co-Host calls `DELETE /api/v1/users/{userId}?confirm=true` | `SELECT ... FOR UPDATE` on `user_profiles` serializes against concurrent Review commits (and `ON DELETE RESTRICT` on `reviews`/`review_hides` guarantees database integrity), returning `409 REFERENCE_CONFLICT` rather than orphaned rows. |
| `DELETE /api/v1/users/{userId}?confirm=true` called for a guest with `avatar_hash16 = null` | Purges `user_sessions` and `user_profiles` cleanly without calling `enqueueMediaDeletions`, returning `avatarCleanupEnqueued: false`. |
| `DELETE /api/v1/users/{userId}?confirm=true` called by `API_TOKEN (write)` | Rejected with `403 API_TOKEN_INSUFFICIENT_SCOPE` (`requiredScope: "admin"`, `actualScope: "write"`). |
| `POST /api/v1/tokens` receives `ttlSeconds: 3599` or `ttlSeconds: 31536001` or `expiresAt` > 365 days out | Rejected with `422 VALIDATION_ERROR` listing min `3600` and max `31536000` (never clamped). |
| `DELETE /api/v1/tokens/{nonexistentUuid}` | Returns `404 NOT_FOUND` (only after `COHOST_BROWSER` auth succeeds). |
| `GET /api/v1/tokens` queried after `API_TOKEN_GENERATION` bump before startup reconciliation completes | Derived `status` evaluates `deploymentGen !== getEnv().API_TOKEN_GENERATION` as `"revoked"`, so `status=active` immediately returns `0` stale-generation tokens. |
| OpenAPI `hb_pair_poll` security and exact operation list assertion *(routed from `STR-010` review `COR-N2`, `COR-N3`)* | Document `hb_pair_poll` cookie security on `POST /api/v1/promotion/pairings/claim` and assert the exact expected `EPC-002` `/api/v1/*` method + path list in `T24`. |

## Verification
- Verified by `VER-002` cases `T21` (API Token CRUD, Hard Ban 1 for `admin` `API_TOKEN`, `[3600, 31536000]` `422` bounds, show-once secret, zero `idempotency_keys` caching, `creatorIsFormerCoHost` badge), `T22` (immediate individual & revoke-all API Token revocation including `Expired -> Revoked` & idempotency), `T23` (Step-2 guest `UserProfile` purge `409 CONFIRMATION_REQUIRED`, `409 REFERENCE_CONFLICT` for active Co-Host / Reviews / retained hides, atomic session + profile delete + avatar outbox + `ON DELETE SET NULL` + export exclusion), and `T24` (gated `GET /api/v1/openapi.json` matrix & OpenAPI 3.1.0 schema validity with zero live data).
