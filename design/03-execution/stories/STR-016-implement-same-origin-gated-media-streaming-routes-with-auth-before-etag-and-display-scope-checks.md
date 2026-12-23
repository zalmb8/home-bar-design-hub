---
id: STR-016
type: str
title: "Implement Same-Origin Gated Media Streaming Routes with Auth-Before-ETag and Display Scope Checks"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-003]
  implements: [CMP-005, CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-003]
  informed_by: [RFC-001]
---

# STR-016: Implement Same-Origin Gated Media Streaming Routes with Auth-Before-ETag and Display Scope Checks

## Goal

Implement the same-origin authenticated WebP media streaming service and Next.js Route Handlers (`GET /api/v1/media/cocktails/{photoId}/{variant}` and `GET /api/v1/media/avatars/{userId}/{avatarHash16}`) enforcing strict auth-before-`ETag` `304`, `DISPLAY_SESSION` scope-before-`404`, route-aware multi-cookie precedence, private browser/API caching headers, and zero-buffer streaming from `MediaBlobStore`.

## Scope

**In Scope:**

- Shared media streaming service (`src/modules/media/media-streaming.ts`) implementing Cocktail Photo and reviewer avatar authorization, per-caller eligibility scoping via `CTR-002`/`CTR-003`/`CTR-005`/`CTR-006` in-process projections, strong immutable `ETag` matching (`304 Not Modified` with zero R2 read), header construction, and zero-buffer `Readable.toWeb` streaming with client-abort stream teardown.
- Route Handler `GET /api/v1/media/cocktails/[photoId]/[variant]/route.ts` and Route Handler `GET /api/v1/media/avatars/[userId]/[avatarHash16]/route.ts`.
- Integration with `CMP-001` `authenticateRequest(req, routePolicy)` (`isPromotionRoute: false`, `isCheckIn: false`, `failureMode: "api_json"`, `rateLimitBucket: "api_read"` `120 req/min` burst `30` per `apiTokenId` with `5m`-throttled `last_used_at`), forwarding any stale-cookie `Set-Cookie: ...; Max-Age=0` headers onto `200`, `304`, and error responses.
- Registration of both `GET /api/v1/media/*` routes, parameters, binary `image/webp` responses, and error codes via `STR-003`'s registry, appended to `src/lib/openapi/manifest.ts` (`GET /api/v1/openapi.json`).

**Out of Scope:**

- `authenticateRequest` implementation, cookie verification, and rate-limit stores (owned by `CMP-001` in `STR-009`).
- `/api/v1/cocktails/{cocktailId}/photos*` upload/reorder/delete HTTP routes (owned exclusively by `CMP-002` / `CTR-004` in `EPC-004`).
- Promotion Display Client Cache API storage (`homebar-promo-media-v1`) and `ObjectURL` eviction (owned by `CMP-004` in `EPC-006`).
- `POST /api/v1/admin/export` backup streaming route (owned by `STR-017`).

## Story Dependencies

`STR-003` (errors, `buildGatedMediaHeaders`, OpenAPI manifest), `STR-004`, `STR-007` (`CTR-002` `getUserProfilePublic`), `STR-009` (`authenticateRequest`, `RoutePolicy`), `STR-013`, `STR-014`, `STR-019` (`CTR-003`), `STR-026` (`CTR-005`), `STR-030` (`CTR-006`). The default adapters import those projection modules, so this story lands after them; injection is for tests only.

## Target Files / Modules

- `home-bar-app:src/modules/media/media-streaming.ts` — Core media gating, `ETag` matching, projection wiring, and zero-buffer streaming handlers (`handleCocktailPhotoMediaRequest`, `handleAvatarMediaRequest`).
- `home-bar-app:src/app/api/v1/media/cocktails/[photoId]/[variant]/route.ts` — Next.js App Router `GET` handler + OpenAPI 3.1 route registration.
- `home-bar-app:src/app/api/v1/media/avatars/[userId]/[avatarHash16]/route.ts` — Next.js App Router `GET` handler + OpenAPI 3.1 route registration.

- `home-bar-app:src/lib/openapi/manifest.ts` — Append both route registrations.

## Implementation Details

