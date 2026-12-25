---
id: CTR-002
type: ctr
title: "Guest Access, Auth, Pairing, and API Token API"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-24
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-002, ADR-004]
  informed_by: [RFC-001, RFC-002]
---

# CTR-002: Guest Access, Auth, Pairing, and API Token API

## Overview
Defines the HTTP contract exposed by `CMP-001` (*Access, Identity, and Pairing*) for:

1. **External `/api/v1/*` JSON endpoints** covering manual **House Code** unlock, **House Code** viewing/rotation, **Invite Link** generation, **Promotion Display Session** pairing/listing/revocation, **Household Co-Host**-only **API Token** management, guest **User Profile** purge (`REV-002 [D6]`), browser session introspection/logout, and gated OpenAPI 3.1.0 schema discovery (`ADR-004`).
2. **Browser redirect entry and OIDC routes** outside `/api/v1/` (`/enter/qr`, `/enter/invite`, `/auth/google/start`, `/auth/google/callback`) that set `HttpOnly` cookies and immediately strip entry tokens from the browser URL bar (`NFR-001`, `ADR-002`).
3. **Internal server-side auth & token services** consumed by sibling components (`CMP-002`, `CMP-003`, `CMP-004`, `CMP-005`) to resolve caller principals, enforce scope and hard bans, and mint **Rolling QR Tokens** exclusively for paired **Promotion Display Sessions**.

**Global Transport & Privacy Rules (`NFR-001`, `ADR-002`, `ADR-004`):**
- HTTPS/TLS required in all deployed environments (`Strict-Transport-Security`, `HttpOnly`, `Secure`, `SameSite=Lax` cookies).
- Every HTTP response emits `X-Robots-Tag: noindex, nofollow`.
- Every `/api/v1/*` response emits `X-Request-Id`, `Vary: Authorization, Cookie`, and `Cache-Control: no-store` (except `GET /api/v1/openapi.json`, which emits `Cache-Control: private, no-cache`).
- Browser redirect routes (`/enter/*`, `/auth/google/*`) emit `Cache-Control: no-store` and `Referrer-Policy: no-referrer`.
- Cookie-authenticated state-changing requests (`POST`, `PUT`, `PATCH`, `DELETE`) enforce `SameSite=Lax` plus server-side `Origin` (or `Referer`) exact-origin matching against the configured app origin; mismatches fail with **`400 BAD_REQUEST`** (`details: { reason: "csrf_origin_mismatch" }`, never overloading `403 FORBIDDEN_SCOPE`). Requests carrying `Authorization: Bearer <token>` are evaluated exclusively as `API Client` (`ACT-003`), exempt from cookie CSRF checks, and never fall back to browser cookies (`ADR-002`).
- JSON bodies and query parameters use strict `camelCase`, ISO-8601 UTC `Z` timestamps, and explicit `null` for unset optional scalars (`ADR-004`).

## Interface Definition
- **Protocol:** HTTPS REST/JSON (`/api/v1/*`, `application/json; charset=utf-8`) + HTTP browser redirects (`/enter/*`, `/auth/google/*`) + in-process TypeScript service contract for `CMP-002`–`CMP-005`.
- **Auth & Principal Classes:**
  - `ANONYMOUS`: No valid `hb_identity` or `hb_guest_pass` credential.
  - `GUEST_PASS`: Valid `hb_guest_pass` signed cookie (`gp1.*`, `<= 24h`, matching active `accessEpoch`) and no valid `hb_identity`.
  - `BAR_GUEST_AUTH_UNLOCKED`: Valid non-allowlisted `hb_identity` session (`verifiedEmail` not on `COHOST_ALLOWLIST` or `null`) **paired with** a valid active `hb_guest_pass` (`ep === currentAccessEpoch`, not expired). Grants Catalog/media/Review reads and `/reviews/me` Review authorship (`hasGuestAccess: true`).
  - `BAR_GUEST_AUTH_LOCKED`: Valid non-allowlisted `hb_identity` session **without** a valid active `hb_guest_pass` (missing, expired, or epoch-revoked). Has `hasGuestAccess: false`; blocked with `401 AUTH_REQUIRED | GUEST_PASS_EXPIRED | GUEST_PASS_REVOKED` across Catalog, media, and Review routes (including `/reviews/me`) while preserving `hb_identity` so unlocking a fresh Guest Pass restores Review authorship without re-running Google OIDC (`NFR-001`, `FLW-002`).
  - `COHOST_BROWSER`: Valid `hb_identity` session (`<= 14d` max, `<= 7d` idle, matching `COHOST_SESSION_GENERATION`) whose `verifiedEmail` is non-null and currently in `COHOST_ALLOWLIST` (re-checked on every request). Bypasses Guest Pass automatically (`hasGuestAccess: true`).
  - `DISPLAY_SESSION`: Valid `hb_display` cookie (`revokedAt IS NULL`, `now - COALESCE(lastCheckInAt, createdAt) <= 30d`). Strictly read-only on Promotion Mode routes (`CTR-006`) and eligible Hero Photo/avatar media (`CTR-007`). **Auth-before-scope invariant (`REV-002 [D5]`):** `401 DISPLAY_SESSION_*` is always evaluated before `403 FORBIDDEN_SCOPE`.
  - `API_TOKEN (<scope>)`: `Authorization: Bearer hb_tok_<8-char-base62>_<43-char-base64url>` (`read`, `write`, or `admin`, `revokedAt IS NULL`, `expiresAt > now`, matching `API_TOKEN_GENERATION`). Query-parameter and cookie-based API Token submission are rejected (`REV-004 [D2]`). No CLI bootstrap minting helper exists (`ADR-002`).

### Multi-Cookie Browser Precedence & Stale-Cookie Resolution
Because `hb_identity`, `hb_guest_pass`, and `hb_display` all use `Path=/` on the single monolith origin and may legitimately coexist (e.g., a Co-Host pairing their own browser for Promotion Mode per `ACT-001`/`FLW-003`, or a Google-authenticated Bar Guest whose Guest Pass expires per `FLW-002`), `authenticateRequest` enforces strict **route-aware precedence**:

1. **`Authorization: Bearer` header present (`API Client` path):** Always evaluates exclusively as `API_TOKEN` with zero fallback to browser cookies (`ADR-002`).
2. **Promotion Mode routes (`/promotion`, `GET /api/v1/promotion/deck`):** Evaluates `hb_display` **exclusively**:
   - Present and invalid/revoked/`> 30d` idle → `401 DISPLAY_SESSION_INVALID | DISPLAY_SESSION_REVOKED | DISPLAY_SESSION_EXPIRED` (sets `Set-Cookie: hb_display=; Max-Age=0`; Display Client wipes cache).
   - Present and active → `DISPLAY_SESSION`.
   - Absent while `hb_identity` or `hb_guest_pass` is present → `403 PROMOTION_DISPLAY_REQUIRED` (or unpaired Promotion Mode pairing screen on `/promotion` HTML route, zero Cocktail data, zero Rolling QR Tokens).
   - Absent with no credentials → `401 DISPLAY_SESSION_INVALID` on `GET /api/v1/promotion/deck` (or unpaired pairing screen on `/promotion` HTML route).