1. **Mandatory Auth-Before-`ETag` and Multi-Cookie Policy (`CTR-002`, `CTR-007` Rules 1–3, `REV-009 [G1]`):**
   - Both routes invoke `authenticateRequest(req, routePolicy)` **as the very first operation**—strictly before reading `If-None-Match`, validating path parameters, querying photo/avatar existence (`404`), or calling `MediaBlobStore.getStream`:
     ```ts
     const MEDIA_ROUTE_POLICY = {
       allowedPrincipals: [
         "GUEST_PASS",
         "BAR_GUEST_AUTH_UNLOCKED",
         "COHOST_BROWSER",
         "DISPLAY_SESSION",
         "API_TOKEN",
       ],
       requiredApiTokenScope: "read",
       isPromotionRoute: false,
       isCheckIn: false,
       rateLimitBucket: "api_read",
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
   - `RoutePolicy` comes from `src/modules/access/types.ts`. No locked-guest flag exists or is needed: because `isPromotionRoute` is `false` and `allowedPrincipals` includes `"DISPLAY_SESSION"`, `STR-009` automatically falls `BAR_GUEST_AUTH_LOCKED` through to `hb_display` with auth-before-scope.
   - **Zero credential mixing (`ADR-002`):** When `Authorization: Bearer` is present, `authenticateRequest` evaluates only the `API Token` and never falls back to browser cookies.
   - **Route-aware multi-cookie precedence (`isPromotionRoute: false`):**
     - Valid unlocked `COHOST_BROWSER` or valid active `hb_guest_pass` (`GUEST_PASS` / `BAR_GUEST_AUTH_UNLOCKED`) takes precedence over a coexisting `hb_display` cookie (clearing any expired/revoked `hb_identity` or expired/epoch-revoked `hb_guest_pass` via `Set-Cookie: ...; Max-Age=0`), so pairing a Co-Host's or guest's browser never breaks Catalog Viewer `thumb`/`detail` photos or avatars.
     - Whenever no valid unlocked `COHOST_BROWSER` or `hb_guest_pass` authorizes the request and `hb_display` is present—including alongside a just-cleared expired/epoch-revoked `hb_guest_pass`/`hb_identity` or alongside `BAR_GUEST_AUTH_LOCKED` (so a paired household tablet survives House Code rotation per `NFR-003`)—`authenticateRequest` evaluates `hb_display` in strict **auth-before-scope** order: verifying revocation and `now - COALESCE(last_check_in_at, created_at) > 30 days` FIRST (`401 DISPLAY_SESSION_INVALID | DISPLAY_SESSION_REVOKED | DISPLAY_SESSION_EXPIRED` + clearing `hb_display`).
   - Every value in `auth.setCookieHeaders` (stale-cookie clears) and `auth.rateLimitHeaders` MUST be appended onto the outgoing `200`, `304`, or error response.
   - Every `4xx`/`5xx` error returns `ADR-004` JSON (`Content-Type: application/json; charset=utf-8`, `Cache-Control: no-store`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`)—never an HTML login redirect (`NFR-001`).

2. **Cocktail Photo Route Evaluation (`GET /api/v1/media/cocktails/{photoId}/{variant}`):**
   - **Step 1 (Auth):** Run `authenticateRequest(req, MEDIA_ROUTE_POLICY)`. Return immediately on `401`/`403`/`429`.
   - **Step 2 (`DISPLAY_SESSION` Scope-Before-`404` & Scope-Before-`400`):**
     - If `auth.principalType === "DISPLAY_SESSION"`:
       1. If `variant !== "display"` (`thumb`, `detail`, or any invalid string) → return **`403 FORBIDDEN_SCOPE`** immediately (zero DB/R2 read; `hb_display` cookie preserved; Display Client MUST NOT wipe cache).
       2. If `photoId` is not a valid UUIDv7 string → return **`403 FORBIDDEN_SCOPE`** (preventing arbitrary probing).
       3. Call `CTR-003` `getMediaEligibility(photoId)`. If `null`, `!eligibility.isHero`, or `!eligibility.isMakeable` → return **`403 FORBIDDEN_SCOPE`** (strictly before `404 NOT_FOUND`).
       4. Call `CTR-006` `isCocktailExcludedFromPromotion(eligibility.cocktailId)`. If `true` → return **`403 FORBIDDEN_SCOPE`**.
   - **Step 3 (Non-Display Path Validation & Existence):**
     - For `GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED`, `COHOST_BROWSER`, and `API_TOKEN (read|write|admin)`:
       1. Validate `photoId` is a valid UUIDv7 and `variant` ∈ `{"thumb", "detail", "display"}` → otherwise return **`400 BAD_REQUEST`**.
       2. Call `CTR-003` `getMediaEligibility(photoId)`. If `null` → return **`404 NOT_FOUND`**.
   - **Step 4 (Immutable `ETag` Short-Circuit — Strictly After Auth & Scope):**
     - Compute strong `etag = \`"c-\${photoId}-\${variant}"\``.
     - If `matchesIfNoneMatch(req.headers.get("if-none-match"), etag)` is `true`:
       - Return **`304 Not Modified`** with empty body and zero `MediaBlobStore.getStream` call.
   - **Step 5 (Zero-Buffer Streaming `200 OK`):**
     - Key: `cocktails/${eligibility.cocktailId}/${photoId}/${variant}.webp` (matching `eligibility.variants[variant]`).
     - Open `const obj = await blobStore.getStream(key)`.
     - If `obj === null`: log error with `requestId` and key; return `503 SERVICE_UNAVAILABLE` (`retryable: true`) for `DISPLAY_SESSION` (so display backs off cleanly without wiping) or `404 NOT_FOUND` for non-display callers. If `getStream` throws a transient storage error, return `503 SERVICE_UNAVAILABLE` (`Cache-Control: no-store`, `retryable: true`).
     - Wire `req.signal.addEventListener("abort", () => obj.stream.destroy(), { once: true })` and wrap `obj.stream` with `Readable.toWeb(obj.stream)` so bytes stream straight from R2 to the HTTP socket with zero full-file RAM buffering.