3. **Non-Promotion routes (Catalog, Reviews, Co-Host Admin, `/api/v1/media/*`, `/api/v1/admin/export`, `/api/v1/auth/session`, `/api/v1/auth/logout`, `/api/v1/auth/house-code`, `/api/v1/promotion/displays*`, `/api/v1/promotion/pairings*`, `/api/v1/promotion/preview`, `/api/v1/promotion/settings`, `/api/v1/tokens*`, `/api/v1/access/*`, `/api/v1/users/*`, `/api/v1/openapi.json`):**
   - First evaluate any **valid** unlocked `COHOST_BROWSER` or **valid** active `hb_guest_pass` (`GUEST_PASS` / `BAR_GUEST_AUTH_UNLOCKED`)—clearing any expired/revoked `hb_identity` or expired/epoch-revoked `hb_guest_pass` cookie (`Max-Age=0`)—so pairing a Co-Host's or guest's browser never locks them out of Co-Host Admin, Promotion Preview/Settings, Catalog Viewer media (`thumb`/`detail`), Backup Export, logout, or self-revocation of `/api/v1/promotion/displays`. On the three browser auth/unlock routes (`GET /api/v1/auth/session`, `POST /api/v1/auth/logout`, `POST /api/v1/auth/house-code`), a valid `BAR_GUEST_AUTH_LOCKED` session is also evaluated ahead of `hb_display` so a locked Google-signed-in Bar Guest can inspect session status, log out, or unlock with a fresh House Code.
   - Whenever no valid unlocked `COHOST_BROWSER` / `hb_guest_pass` (or `BAR_GUEST_AUTH_LOCKED` on the three auth/unlock routes above) authorizes the request and `hb_display` is present—including when a stale expired/epoch-revoked `hb_guest_pass` or `hb_identity` was just cleared or `BAR_GUEST_AUTH_LOCKED` is present on `/api/v1/media/*` (so a paired household tablet survives House Code rotation per `NFR-003`)—evaluate `hb_display` with **auth-before-scope** ordering (`REV-002 [D5]`): check validity, revocation, and 30-day idle expiry (`now - COALESCE(last_check_in_at, created_at) > 30d`) first (`401 DISPLAY_SESSION_*` + clear `hb_display`), and if active enforce narrow `CTR-007` `display` Hero Photo + High-Rater avatar scope on `/api/v1/media/*` (`403 FORBIDDEN_SCOPE` if out of scope) or reject all other non-Promotion routes with `403 FORBIDDEN_SCOPE` (preserving `hb_display` so client bugs never wipe a healthy display). Exception: `POST /api/v1/promotion/displays/local-unpair` allows any browser (including `hb_display`) to clear its own local `hb_display` cookie.
4. **Coexisting `hb_identity` + `hb_guest_pass` edge cases:**
   - **Valid `hb_guest_pass` + expired/revoked `hb_identity`:** Server clears the stale `hb_identity` cookie (`Max-Age=0`). Catalog, media, and visible Review reads (`GET`) **succeed** as `GUEST_PASS`; Review authorship routes (`/reviews/me`) return `401 GOOGLE_AUTH_REQUIRED`; Co-Host routes return `401 COHOST_SESSION_EXPIRED`.
   - **Valid non-allowlisted `hb_identity` + missing/expired/revoked `hb_guest_pass`:** Server clears any stale `hb_guest_pass` cookie (`Max-Age=0`) while leaving `hb_identity` intact. Caller resolves as `BAR_GUEST_AUTH_LOCKED` (`hasGuestAccess: false`): `GET /api/v1/auth/session`, `POST /api/v1/auth/logout`, and `POST /api/v1/auth/house-code` remain accessible, while Catalog, media, and Review routes (including `/reviews/me`) fail with `401 GUEST_PASS_EXPIRED` / `401 GUEST_PASS_REVOKED` (or `401 AUTH_REQUIRED` if no `hb_guest_pass` was presented).
   - **Valid allowlisted `hb_identity` (`COHOST_BROWSER`):** Automatically bypasses Guest Pass regardless of whether an old `hb_guest_pass` is present (stale `hb_guest_pass` is ignored or cleared cleanly).