3. **Reviewer Avatar Route Evaluation (`GET /api/v1/media/avatars/{userId}/{avatarHash16}`):**
   - **Step 1 (Auth):** Run `authenticateRequest(req, MEDIA_ROUTE_POLICY)`. Return immediately on `401`/`403`/`429`.
   - **Step 2 (`DISPLAY_SESSION` Scope-Before-`404` & Scope-Before-`400`):**
     - If `auth.principalType === "DISPLAY_SESSION"`:
       1. If `userId` is not a valid UUIDv7 or `!/^[0-9a-f]{16}$/.test(avatarHash16)` → return **`403 FORBIDDEN_SCOPE`**.
       2. Fetch `profile = await getUserProfilePublic(userId)` (`CTR-002`). If `!profile || profile.avatarHash16 !== avatarHash16` → return **`403 FORBIDDEN_SCOPE`**.
       3. Fetch `visibility = await getAvatarReviewVisibility(userId)` (`CTR-005`). If `visibility.eligibleHighRaterCocktailIds.length === 0` → return **`403 FORBIDDEN_SCOPE`**.
       4. Fetch `excludedIds = await getExcludedCocktailIds()` (`CTR-006`) and filter `candidateIds = visibility.eligibleHighRaterCocktailIds.filter((id) => !excludedIds.has(id))`. If `candidateIds.length === 0` → return **`403 FORBIDDEN_SCOPE`**.
       5. Fetch `eligibleCocktails = await listMakeableCocktailsWithHeroAndKeyIngredients()` (`CTR-003`), build `eligibleSet = new Set(eligibleCocktails.map((c) => c.cocktailId))`, and assert `candidateIds.some((id) => eligibleSet.has(id))`. If `false` → return **`403 FORBIDDEN_SCOPE`**.
   - **Step 3 (Non-Display Path Validation & Visibility Scoping):**
     - Validate `userId` is UUIDv7 and `/^[0-9a-f]{16}$/.test(avatarHash16)` → otherwise return **`400 BAD_REQUEST`**.
     - Fetch `profile = await getUserProfilePublic(userId)` (`CTR-002`). If `!profile || profile.avatarHash16 !== avatarHash16` → return **`404 NOT_FOUND`**.
     - Enforce per-caller avatar visibility (`CTR-007`, `ADR-003` §4):
       - `COHOST_BROWSER` and `API_TOKEN (admin)` may access all stored avatars (including authors with only hidden Reviews or `0` Reviews, for moderation).
       - `GUEST_PASS` and `API_TOKEN (read | write)` MUST verify `(await getAvatarReviewVisibility(userId)).hasVisibleReview === true`, returning **`404 NOT_FOUND`** otherwise (preventing hidden-Review author probing).
       - `BAR_GUEST_AUTH_UNLOCKED` may access their own avatar (`auth.userProfileId === userId`, backing `GET /api/v1/auth/session`'s `user.avatarUrl`) and any other user with `hasVisibleReview === true`, returning **`404 NOT_FOUND`** otherwise.
   - **Step 4 (Immutable `ETag` Short-Circuit — Strictly After Auth & Scope):**
     - Compute strong `etag = \`"a-\${avatarHash16}"\``.
     - On `If-None-Match` match, return **`304 Not Modified`** with empty body and zero `MediaBlobStore.getStream` call.
   - **Step 5 (Zero-Buffer Streaming `200 OK`):**
     - Stream `avatars/${userId}/${avatarHash16}.webp` via `blobStore.getStream(key)` → `Readable.toWeb(obj.stream)` with `req.signal` abort teardown.

4. **Exact Response Headers (`CTR-007`, `ADR-003` §4, `ADR-004`):** Build `200` and `304` headers with `STR-003`'s `buildGatedMediaHeaders(auth.requestId, etag, { byteSize, is304 })`, then append `auth.rateLimitHeaders` and `auth.setCookieHeaders`; do not restate the header list in code. The helper yields:
   - **`200 OK`:**
     - `Content-Type: image/webp`
     - `Content-Length: <byteSize>` *(when known from variant metadata or `getStream().contentLength`)*
     - `Content-Disposition: inline`
     - `Cache-Control: private, max-age=900, must-revalidate`
     - `ETag: "c-{photoId}-{variant}"` or `"a-{avatarHash16}"`
     - `Vary: Cookie, Authorization`
     - `X-Content-Type-Options: nosniff`
     - `X-Robots-Tag: noindex, nofollow`
     - `X-Request-Id: <requestId>`
     - Plus `X-RateLimit-Limit`, `X-RateLimit-Remaining`, `X-RateLimit-Reset` when authenticated via `API_TOKEN`, and any `Set-Cookie` stale-cookie clear headers.
   - **`304 Not Modified`:**
     - Empty body with identical `Cache-Control`, `ETag`, `Vary`, `X-Content-Type-Options`, `X-Robots-Tag`, `X-Request-Id`, `X-RateLimit-*` (if `API_TOKEN`), and any stale-cookie `Set-Cookie` clear headers.
   - **Strong `If-None-Match` parsing:** Support comma-separated ETag lists, optional `W/` prefix stripping per RFC 9110 §13.1.2 weak comparison for `GET`, and `*`.

5. **Injectable Dependencies & OpenAPI 3.1 Registration:**
   - Accept injectable projection/blobStore dependencies in `handleCocktailPhotoMediaRequest` / `handleAvatarMediaRequest` (defaulting to the live `CTR-002`/`CTR-003`/`CTR-005`/`CTR-006` modules and singleton `MediaBlobStore`) so `VER-003` can deterministically test every auth/scope/ETag/R2-failure combination.
   - Register both `GET` endpoints with `STR-003`'s registry and append them to `home-bar-app:src/lib/openapi/manifest.ts`, documenting `image/webp` `200`, `304`, and `400`/`401`/`403`/`404`/`429`/`503` envelopes.

## Acceptance Criteria

- [ ] Unauthenticated requests, expired/epoch-revoked `hb_guest_pass`, expired/revoked `hb_identity`, revoked/expired `API_TOKEN`, and revoked/30d-idle `hb_display` requests carrying a matching `If-None-Match` ALWAYS return `401` (`Cache-Control: no-store`, JSON error envelope) and NEVER return `304 Not Modified` or redirect to HTML.
- [ ] Active `DISPLAY_SESSION` (`hb_display`) requests for `thumb`/`detail`, non-Hero photos, un-Makeable Cocktails, excluded Cocktails, nonexistent `photoId`s, non-High-Rater avatars, or High-Rater avatars on excluded/un-Makeable Cocktails return `403 FORBIDDEN_SCOPE` strictly before `404 NOT_FOUND` and preserve `hb_display`.
- [ ] Revoked or 30-day-idle `hb_display` requests to out-of-scope variants or nonexistent IDs return `401 DISPLAY_SESSION_REVOKED | DISPLAY_SESSION_EXPIRED` (clearing `hb_display`) strictly before `403 FORBIDDEN_SCOPE`.
- [ ] Paired household tablets holding stale expired/epoch-revoked `hb_guest_pass`, stale `hb_identity`, or `BAR_GUEST_AUTH_LOCKED` alongside a valid `hb_display` fall through cleanly to `hb_display` (clearing stale cookies) and continue loading eligible `display` Hero Photos and High-Rater avatars across House Code rotations (`NFR-003`).
- [ ] Coexisting valid `COHOST_BROWSER` + `hb_display` resolves as `COHOST_BROWSER`, allowing `thumb`/`detail` Cocktail Photos and all stored avatars.
- [ ] `GUEST_PASS` and `API_TOKEN (read | write)` requests for an avatar whose user has `0` visible Reviews return `404 NOT_FOUND`, while `COHOST_BROWSER` and `API_TOKEN (admin)` receive `200 OK`.
- [ ] Matching `If-None-Match` after auth and scope pass returns `304 Not Modified` with zero `MediaBlobStore.getStream` invocations.
- [ ] `200 OK` responses emit exact `Cache-Control: private, max-age=900, must-revalidate`, `Vary: Cookie, Authorization`, `X-Content-Type-Options: nosniff`, `X-Robots-Tag: noindex, nofollow`, `Content-Disposition: inline`, immutable `ETag`, and stream directly from `MediaBlobStore.getStream` without full-file RAM buffering.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `Authorization: Bearer invalid_token` paired with a valid `hb_guest_pass` cookie | Zero credential mixing: returns `401 API_TOKEN_INVALID` without falling back to cookies. |
| Revoked `hb_display` requests `GET /api/v1/media/cocktails/<unknown>/thumb` with matching `If-None-Match` | Auth-before-scope and auth-before-`ETag`: returns `401 DISPLAY_SESSION_REVOKED` and clears `hb_display`. |
| Active `hb_display` requests `GET /api/v1/media/cocktails/<unknown>/display` | Scope-before-`404`: returns `403 FORBIDDEN_SCOPE`, preserves `hb_display`. |
| Active `hb_guest_pass` requests `GET /api/v1/media/cocktails/<valid-uuid>/original` | Invalid variant enum after auth: returns `400 BAD_REQUEST`. |
| Active `hb_guest_pass` requests `GET /api/v1/media/avatars/<userId>/NOTHEX1234567890` | Invalid `avatarHash16` after auth: returns `400 BAD_REQUEST`. |
| User refreshed avatar to new `avatarHash16`; caller requests superseded hash | `profile.avatarHash16 !== requestedHash` → `404 NOT_FOUND` (or `403 FORBIDDEN_SCOPE` for `DISPLAY_SESSION`). |
| `MediaBlobStore.getStream` throws transient R2 timeout/network error | Returns `503 SERVICE_UNAVAILABLE` (`Cache-Control: no-store`, `retryable: true`). |
| Client disconnects mid-stream | `req.signal` abort listener calls `obj.stream.destroy()` immediately to prevent leaked R2 sockets/buffers. |
| Calling `CTR-003` projections (`getMediaEligibility`, `listMakeableCocktailsWithHeroAndKeyIngredients`) *(routed from `STR-019` review `SEC-N2`)* | Authorize every request before calling projections, and never pass guest- or display-supplied IDs into `includeCocktailIds`. |
| Updating OpenAPI `T24` when registering first non-`EPC-002` route *(routed from `STR-011` review `COR-N3`)* | If this is the first story after `EPC-002` to register routes in `src/lib/openapi/manifest.ts`, update `T24` in `tests/access/routes-tokens-purge-openapi.integration.test.ts` to filter its exact 19-operation assertion to `EPC-002` paths. |
| Updating `leak-scanner.ts` `Cache-Control` rule for gated media *(routed from `VER-002` review `COR-N1`)* | `tests/access/support/leak-scanner.ts` expects `Cache-Control: no-store` on `/api/v1/*` routes (except `/api/v1/openapi.json`); if reused with gated media routes, allow `private, max-age=900, must-revalidate` for `/api/v1/media/*` alongside filtering `T24`. |
| Pull-based Web `ReadableStream` wrapper instead of `Readable.toWeb` *(routed from `STR-016` review `COR-N2`)* | Implemented a pull-based Web `ReadableStream` wrapper (rather than `Readable.toWeb`) because Node 22 `Readable.toWeb` triggers an `uncaughtException` on mid-stream client aborts; preserves zero-buffer backpressure and tears down `obj.stream` immediately on abort/cancel. |

## Verification

- Verified by `VER-003` (`home-bar-app:tests/media/media-streaming.integration.test.ts`, Cases `T17`–`T21`) executed via `DATABASE_URL="$TEST_DATABASE_URL" npm run test:integration -- tests/media/media-streaming.integration.test.ts` in `home-bar-app` (full test env vars in `VER-003`).