### Endpoint & Authorization Matrix
| Method & Path | Allowed Principals | `Idempotency-Key` | Notes / Deferred Resolution |
| :--- | :--- | :---: | :--- |
| `GET /enter/qr?t=<token>` | Public (browser) | No | Canonical `?t=` query param. Validates `qr1.*` (`45m` bucket-quantized TTL, active `accessEpoch`, active non-revoked `dsid`). Preserves `COHOST_BROWSER` without downgrade; otherwise issues fresh `24h` `hb_guest_pass` (**`REV-002 [D4]`**). Checks `CTR-003` `cocktailExists(cid)` before `303 See Other` to `/cocktails/{cid}` or `/` (with notice if `cid` deleted). On rate-limit `429`, renders the zero-data locked House Code HTML gate screen (with `Retry-After`) instead of JSON. |
| `GET /enter/invite?t=<token>` | Public (browser) | No | Canonical `?t=` query param. Validates `inv1.*` (active `accessEpoch`, valid TTL). Preserves `COHOST_BROWSER`; otherwise issues fresh `24h` `hb_guest_pass` (**`REV-002 [D4]`**). `303 See Other` to `/`. On rate-limit `429`, renders the zero-data locked House Code HTML gate screen (with `Retry-After`) instead of JSON. |
| `GET /auth/google/start?returnTo=<path>` | Public (browser) | No | Validates same-origin `returnTo`, sets `10m` signed `hb_oidc_tx`, redirects `302` to Google (`CTR-001`). |
| `GET /auth/google/callback` | Public (browser) | No | Verifies `hb_oidc_tx` & Google ID token (`CTR-001`), upserts `UserProfile` (`DOM-001`), calls `CMP-005` `ingestGoogleAvatar` outside DB tx (single-writer update on `user_profiles.avatar_hash16`), issues `hb_identity`, redirects `303` to `returnTo` (non-allowlisted users without `hb_guest_pass` stay locked at gate as `BAR_GUEST_AUTH_LOCKED`). |
| `GET /api/v1/auth/session` | Browser (`ANONYMOUS`, `GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED`, `BAR_GUEST_AUTH_LOCKED`, `COHOST_BROWSER`) | No | Returns caller's non-sensitive session state (zero emails/tokens; `accessEpoch: null` and `user.avatarUrl: null` when `hasGuestAccess === false`). Rejects sole active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) and any `API_TOKEN` (`403 API_TOKEN_ACTION_FORBIDDEN`). |
| `POST /api/v1/auth/logout` | Browser (`BAR_GUEST_AUTH_UNLOCKED`, `BAR_GUEST_AUTH_LOCKED`, `COHOST_BROWSER`) | No | Revokes current `user_sessions` row and clears `hb_identity` (optionally clears `hb_guest_pass` when `clearGuestPass: true`). Rejects any `API_TOKEN` (`403 API_TOKEN_ACTION_FORBIDDEN`) and sole active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`). |
| `POST /api/v1/auth/house-code` | Browser (`ANONYMOUS`, `GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED`, `BAR_GUEST_AUTH_LOCKED`, `COHOST_BROWSER`) | No | Verifies canonicalized House Code against Argon2id/scrypt hash. Preserves `COHOST_BROWSER` (`guestPassExpiresAt: null`); otherwise sets fresh `24h` `hb_guest_pass` (**`REV-002 [D4]`**). DB rate-limited (`<= 10` failures / `15m` per IP). Rejects any `API_TOKEN` (`403 API_TOKEN_ACTION_FORBIDDEN`) and sole active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`). |
| `GET /api/v1/access/house-code` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No | Decrypts `house_code_ciphertext` on demand and returns active `houseCode`, `accessEpoch`, and `rotatedAt`. `read`/`write` API Tokens → `403 API_TOKEN_INSUFFICIENT_SCOPE`. |
| `POST /api/v1/access/house-code` | `COHOST_BROWSER`, `API_TOKEN (admin)` | Yes* | Rotates active House Code and atomically increments `accessEpoch`. **`REV-004 [D6]`:** requires `confirmEpochRotation: true` (`409 CONFIRMATION_REQUIRED` when omitted/`false`). *Replay cache stores only non-secret `{ accessEpoch, rotatedAt }`, returning `houseCode: null` on replay. |
| `POST /api/v1/access/invite-links` | `COHOST_BROWSER`, `API_TOKEN (write \| admin)` | Yes | Mints expiring `inv1.*` Invite Link (`/enter/invite?t=...`). **`REV-004 [D4]`:** optional `ttlSeconds` defaults to `86400`; strict `[3600, 604800]` range (`422 VALIDATION_ERROR` outside bounds, never clamped). |
| `POST /api/v1/promotion/pairings` | Public unpaired display browser | No | Issues `10m` single-use `Pairing Code` (`XXXX-XXXX`), sets `hb_pair_poll` cookie. DB rate-limited (`<= 10` / `15m` per IP). Zero Cocktail data. Rejects any `API_TOKEN` (`403 API_TOKEN_ACTION_FORBIDDEN`) and sole active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`). |
| `POST /api/v1/promotion/pairings/claim` | Display browser with `hb_pair_poll` | No | Polls pairing status (`pending` vs. `claimed`, rate-limited `<= 30 req/min` per IP / `pollSecret`); once `approved`, atomically marks `claimed`, wipes `handoffCiphertext`, clears `hb_pair_poll`, and sets persistent `hb_display` cookie. Rejects any `API_TOKEN` (`403 API_TOKEN_ACTION_FORBIDDEN`) and sole active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`). |
| `POST /api/v1/promotion/pairings/approve` | `COHOST_BROWSER`, `API_TOKEN (admin)` | Yes | Approves a pending `Pairing Code` with optional device `label`. DB rate-limited (`<= 10` failures / `15m` per caller ID and IP). |
| `GET /api/v1/promotion/displays` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No | Paginated list of paired Promotion Display Sessions (`limit` default `50`, range `1–100`; `offset` default `0`; `status` filter; deterministic default sort `createdAt DESC, id DESC`). |
| `DELETE /api/v1/promotion/displays/{id}` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No (idempotent) | Immediately revokes one display session (including `IdleExpired` rows) and all Rolling QR Tokens it minted. Returns `200 OK` even if already revoked; `404 NOT_FOUND` if nonexistent. |
| `DELETE /api/v1/promotion/displays` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No (idempotent) | Immediately revokes all non-revoked Promotion Display Sessions and their minted Rolling QR Tokens. |
| `POST /api/v1/promotion/displays/local-unpair` | Browser (any browser cookie state, including `DISPLAY_SESSION`) | No (idempotent) | Clears `hb_display` locally (`Set-Cookie: hb_display=; Max-Age=0`) without revoking server-side sessions (use `DELETE /api/v1/promotion/displays/{id}` to revoke server-side). CSRF-checked when cookies are present; rejects any `API_TOKEN` (`403 API_TOKEN_ACTION_FORBIDDEN`). |
| `POST /api/v1/tokens` | **`COHOST_BROWSER` ONLY** | **No** | **Hard Ban 1:** any `API_TOKEN` (including `admin`) → `403 API_TOKEN_ACTION_FORBIDDEN`. **`REV-004 [D1]`:** `ttlSeconds` default `7776000` (`90d`), strict `[3600, 31536000]` (`[1h, 365d]`). Returns raw `hb_tok_*` secret **once**; omits `Idempotency-Key` caching so raw secrets are never persisted. |
| `GET /api/v1/tokens` | **`COHOST_BROWSER` ONLY** | No | **Hard Ban 1:** any `API_TOKEN` → `403 API_TOKEN_ACTION_FORBIDDEN`. Paginated token audit list (`createdAt DESC, id DESC`) with `maskedToken`, `scope`, `expiresAt`, `lastUsedAt`, `createdByDisplayName`, and `creatorIsFormerCoHost` (**`REV-004 [D5]`**). |
| `DELETE /api/v1/tokens/{id}` | **`COHOST_BROWSER` ONLY** | No (idempotent) | **Hard Ban 1:** any `API_TOKEN` → `403 API_TOKEN_ACTION_FORBIDDEN`. Immediately revokes one API Token (including `Expired` rows); `200 OK` if already revoked, `404 NOT_FOUND` if unknown. |
| `DELETE /api/v1/tokens` | **`COHOST_BROWSER` ONLY** | No (idempotent) | **Hard Ban 1:** any `API_TOKEN` → `403 API_TOKEN_ACTION_FORBIDDEN`. Immediately revokes all non-revoked API Tokens in-app. |
| `DELETE /api/v1/users/{userId}?confirm=true` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No | **`REV-002 [D6]` Step 2 of explicit two-step purge:** Caller first calls `CTR-005` `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true`, then invokes this endpoint (`confirm=true` required; `409 CONFIRMATION_REQUIRED` otherwise). Locks `user_profiles` (`SELECT ... FOR UPDATE`), checks `!isCoHost`, invokes `CTR-005` `getUserReviewAndHideCounts(tx, userId)` to assert `remainingReviews === 0 && retainedHides === 0` (`409 REFERENCE_CONFLICT` otherwise), deletes `user_sessions` + `user_profiles` (`api_tokens.created_by_user_id` via `ON DELETE SET NULL`), and calls `CMP-005` (`CTR-007`) `enqueueMediaDeletions(tx, ...)` for `avatarHash16`. |
| `GET /api/v1/openapi.json` | `COHOST_BROWSER`, `API_TOKEN (read \| write \| admin)` | No | **`REV-004 [D4]`:** Gated OpenAPI 3.1.0 specification. `401 AUTH_REQUIRED` unauthenticated; `403 FORBIDDEN_COHOST_REQUIRED` for Bar Guests; `403 FORBIDDEN_SCOPE` for sole `DISPLAY_SESSION`. |

### Internal Server-Side Auth & Token Contract (Consumed by `CMP-002`–`CMP-005`)
- **`authenticateRequest(request, routePolicy) -> Promise<AuthContext | ErrorResponse>`:**
  - Enforces zero credential mixing, route-aware multi-cookie precedence, auth-before-scope display ordering (`REV-002 [D5]`), `accessEpoch` / `COHOST_ALLOWLIST` / `COHOST_SESSION_GENERATION` / `API_TOKEN_GENERATION` / `revokedAt` / idle expiry checks, CSRF `Origin`/`Referer` verification on cookie mutations (`400 BAD_REQUEST`, `details: { reason: "csrf_origin_mismatch" }`, never overloading `403 FORBIDDEN_SCOPE`), rate-limit enforcement, and non-blocking throttled timestamp updates (`lastUsedAt` `5m`, `lastSeenAt` `15m`, and `lastCheckInAt` `15m` **only** when `routePolicy.isCheckIn === true`).
  - **`routePolicy` fields:**
    - `allowedPrincipals` / `requiredApiTokenScope?` / `hardBanReason?`: declarative principal, scope, and API Token hard-ban policy (undeclared routes default-deny `403`).
    - `isPromotionRoute: boolean`: `true` on `/promotion` and `GET /api/v1/promotion/deck` (evaluates `hb_display` exclusively); `false` on non-Promotion routes (evaluates valid unlocked `COHOST_BROWSER` / `hb_guest_pass` first, clearing stale cookies, and falls through to `hb_display` with auth-before-scope when no valid user/guest credential authorizes the request).
    - `rateLimitBucket?: string`: selects default authenticated quotas (`api_read` `120/min`, `api_mutation` `30/min`) or route-specific buckets—specifically supporting `CTR-006` `10 req/min` display check-in per `displaySessionId` and `CTR-007` `10 uploads/min` per actor & `2 exports/15m` per actor.
    - `isCheckIn: boolean`: default `false`; set `true` **exclusively** on `GET /api/v1/promotion/deck` (`CTR-006`) so only Promotion Deck check-ins update `promotion_display_sessions.last_check_in_at` (`ADR-002` §4.2).
    - `failureMode: "api_json" | "html_gate_redirect" | "promotion_pairing_screen"`: selects `ADR-004` JSON errors (`api_json`), zero-data locked House Code HTML gate screen (`html_gate_redirect`), or unpaired Promotion Mode pairing screen (`promotion_pairing_screen`) per `NFR-001`.
  - **Returned `AuthContext`:** `{ principalType, userProfileId, displayName, isCoHost, hasGuestAccess, guestPassEpoch, displaySessionId, apiTokenId, apiTokenScope, requestId }` where `principalType` ∈ `"ANONYMOUS" | "GUEST_PASS" | "BAR_GUEST_AUTH_UNLOCKED" | "BAR_GUEST_AUTH_LOCKED" | "COHOST_BROWSER" | "DISPLAY_SESSION" | "API_TOKEN"`.
- **`mintRollingQrToken(txOrDb, authContext, cocktailId | null, nowUnix?) -> Promise<{ token, redeemUrl, bucketId, issuedAt, expiresAt }>` & `mintRollingQrTokensForDeck(txOrDb, authContext, cocktailIds[], nowUnix?) -> Promise<{ accessEpoch, bucketId, issuedAt, expiresAt, serverTime, standby, byCocktailId }>`:**
  - Invoked exclusively by `CMP-004` (`CTR-006`) when `authContext.principalType === "DISPLAY_SESSION"`; rejects any other principal type at runtime with `PROMOTION_DISPLAY_REQUIRED` (`NFR-001`).
  - Uses **deterministic `1350s` (`22.5-minute` = `50%` of `2700s` `45m` TTL) rotation-bucket quantization** over a single check-in timestamp `nowUnix` (defaulting to current server UTC Unix seconds) and single `accessEpoch` read from `txOrDb`:
    - `bucketId = Math.floor(nowUnix / 1350)`
    - `bucketStart = bucketId * 1350`
    - `iat = bucketStart`, `exp = bucketStart + 2700`
  - Each minted token entry returns `{ token, redeemUrl, bucketId, issuedAt, expiresAt }` where `redeemUrl = "${APP_ORIGIN}/enter/qr?t=${token}"`, `issuedAt` is ISO-8601 UTC of `iat`, and `expiresAt` is ISO-8601 UTC of `exp`. `mintRollingQrTokensForDeck` returns the shared `{ accessEpoch, bucketId, issuedAt, expiresAt, serverTime }`, `standby` (`cocktailId = null`), and `byCocktailId` (`Map<cocktailId, { token, redeemUrl, bucketId, issuedAt, expiresAt }>`), guaranteeing identical `qrTokenExpiresAt` across all slides in a deck and stable `ETag` (`accessEpoch` + `bucketId`) for `304 Not Modified` across `30s` check-in polls (`ADR-004`, `NFR-003`).
- **`getUserProfilePublic(userId)` / `getUserProfilesPublic(userIds[])` & `getUserProfilesForExport()`:**
  - Returns strictly allowlisted profile projections `{ id, googleSub, displayName, avatarHash16, createdAt, updatedAt }` — **NEVER** `verifiedEmail` — consumed by `CMP-003` (for Review author hydration and moderation views; guest-facing Review payloads project only `{ userId: id, displayName, avatarUrl }` and never expose `googleSub`) and by `CMP-005` (`CTR-007` `POST /api/v1/admin/export` portable backup generation).
- **`isAllowlistedCoHost(userId) -> Promise<boolean>`:**
  - Evaluates server-side `verifiedEmail !== null && COHOST_ALLOWLIST.has(verifiedEmail)` for `userId` without exposing `verifiedEmail`; consumed by `CMP-003` (`CTR-005`) to compute `profilePurgeEligible` on moderation responses.

## Request / Event Schema

### 1. Unlock with House Code (`POST /api/v1/auth/house-code`)
```json
{
  "houseCode": "NEGRONI-2026"
}
```
- `houseCode`: Required string (`1..128` chars before canonicalization: trim, Unicode NFC, uppercase).

### 2. Rotate House Code (`POST /api/v1/access/house-code`) — `REV-004 [D6]`
```json
{
  "houseCode": "VESPER-MARTINI-42",
  "confirmEpochRotation": true
}
```
- `confirmEpochRotation`: **Required boolean `true`**. Omitting it or passing `false` returns `409 CONFIRMATION_REQUIRED`.
- `houseCode`: Optional string (`12..64` chars after trim/NFC/uppercase, `RFC-002`) or `null`. The minimum applies only when a code is set: a shorter code set earlier still unlocks until it is rotated. When omitted or `null`, the server generates an 8-character CSPRNG code formatted `XXXX-XXXX` drawn from the 32-character unambiguous uppercase alphabet (excluding `0`, `O`, `1`, `I`, `L`). Passing a whitespace-only string (e.g., `"   "`) fails validation with `422 VALIDATION_ERROR` (`< 12` chars after trim) rather than auto-generating.

### 3. Generate Invite Link (`POST /api/v1/access/invite-links`) — `REV-004 [D4]`
```json
{
  "ttlSeconds": 86400
}
```
- `ttlSeconds`: Optional integer, default `86400` (`24 hours`), strict allowed range `[3600, 604800]` (`1 hour` to `7 days`). Out-of-range values return `422 VALIDATION_ERROR` (never clamped).

### 4. Request Pairing Challenge (`POST /api/v1/promotion/pairings`) & Claim (`POST /api/v1/promotion/pairings/claim`)
- `POST /api/v1/promotion/pairings`: Empty JSON object `{}` (or omitted body).
- `POST /api/v1/promotion/pairings/claim`: Empty JSON object `{}`; authenticates strictly via the `HttpOnly` `hb_pair_poll` cookie set during pairing challenge creation.

### 5. Approve Display Pairing (`POST /api/v1/promotion/pairings/approve`)
```json
{
  "pairingCode": "K7M2-P9QX",
  "label": "Living Room TV"
}
```
- `pairingCode`: Required string; normalized by stripping whitespace/hyphens and uppercasing into 8 characters from the 32-char unambiguous alphabet (excluding `0`, `O`, `1`, `I`, `L`).
- `label`: Optional string (`1..80` chars after trim, or `null`).

### 6. List Paired Displays (`GET /api/v1/promotion/displays`)
- Query parameters: `limit` (integer, default `50`, range `1–100`), `offset` (integer, default `0`, min `0`), `status` (optional enum `active | revoked | idle_expired | all`, default `active`).
- Deterministic default sort order: `createdAt DESC, id DESC`.

### 7. Create API Token (`POST /api/v1/tokens`) — `REV-004 [D1]`, `[D2]`
```json
{
  "label": "Home Assistant Bar Sync",
  "scope": "write",
  "ttlSeconds": 7776000
}
```
- `label`: Required non-empty trimmed string (`1..80` chars).
- `scope`: Required enum (`"read" | "write" | "admin"`).
- `ttlSeconds`: Optional integer, default `7776000` (`90 days`), strict allowed range `[3600, 31536000]` (`1 hour` to `365 days`). Alternatively, callers may omit `ttlSeconds` and pass `expiresAt` (ISO-8601 UTC timestamp within `[now + 1h, now + 365d]`); passing both returns `422 VALIDATION_ERROR`.

### 8. List API Tokens (`GET /api/v1/tokens`)
- Query parameters: `limit` (integer, default `50`, range `1–100`), `offset` (integer, default `0`, min `0`), `status` (optional enum `active | expired | revoked | all`, default `active`).
- Deterministic default sort order: `createdAt DESC, id DESC`.

### 9. Purge Guest User Profile (`DELETE /api/v1/users/{userId}?confirm=true`) — `REV-002 [D6]`
- Path parameter: `userId` (UUIDv7 of target `UserProfile`).
- Query parameter: `confirm=true` (**required**; returns `409 CONFIRMATION_REQUIRED` when absent or not `"true"`).

### 10. Logout (`POST /api/v1/auth/logout`)
```json
{
  "clearGuestPass": false
}
```
- `clearGuestPass`: Optional boolean, default `false` (clears `hb_identity` while preserving an active `hb_guest_pass` unless `true`).

### 11. Local Display Unpair (`POST /api/v1/promotion/displays/local-unpair`)
- Empty JSON object `{}` (or omitted body). Clears `hb_display` locally in the calling browser without revoking any server-side `PromotionDisplaySession`.

## Response / Ack Schema

### 1. Browser Session Introspection (`GET /api/v1/auth/session` — `200 OK`)
```json
{
  "principalType": "COHOST_BROWSER",
  "hasGuestAccess": true,
  "guestPassExpiresAt": null,
  "accessEpoch": 4,
  "user": {
    "id": "0193c9e0-7d4b-7b2a-9c4f-1a2b3c4d5e6f",
    "displayName": "Alex Rivera",
    "avatarUrl": "/api/v1/media/avatars/0193c9e0-7d4b-7b2a-9c4f-1a2b3c4d5e6f/9f86d081884c7d65",
    "isCoHost": true
  },
  "serverTime": "2026-12-18T21:15:00Z"
}
```
- `principalType`: Enum `"ANONYMOUS" | "GUEST_PASS" | "BAR_GUEST_AUTH_UNLOCKED" | "BAR_GUEST_AUTH_LOCKED" | "COHOST_BROWSER"`.
- `guestPassExpiresAt`: `string | null` (ISO-8601 UTC timestamp for `GUEST_PASS` and `BAR_GUEST_AUTH_UNLOCKED`; `null` otherwise).
- `accessEpoch`: `number | null` — **`null` whenever `hasGuestAccess === false`** (`ANONYMOUS` or `BAR_GUEST_AUTH_LOCKED`) so internal House Code rotation counts are never exposed to unauthenticated or locked callers.
- `user`: `object | null` (`null` for `ANONYMOUS` and `GUEST_PASS`; `verifiedEmail` is never included). `user.avatarUrl` is `string | null` and MUST be **`null` whenever `hasGuestAccess === false`** (or when no Home Bar-held avatar copy exists) so locked browsers render initials-only and never trigger `401 AUTH_REQUIRED` against gated `/api/v1/media/avatars/*`.

### 2. Unlock with House Code (`POST /api/v1/auth/house-code` — `200 OK`)
```json
{
  "unlocked": true,
  "accessEpoch": 4,
  "guestPassExpiresAt": "2026-12-19T21:15:00Z",
  "preservedCoHostSession": false,
  "serverTime": "2026-12-18T21:15:00Z"
}
```
- `guestPassExpiresAt`: **`string | null`** — ISO-8601 UTC expiry (`now + 86400s`) when a `hb_guest_pass` cookie is set (`preservedCoHostSession === false`), and **`null` when `preservedCoHostSession === true`** (no `hb_guest_pass` cookie issued for an authenticated Co-Host). When an unlocked Bar Guest re-submits the valid House Code, `guestPassExpiresAt` resets to `now + 86400s` per `REV-002 [D4]`.

### 3. View / Rotate House Code (`GET` / `POST /api/v1/access/house-code` — `200 OK`)
```json
{
  "houseCode": "VESPER-MARTINI-42",
  "accessEpoch": 5,
  "rotatedAt": "2026-12-18T21:20:00Z"
}
```
- `houseCode`: **`string | null`** — always `string` on `GET /api/v1/access/house-code` and on the initial `POST /api/v1/access/house-code`; returned as **`null` on `Idempotency-Key` replay** so plaintext codes are never persisted in `idempotency_keys` (callers fetch the active code via `GET /api/v1/access/house-code`).

### 4. Generate Invite Link (`POST /api/v1/access/invite-links` — `201 Created`)
```json
{
  "inviteUrl": "https://bar.example.com/enter/invite?t=inv1.eyJ2IjoxLCJlcCI6NSwiaWF0IjoxNzk3NjMwMDAwLCJleHAiOjE3OTc3MTY0MDB9.mac",
  "accessEpoch": 5,
  "ttlSeconds": 86400,
  "expiresAt": "2026-12-19T21:20:00Z",
  "serverTime": "2026-12-18T21:20:00Z"
}
```

### 5. Pairing Challenge (`POST /api/v1/promotion/pairings` — `201 Created`) & Claim (`POST /api/v1/promotion/pairings/claim` — `200 OK`)
Challenge response (sets `hb_pair_poll` cookie with `Max-Age=600`):
```json
{
  "pairingId": "0193c9e4-1111-7000-8000-000000000001",
  "pairingCode": "K7M2-P9QX",
  "approvalUrl": "https://bar.example.com/admin/displays/pair?code=K7M2-P9QX",
  "expiresAt": "2026-12-18T21:30:00Z",
  "serverTime": "2026-12-18T21:20:00Z"
}
```
Claim response schema (`status: "pending" | "claimed"`, `displaySessionId: string | null`, `label: string | null`, `expiresAt: string`, `serverTime: string`):

Pending (`200 OK` while awaiting approval; keeps `hb_pair_poll` cookie):
```json
{
  "status": "pending",
  "displaySessionId": null,
  "label": null,
  "expiresAt": "2026-12-18T21:30:00Z",
  "serverTime": "2026-12-18T21:20:30Z"
}
```
Claimed (`200 OK` once approved; atomically marks `claimed`, wipes `handoffCiphertext`, clears `hb_pair_poll`, and sets `hb_display` cookie with `Max-Age=31536000`):
```json
{
  "status": "claimed",
  "displaySessionId": "0193c9e5-2222-7000-8000-000000000002",
  "label": "Living Room TV",
  "expiresAt": "2026-12-18T21:30:00Z",
  "serverTime": "2026-12-18T21:21:05Z"
}
```

### 6. Approve Pairing (`POST /api/v1/promotion/pairings/approve` — `201 Created`) & List Displays (`GET /api/v1/promotion/displays` — `200 OK`)
Approve response (`lastCheckInAt` starts `null` until the display's first `GET /api/v1/promotion/deck` check-in):
```json
{
  "displaySessionId": "0193c9e5-2222-7000-8000-000000000002",
  "label": "Living Room TV",
  "status": "active",
  "createdAt": "2026-12-18T21:21:00Z",
  "lastCheckInAt": null
}
```
List response (`ADR-004` collection envelope, default sort `createdAt DESC, id DESC`; `lastCheckInAt: string | null`):
```json
{
  "items": [
    {
      "id": "0193c9e5-2222-7000-8000-000000000002",
      "label": "Living Room TV",
      "status": "active",
      "createdAt": "2026-12-18T21:21:00Z",
      "lastCheckInAt": "2026-12-18T21:35:00Z",
      "revokedAt": null,
      "pairedByLabel": "Alex Rivera"
    }
  ],
  "pagination": {
    "limit": 50,
    "offset": 0,
    "total": 1,
    "hasMore": false
  }
}
```

### 7. Revoke Display(s) (`DELETE /api/v1/promotion/displays/{id}` & `DELETE /api/v1/promotion/displays` — `200 OK`) & Local Unpair (`POST /api/v1/promotion/displays/local-unpair` — `200 OK`)
Individual revocation (idempotent):
```json
{
  "id": "0193c9e5-2222-7000-8000-000000000002",
  "status": "revoked",
  "alreadyRevoked": false,
  "revokedAt": "2026-12-18T22:00:00Z"
}
```
Revoke-all response:
```json
{
  "revokedCount": 2,
  "revokedAt": "2026-12-18T22:00:00Z"
}
```
Local unpair response (emits `Set-Cookie: hb_display=; HttpOnly; Secure; SameSite=Lax; Path=/; Max-Age=0`):
```json
{
  "clearedLocalCookie": true,
  "serverTime": "2026-12-18T22:00:05Z"
}
```

### 8. Create API Token (`POST /api/v1/tokens` — `201 Created`) & List API Tokens (`GET /api/v1/tokens` — `200 OK`)
Create response (raw `token` returned **once**, never again):
```json
{
  "id": "0193c9e6-3333-7000-8000-000000000003",
  "label": "Home Assistant Bar Sync",
  "token": "hb_tok_aB3dE9fG_0123456789abcdefghijklmnopqrstuvwxyzABCDEFG",
  "tokenPrefix": "aB3dE9fG",
  "maskedToken": "hb_tok_aB3dE9fG…",
  "scope": "write",
  "status": "active",
  "createdAt": "2026-12-18T21:25:00Z",
  "expiresAt": "2027-03-18T21:25:00Z",
  "lastUsedAt": null,
  "createdByDisplayName": "Alex Rivera",
  "creatorIsFormerCoHost": false
}
```
List response (`ADR-004` collection envelope, **`REV-004 [D5]`** creator audit visibility):
```json
{
  "items": [
    {
      "id": "0193c9e6-3333-7000-8000-000000000003",
      "label": "Home Assistant Bar Sync",
      "tokenPrefix": "aB3dE9fG",
      "maskedToken": "hb_tok_aB3dE9fG…",
      "scope": "write",
      "status": "active",
      "createdAt": "2026-12-18T21:25:00Z",
      "expiresAt": "2027-03-18T21:25:00Z",
      "lastUsedAt": "2026-12-18T21:40:00Z",
      "revokedAt": null,
      "revokedReason": null,
      "createdByDisplayName": "Alex Rivera",
      "creatorIsFormerCoHost": true
    }
  ],
  "pagination": {
    "limit": 50,
    "offset": 0,
    "total": 1,
    "hasMore": false
  }
}
```

### 9. Revoke API Token(s) (`DELETE /api/v1/tokens/{id}` & `DELETE /api/v1/tokens` — `200 OK`)
Individual revocation (idempotent):
```json
{
  "id": "0193c9e6-3333-7000-8000-000000000003",
  "status": "revoked",
  "alreadyRevoked": false,
  "revokedAt": "2026-12-18T22:05:00Z"
}
```
Revoke-all response:
```json
{
  "revokedCount": 3,
  "revokedAt": "2026-12-18T22:05:00Z"
}
```

### 10. Purge Guest User Profile (`DELETE /api/v1/users/{userId}?confirm=true` — `200 OK`) — `REV-002 [D6]`
```json
{
  "id": "0193c9e0-9999-7000-8000-000000000009",
  "purged": true,
  "sessionsRevoked": 1,
  "avatarCleanupEnqueued": true
}
```

### 11. Gated OpenAPI 3.1.0 Discovery (`GET /api/v1/openapi.json` — `200 OK`) — `REV-004 [D4]`
Returns a valid OpenAPI `3.1.0` JSON document (`Content-Type: application/json; charset=utf-8`, `Cache-Control: private, no-cache`, `X-Robots-Tag: noindex, nofollow`) documenting every `/api/v1/*` endpoint, `camelCase` schema, `BearerAuth` security scheme, scope requirement, error taxonomy, and API Token hard-block annotations—containing zero live household data or secrets.

## Error & Failure Contract
All `/api/v1/*` error responses use the standard `ADR-004` JSON error envelope (`{ "error": { "code", "message", "retryable", "requestId", "details" } }`) and never leak House Codes, raw tokens, guest emails, or stack traces.

| Code / Condition | HTTP Status | Meaning & `details` Shape | Retryable |
| :--- | :---: | :--- | :---: |
| `BAD_REQUEST` | `400` | Malformed JSON body, unparseable query parameter syntax, or cookie-authenticated mutation (`POST`, `PUT`, `PATCH`, `DELETE`) failing `Origin`/`Referer` CSRF verification (`details: { reason: "csrf_origin_mismatch" }`; never overloads `403 FORBIDDEN_SCOPE`). | No |
| `AUTH_REQUIRED` | `401` | No valid credential presented on a gated API route (including `GET /api/v1/openapi.json` and locked `BAR_GUEST_AUTH_LOCKED` without `hb_guest_pass`). Does **not** increment `tok401:<ip>` when no `Authorization: Bearer` header is present. | No |
| `GUEST_PASS_EXPIRED` | `401` | `hb_guest_pass` exceeded its `24h` TTL (server clears cookie, leaves `hb_identity` untouched). | No |
| `GUEST_PASS_REVOKED` | `401` | `hb_guest_pass` `accessEpoch` no longer matches after a House Code rotation (clears cookie, leaves `hb_identity` untouched). | No |
| `COHOST_SESSION_EXPIRED` | `401` | `hb_identity` exceeded `14d` max lifetime, `7d` idle timeout, or was invalidated by `COHOST_SESSION_GENERATION` sign-out-all (clears stale `hb_identity`). | No |
| `GOOGLE_AUTH_REQUIRED` | `401` | Route requires Google-authenticated `hb_identity` in addition to Guest Access (including when `hb_guest_pass` is valid and `hb_identity` was expired/revoked on `/reviews/me`). | No |
| `DISPLAY_SESSION_INVALID` | `401` | Missing, malformed, or unknown `hb_display` on a Promotion endpoint, or invalid sole `hb_display` on any route (`REV-002 [D5]`: clears `hb_display`; display MUST wipe cache). | No |
| `DISPLAY_SESSION_REVOKED` | `401` | `hb_display` was revoked individually or via revoke-all (`REV-002 [D5]`: clears `hb_display`; display MUST wipe cache). | No |
| `DISPLAY_SESSION_EXPIRED` | `401` | `hb_display` exceeded `30 days` without a check-in (`now - COALESCE(lastCheckInAt, createdAt) > 30d`, `REV-002 [D5]`: clears `hb_display`; display MUST wipe cache). | No |
| `API_TOKEN_INVALID` | `401` | Malformed or unrecognized `Authorization: Bearer` token (increments `tok401:<ip>` **only** when an `Authorization: Bearer` header is actually present). | No |
| `API_TOKEN_EXPIRED` | `401` | `API Token` exceeded its bounded `expiresAt` (increments `tok401:<ip>`). | No |
| `API_TOKEN_REVOKED` | `401` | `API Token` revoked individually, in-app revoke-all, CLI, or `API_TOKEN_GENERATION` kill switch (increments `tok401:<ip>`). | No |
| `HOUSE_CODE_INVALID` | `401` | Non-revealing mismatch on `POST /api/v1/auth/house-code` (increments per-IP brute-force bucket). | No |
| `ENTRY_TOKEN_INVALID` | `401` | Malformed, expired, epoch-mismatched, or revoked-display Rolling QR Token or Invite Link (browser `/enter/*` routes render the zero-data locked House Code HTML gate screen instead of JSON). | No |
| `PAIRING_CODE_INVALID` | `401` | Unknown, expired (`> 10m`), or already-used Pairing Code or invalid `hb_pair_poll` claim secret. | No |
| `FORBIDDEN_COHOST_REQUIRED` | `403` | Authenticated non-allowlisted Google user (or account removed from `COHOST_ALLOWLIST`) called a Co-Host route or `GET /api/v1/openapi.json`. | No |
| `FORBIDDEN_SCOPE` | `403` | Valid, active `DISPLAY_SESSION` (when no valid unlocked `COHOST_BROWSER` or `hb_guest_pass` authorizes the request) called a non-Promotion endpoint, including browser-only auth/pairing endpoints `GET /api/v1/auth/session`, `POST /api/v1/auth/logout`, `POST /api/v1/auth/house-code`, `POST /api/v1/promotion/pairings`, and `POST /api/v1/promotion/pairings/claim` (`REV-002 [D5]`: display MUST NOT wipe cache). | No |
| `PROMOTION_DISPLAY_REQUIRED` | `403` | `GUEST_PASS`, `BAR_GUEST_AUTH_*`, or `COHOST_BROWSER` attempted to render Promotion Mode (`GET /api/v1/promotion/deck`) or mint a Rolling QR Token (`NFR-001`). | No |
| `API_TOKEN_INSUFFICIENT_SCOPE` | `403` | Valid `API Token` lacks required scope (e.g., `read` calling `POST /api/v1/access/invite-links`, or `read`/`write` calling `GET /api/v1/access/house-code` or `GET /api/v1/promotion/displays`). `details: { requiredScope, actualScope }`. | No |
| `API_TOKEN_ACTION_FORBIDDEN` | `403` | Any `API Token` (including `admin`) attempted a hard-blocked action (`/api/v1/tokens*`, Promotion Mode / Rolling QR minting, or Review authorship) or a browser-only auth/pairing endpoint (`GET /api/v1/auth/session`, `POST /api/v1/auth/logout`, `POST /api/v1/auth/house-code`, `POST /api/v1/promotion/pairings`, `POST /api/v1/promotion/pairings/claim`, `POST /api/v1/promotion/displays/local-unpair`). `details: { reason }`. | No |
| `NOT_FOUND` | `404` | Target `displaySessionId`, `apiTokenId`, or `userId` does not exist (never returned before authentication). | No |
| `REFERENCE_CONFLICT` | `409` | Guest profile purge (`DELETE /api/v1/users/{userId}`) rejected because target is an active allowlisted Co-Host or still has Reviews or retained hides (`details: { isActiveCoHost, remainingReviews, retainedHides }`). | No |
| `IDEMPOTENCY_KEY_CONFLICT` | `409` | Reused `Idempotency-Key` with a different request payload on a supported `POST` route. | No |
| `CONFIRMATION_REQUIRED` | `409` | Destructive mutation omitted its required confirmation flag: `confirmEpochRotation: true` on `POST /api/v1/access/house-code` (**`REV-004 [D6]`**) or `confirm=true` on `DELETE /api/v1/users/{userId}`. `details: { requiredField, impact }`. | No |
| `VALIDATION_ERROR` | `422` | Domain/schema constraint violation, including Invite Link `ttlSeconds` outside `[3600, 604800]` (**`REV-004 [D4]`**), API Token `ttlSeconds` outside `[3600, 31536000]` (**`REV-004 [D1]`**), custom House Code `< 12` (including whitespace-only strings) or `> 64` chars on rotation, invalid pagination bounds, or conflicting `ttlSeconds` + `expiresAt`. `details: { fields: [...] }`. | No |
| `RATE_LIMITED` | `429` | Rate-limit quota exceeded. Paired with `Retry-After` and `X-RateLimit-*` headers and `details: { retryAfterSeconds, bucket }`. On browser `/enter/qr` and `/enter/invite` routes, renders the zero-data locked House Code HTML gate screen (`429` + `Retry-After`) rather than JSON. | Yes |
| `INTERNAL_ERROR` | `500` | Unexpected server error (details logged internally with `requestId`). | Yes |
| `SERVICE_UNAVAILABLE` | `503` | Transient PostgreSQL, media storage, or Google OIDC unavailability (fails closed). | Yes |
| `GATEWAY_TIMEOUT` | `504` | Downstream timeout before completion. | Yes |

### Rate-Limit Buckets & Write-Throttling Policy (`REV-004 [D3]`, `ADR-004`)
| Bucket / Operation | Keying | Quota | Store |
| :--- | :--- | :--- | :--- |
| House Code unlock failures (`POST /api/v1/auth/house-code`) | Client IP | `<= 10` failed attempts / `15 min` | PostgreSQL `rate_limit_buckets` |
| Pairing Code approval failures (`POST /api/v1/promotion/pairings/approve`) | Caller ID **and** Client IP | `<= 10` failed attempts / `15 min` | PostgreSQL `rate_limit_buckets` |
| Pairing Code generation (`POST /api/v1/promotion/pairings`) | Client IP | `<= 10` requests / `15 min` | PostgreSQL `rate_limit_buckets` |
| Pairing claim polling (`POST /api/v1/promotion/pairings/claim`) | Client IP / `pollSecret` | `<= 30` req / `min` (nominal `3s`–`5s` poll interval during `10m` pairing window) | In-process LRU (`<= 10,000` keys) |
| Entry token redemption failures (`/enter/qr`, `/enter/invite`) | Client IP | `<= 30` failed attempts / `15 min` (exceeding renders locked House Code HTML gate screen with `429` + `Retry-After`) | PostgreSQL `rate_limit_buckets` |
| Invalid/malformed/expired/revoked `Authorization: Bearer` API Token attempts (`401`) | Client IP (`tok401:<ip>`) | `<= 20` failed attempts / `15 min` (increments **only** when `Authorization: Bearer` is present; missing header returns `401 AUTH_REQUIRED` without incrementing) | PostgreSQL `rate_limit_buckets` |
| Authenticated API Client reads (`GET`/`HEAD`) | `apiTokenId` | `120` req / `min` (burst `30`) | In-process LRU (`<= 10,000` keys) |
| Authenticated API Client mutations (`POST`/`PUT`/`PATCH`/`DELETE`) | `apiTokenId` | `30` req / `min` (burst `10`) | In-process LRU (`<= 10,000` keys) |
| Sibling `routePolicy.rateLimitBucket` specialized quotas (`CTR-006`, `CTR-007`) | `displaySessionId` or Actor ID | `10 req/min` display check-in (`CTR-006`); `10 uploads/min` & `2 exports/15m` (`CTR-007`) | In-process LRU (`<= 10,000` keys) |

- Every `2xx` programmatic API response includes `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset`; every `429` additionally emits `Retry-After` and `X-RateLimit-Remaining: 0`.
- `api_tokens.last_used_at` writes immediately on first use and thereafter `<= 1` write per `5 minutes` per token via a restart-safe conditional `WHERE` guard; `user_sessions.last_seen_at` throttles to `<= 1` write per `15 minutes`; `promotion_display_sessions.last_check_in_at` starts `null`, writes on first `GET /api/v1/promotion/deck` check-in (`routePolicy.isCheckIn === true`), and thereafter throttles to `<= 1` write per `15 minutes` (`ADR-002`, `ADR-004`).

## Compatibility & Versioning
- **Path-Prefix Major Versioning:** All JSON endpoints live under `/api/v1/`. Adding optional request fields, new response fields, new non-breaking error `details` keys, or new endpoints is backward-compatible within `v1` (clients MUST ignore unknown JSON fields). Removing fields, narrowing allowed input ranges, or changing field types/semantics requires `/api/v2/`.
- **Signed Token Payload Versioning:** Compact signed tokens embed `"v": 1` and a type-version prefix (`gp1.`, `inv1.`, `qr1.`, `otx1.`), allowing clean key or format migration without cross-type token confusion.
- **OpenAPI Spec Freshness:** `GET /api/v1/openapi.json` is generated from or validated against the live Zod route schemas in CI so published schemas cannot drift from runtime validation (`ADR-001`, `ADR-004`).
