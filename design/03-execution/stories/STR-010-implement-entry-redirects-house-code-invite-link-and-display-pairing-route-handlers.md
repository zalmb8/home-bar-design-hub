---
id: STR-010
type: str
title: "Implement Entry Redirects, House Code, Invite Link, and Display Pairing Route Handlers"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-002]
  implements: [CMP-001, CTR-002, DOM-002]
  governed_by: [NFR-001, NFR-003, ADR-002, ADR-004]
  verified_by: [VER-002]
  informed_by: [RFC-001]
---

# STR-010: Implement Entry Redirects, House Code, Invite Link, and Display Pairing Route Handlers

## Goal
Implement the `CMP-001` access, House Code, Invite Link, and Display Pairing domain services (`src/modules/access/access-service.ts`) and all corresponding browser redirect and `/api/v1/*` Next.js Route Handlers defined in `CTR-002`. Prerequisites: `STR-007`, `STR-009`, `STR-019` (`cocktailExists`).

## Scope
**In Scope:**

- Domain service functions in `home-bar-app:src/modules/access/access-service.ts` for House Code verification, on-demand decryption/viewing, atomic rotation (`access_epoch + 1`), Invite Link minting (`[3600, 604800]` strict bounds), Pairing Code creation/claim/approval (`handoffCiphertext` AES-256-GCM sealing and wipe on claim), paired display listing (`createdAt DESC, id DESC`), and idempotent individual/revoke-all display revocations.
- Token-stripping `303 See Other` entry routes (`GET /enter/qr?t=<token>` calling `CTR-003` `cocktailExists(cid)`, and `GET /enter/invite?t=<token>`) with `429` HTML gate fallback.
- Browser session and gate endpoints (`GET /api/v1/auth/session`, `POST /api/v1/auth/logout`, `POST /api/v1/auth/house-code`).
- Co-Host / `API_TOKEN` access administration endpoints (`GET` / `POST /api/v1/access/house-code`, `POST /api/v1/access/invite-links`).
- Display pairing, listing, revocation, and browser-local unpair endpoints (`POST /api/v1/promotion/pairings`, `POST /api/v1/promotion/pairings/claim`, `POST /api/v1/promotion/pairings/approve`, `GET` / `DELETE /api/v1/promotion/displays`, `DELETE /api/v1/promotion/displays/[id]`, `POST /api/v1/promotion/displays/local-unpair`).
- Registering all `CTR-002` route Zod schemas in `src/lib/openapi/manifest.ts`.

**Out of Scope:**

- API Token CRUD/revocation (`/api/v1/tokens*`), Step-2 guest `UserProfile` purge (`/api/v1/users/[userId]`), and `GET /api/v1/openapi.json` (owned by `STR-011`).
- Google OIDC routes (`/auth/google/{start,callback}`, owned by `STR-008`).
- `cocktailExists(cocktailId)` database implementation in `src/modules/catalog/projections.ts` (owned by `EPC-004` / `STR-019`, which lands before this story).
- Browser UI pages (owned by `STR-012`).

## Target Files / Modules
- `home-bar-app:src/modules/access/access-service.ts` — Core business logic for House Code, Invite Links, Pairing Challenges/Approval/Claim, and Display Session listing/revocation.
- `home-bar-app:src/app/enter/qr/route.ts` — `GET /enter/qr?t=<token>`.
- `home-bar-app:src/app/enter/invite/route.ts` — `GET /enter/invite?t=<token>`.
- `home-bar-app:src/app/api/v1/auth/session/route.ts` — `GET /api/v1/auth/session`.
- `home-bar-app:src/app/api/v1/auth/logout/route.ts` — `POST /api/v1/auth/logout`.
- `home-bar-app:src/app/api/v1/auth/house-code/route.ts` — `POST /api/v1/auth/house-code`.
- `home-bar-app:src/app/api/v1/access/house-code/route.ts` — `GET` & `POST /api/v1/access/house-code`.
- `home-bar-app:src/app/api/v1/access/invite-links/route.ts` — `POST /api/v1/access/invite-links`.
- `home-bar-app:src/app/api/v1/promotion/pairings/route.ts` — `POST /api/v1/promotion/pairings`.
- `home-bar-app:src/app/api/v1/promotion/pairings/claim/route.ts` — `POST /api/v1/promotion/pairings/claim`.
- `home-bar-app:src/app/api/v1/promotion/pairings/approve/route.ts` — `POST /api/v1/promotion/pairings/approve`.
- `home-bar-app:src/app/api/v1/promotion/displays/route.ts` — `GET` & `DELETE /api/v1/promotion/displays`.
- `home-bar-app:src/app/api/v1/promotion/displays/[id]/route.ts` — `DELETE /api/v1/promotion/displays/{id}`.
- `home-bar-app:src/app/api/v1/promotion/displays/local-unpair/route.ts` — `POST /api/v1/promotion/displays/local-unpair`.
- `home-bar-app:src/lib/openapi/manifest.ts` — appends this story's route registrations.

## Implementation Details
Every handler calls `authenticateRequest` with a policy written `satisfies RoutePolicy`, returns `result.response` when `ok` is false, and appends `auth.setCookieHeaders` and `auth.rateLimitHeaders`. Cookies are written only with `serializeSetCookie` / `serializeClearCookie`, and env values are read through `getEnv()`. `rotated_by_label` and `paired_by_label` are `auth.displayName` (for an API Token, its label) truncated to `80` Unicode code points: `Array.from(name).slice(0, 80).join("")`. Validation failures use `{ field, code, message }` entries.

1. **Token-Stripping Entry Redirects (`GET /enter/qr`, `GET /enter/invite`, `CTR-002`, `REV-002 [D4]`):**
   - Both routes emit `Cache-Control: no-store`, `Referrer-Policy: no-referrer`, and `X-Robots-Tag: noindex, nofollow`.
   - Check `entry:<ip>` DB rate limit (`<= 30` failures / `15m`) first: if blocked, render a minimal zero-data locked House Code HTML gate response with HTTP status **`429`** and `Retry-After` header (never JSON).
   - Read `?t=<token>`. Validate token via `STR-007` against live `guest_access_policy.access_epoch`:
     - `/enter/qr`: verify `qr1.*` MAC, `now < exp`, `exp - iat <= 3600`, `ep === currentAccessEpoch`, **and** query `promotion_display_sessions[dsid]` verifying `revoked_at IS NULL AND now - COALESCE(last_check_in_at, created_at) <= 30 days`.
     - `/enter/invite`: verify `inv1.*` MAC, `now < exp`, `3600 <= exp - iat <= 604800`, and `ep === currentAccessEpoch`.
   - On failure: record an `entry:<ip>` failure, set no cookie, and redirect `303 See Other` to `/gate?error=entry_invalid`. The first `30` failures in a window get this redirect; from the 31st request on, the pre-check above answers `429`.
   - On success:
     - Check whether caller already holds a valid `COHOST_BROWSER` session: if so, preserve Co-Host session without issuing or downgrading to `hb_guest_pass`.
     - Otherwise, sign a fresh `24h` `gp1.*` token (`iat = now`, `exp = now + 86400`, `ep = currentAccessEpoch`, `src = "qr" | "invite"`, refreshing any older Guest Pass per `REV-002 [D4]`) and set `hb_guest_pass` (`HttpOnly`, `Secure` in prod, `SameSite=Lax`, `Path=/`, `Max-Age=86400`).
     - For `/enter/qr`: if `cid !== null`, call `await cocktailExists(cid)` (`src/modules/catalog/projections.ts`); redirect `303 See Other` to `/cocktails/${cid}` if `true`, or `/?notice=cocktail_unavailable` if `false`. If `cid === null`, redirect `303 See Other` to `/`.
     - For `/enter/invite`: redirect `303 See Other` to `/`.
2. **Browser Session Introspection, Logout & Manual House Code Unlock (`/api/v1/auth/*`):**
   - All three routes reject any `API_TOKEN` (`403 API_TOKEN_ACTION_FORBIDDEN`) and any sole active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE` after auth-before-scope check), and list `BAR_GUEST_AUTH_LOCKED` in `allowedPrincipals` so it can inspect session state, log out, or unlock.
   - **`GET /api/v1/auth/session`:** Returns `{ principalType, hasGuestAccess, guestPassExpiresAt, accessEpoch, user, serverTime }` (`guestPassExpiresAt` from `auth`). When `hasGuestAccess === false` (`ANONYMOUS` or `BAR_GUEST_AUTH_LOCKED`), MUST serialize `accessEpoch: null` and `user.avatarUrl: null` (never exposing `verifiedEmail` or gated avatar URLs).
   - **`POST /api/v1/auth/logout`:** Allowed for `BAR_GUEST_AUTH_UNLOCKED`, `BAR_GUEST_AUTH_LOCKED`, `COHOST_BROWSER`. Body `{ clearGuestPass?: boolean }` (default `false`). Sets `user_sessions.revoked_at = now` for `auth.userSessionId`, clears `hb_identity` (`Max-Age=0`), and clears `hb_guest_pass` only when `clearGuestPass === true`. Returns `200 OK` `{ loggedOut: true, clearedGuestPass: boolean, serverTime }`.
   - **`POST /api/v1/auth/house-code`:** Checks `hc:<ip>` DB rate limit (`<= 10` failures / `15m`; `429 RATE_LIMITED` + `Retry-After`). Validates body `{ houseCode: z.string().min(1).max(128) }`. Canonicalizes and verifies against `guest_access_policy.house_code_hash` in constant time (never decrypting `house_code_ciphertext` on this public path). On mismatch: increments `hc:<ip>` and returns non-revealing `401 HOUSE_CODE_INVALID`. On match: if `COHOST_BROWSER`, preserves Co-Host session and returns `{ unlocked: true, accessEpoch, guestPassExpiresAt: null, preservedCoHostSession: true, serverTime }`; otherwise sets fresh `24h` `hb_guest_pass` (`src: "code"`) and returns `{ unlocked: true, accessEpoch, guestPassExpiresAt, preservedCoHostSession: false, serverTime }`.
3. **House Code View/Rotate & Invite Link Minting (`/api/v1/access/*`):**
   - **`GET /api/v1/access/house-code`:** Allowed for `COHOST_BROWSER` and `API_TOKEN (admin)` with `isCoHostOnly: true` (`read`/`write` → `403 API_TOKEN_INSUFFICIENT_SCOPE`; non-Co-Host browsers → `403 FORBIDDEN_COHOST_REQUIRED`). Decrypts `house_code_ciphertext` via `STR-007` and returns `200 OK` `{ houseCode, accessEpoch, rotatedAt }`.
   - **`POST /api/v1/access/house-code`:** Allowed for `COHOST_BROWSER` and `API_TOKEN (admin)` with `isCoHostOnly: true`. Supports `Idempotency-Key` (`STR-009`) through `withIdempotencyKey` with `sanitizeForCache: (res) => ({ ...res, houseCode: null })` so plaintext House Codes are never persisted in `idempotency_keys`.
     - If `confirmEpochRotation !== true`, return **`409 CONFIRMATION_REQUIRED`** (`details: { requiredField: "confirmEpochRotation", impact: "invalidates_guest_passes_invite_links_and_rolling_qr_tokens" }`) per `REV-004 [D6]`.
     - If `houseCode` is omitted or `null`, generate a code with `generateUnambiguousCode()` (31-char alphabet, `crypto.randomInt`). If `houseCode` is a string, canonicalize and enforce `6..64` characters (whitespace-only fails `< 6` → `422 VALIDATION_ERROR`).
     - In one PostgreSQL transaction, update `guest_access_policy` (`id = 1`): `access_epoch = access_epoch + 1`, new `house_code_hash`, `house_code_ciphertext`, `house_code_nonce`, `rotated_at = now`, `rotated_by_actor_type`, `rotated_by_actor_id`, `rotated_by_label`. Return `200 OK` `{ houseCode, accessEpoch, rotatedAt }`.
   - **`POST /api/v1/access/invite-links`:** Allowed for `COHOST_BROWSER` and `API_TOKEN (write | admin)` with `isCoHostOnly: true`. Supports `Idempotency-Key`. Validates `{ ttlSeconds?: integer }` defaulting to `86400`; rejects any value `< 3600` or `> 604800` with **`422 VALIDATION_ERROR`** (`details: { fields: [{ field: "ttlSeconds", code: "out_of_range", message: "ttlSeconds must be between 3600 and 604800" }] }`, never clamping, per `REV-004 [D4]`). Reads live `access_epoch`, signs `inv1.*`, returns `201 Created` `{ inviteUrl: "${getEnv().APP_ORIGIN}/enter/invite?t=${token}", accessEpoch, ttlSeconds, expiresAt, serverTime }`.
4. **Display Pairing, Listing, Revocation & Local Unpair (`/api/v1/promotion/*`):**
   - **`POST /api/v1/promotion/pairings`:** Public unpaired display browser (rejects `API_TOKEN` with `403 API_TOKEN_ACTION_FORBIDDEN`, rejects sole active `DISPLAY_SESSION` with `403 FORBIDDEN_SCOPE`). Enforces `pair_create:<ip>` DB rate limit (`<= 10 / 15m`). Generates 8-char unambiguous `pairingCode` (`XXXX-XXXX`), 256-bit `pollSecret`, inserts `display_pairing_codes` (`status = 'pending'`, `expires_at = now + 600s`), sets `hb_pair_poll` cookie (`HttpOnly`, `Secure` in prod, `SameSite=Lax`, `Path=/`, `Max-Age=600`), returns `201 Created` `{ pairingId, pairingCode, approvalUrl: "${getEnv().APP_ORIGIN}/admin/displays/pair?code=${pairingCode}", expiresAt, serverTime }`.
   - **`POST /api/v1/promotion/pairings/claim`:** Display browser with `hb_pair_poll` (rejects `API_TOKEN` `403 API_TOKEN_ACTION_FORBIDDEN`, sole active `DISPLAY_SESSION` `403 FORBIDDEN_SCOPE`). Enforces `pairing_claim` in-process LRU rate limit (`<= 30 req/min` per IP / `pollSecret`). Looks up `display_pairing_codes` by `sha256Bytes(pollSecret)`:
     - Missing, `claimed`, `expired`, or `now >= expires_at` (marking `status = 'expired'`, wiping `handoff_ciphertext = NULL, handoff_nonce = NULL` if elapsed) → clears `hb_pair_poll` and returns `401 PAIRING_CODE_INVALID`.
     - `status === 'pending'` → keeps `hb_pair_poll`, returns `200 OK` `{ status: "pending", displaySessionId: null, label: null, expiresAt, serverTime }`.
     - `status === 'approved'` → atomically executes `UPDATE display_pairing_codes SET status = 'claimed', claimed_at = $now, handoff_ciphertext = NULL, handoff_nonce = NULL WHERE id = $id AND status = 'approved' AND expires_at > $now RETURNING display_session_id` (reading `handoff_ciphertext`/`handoff_nonce` inside the same `FOR UPDATE` transaction before wiping), opens `rawDisplayToken` via `openPairingHandoff`, clears `hb_pair_poll` (`Max-Age=0`), sets `hb_display=<rawDisplayToken>` (`HttpOnly`, `Secure` in prod, `SameSite=Lax`, `Path=/`, `Max-Age=31536000`), and returns `200 OK` `{ status: "claimed", displaySessionId, label, expiresAt, serverTime }`.
   - **`POST /api/v1/promotion/pairings/approve`:** Allowed for `COHOST_BROWSER` and `API_TOKEN (admin)` with `isCoHostOnly: true`. Supports `Idempotency-Key`. Checks `pair_approve_actor:<actorKey>` and `pair_approve_ip:<ip>` DB rate limits (`<= 10` failures / `15m`). Normalizes `pairingCode` (stripping whitespace/hyphens, uppercasing) and validates optional `label` (`1..80` trimmed chars or `null`). In one PostgreSQL transaction: locks `display_pairing_codes` (`WHERE code_hash = $hash AND status = 'pending' AND expires_at > $now FOR UPDATE`); if zero rows, rolls back the approval transaction, then increments both DB rate-limit buckets outside that rolled-back transaction (so the failure counts commit durably) and returns `401 PAIRING_CODE_INVALID`. Otherwise creates `promotion_display_sessions` (`last_check_in_at: null`, `revoked_at: null`), seals `rawDisplayToken` with `sealPairingHandoff`, updates pairing code to `status = 'approved'`, `approved_at = now`, `display_session_id`, `handoff_ciphertext`, `handoff_nonce`, and returns `201 Created` `{ displaySessionId, label, status: "active", createdAt, lastCheckInAt: null }`.
   - **`GET /api/v1/promotion/displays`:** Allowed for `COHOST_BROWSER` and `API_TOKEN (admin)` with `isCoHostOnly: true`. Strict pagination via `src/lib/http/pagination.ts` (`limit` `1..100`, default `50`; `offset` `>= 0`, default `0`; `422` on invalid bounds) and `status` filter (`active | revoked | idle_expired | all`, default `active`). Computes derived status against `COALESCE(last_check_in_at, created_at) > 30d`, orders deterministically by `created_at DESC, id DESC`, returns `ADR-004` `{ items, pagination }`.
   - **`DELETE /api/v1/promotion/displays/[id]`:** Allowed for `COHOST_BROWSER` and `API_TOKEN (admin)` with `isCoHostOnly: true`. Validates UUIDv7 syntax (`400 BAD_REQUEST` if malformed). Looks up display: nonexistent → `404 NOT_FOUND`; already revoked → `200 OK` `{ id, status: "revoked", alreadyRevoked: true, revokedAt }`; active or `IdleExpired` → sets `revoked_at = now, revoked_reason = 'individual'`, returns `200 OK` `{ id, status: "revoked", alreadyRevoked: false, revokedAt }`.
   - **`DELETE /api/v1/promotion/displays`:** Allowed for `COHOST_BROWSER` and `API_TOKEN (admin)` with `isCoHostOnly: true`. Updates all rows `WHERE revoked_at IS NULL` to `revoked_at = now, revoked_reason = 'revoke_all'`, returns `200 OK` `{ revokedCount, revokedAt }`.
   - **`POST /api/v1/promotion/displays/local-unpair`:** Allowed for any browser cookie state (including `DISPLAY_SESSION`, CSRF-checked when cookies are present; rejects `API_TOKEN` with `403 API_TOKEN_ACTION_FORBIDDEN`). Appends `serializeClearCookie("hb_display", getEnv())` without modifying PostgreSQL, returning `200 OK` `{ clearedLocalCookie: true, serverTime }`.

## Acceptance Criteria
- [ ] `GET /enter/qr?t=<token>` and `GET /enter/invite?t=<token>` strip entry tokens via `303 See Other`, preserve `COHOST_BROWSER` without issuing `hb_guest_pass`, refresh an existing `hb_guest_pass` to a full `24h` (`REV-002 [D4]`), redirect deleted `cid` targets to `/?notice=cocktail_unavailable` via `cocktailExists(cid)`, and return a zero-data `429` HTML gate page (with `Retry-After`) when `entry:<ip>` exceeds `30 / 15m`.
- [ ] `GET /api/v1/auth/session` returns `accessEpoch: null` and `user.avatarUrl: null` whenever `hasGuestAccess === false`, and never exposes `verifiedEmail`.
- [ ] `POST /api/v1/access/house-code` returns `409 CONFIRMATION_REQUIRED` when `confirmEpochRotation !== true`, `422 VALIDATION_ERROR` for whitespace-only or `< 6` / `> 64` char codes, atomically increments `access_epoch`, immediately invalidates `100%` of prior Guest Passes / Invite Links / Rolling QR Tokens, and returns `houseCode: null` on `Idempotency-Key` replay.
- [ ] `POST /api/v1/access/invite-links` defaults `ttlSeconds` to `86400`, rejects `< 3600` or `> 604800` with `422 VALIDATION_ERROR` (never clamping), and generates `/enter/invite?t=inv1.*`.
- [ ] Display pairing enforces `10m` expiry, single-use atomic approval and claim, `<= 30 req/min` claim polling, `handoffCiphertext`/`handoffNonce` wipe to `NULL` on claim or expiry, `lastCheckInAt: null` on creation, and immediate revocation (including `IdleExpired` -> `Revoked` and idempotent repeat `200 OK` `alreadyRevoked: true`) that invalidates all Rolling QR Tokens minted by that display.
- [ ] `POST /api/v1/promotion/displays/local-unpair` clears `hb_display` locally without revoking the server-side `PromotionDisplaySession`.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Concurrent `POST /api/v1/promotion/pairings/claim` requests race right after approval | Row-locked `UPDATE ... WHERE status = 'approved' AND expires_at > NOW()` lets exactly one claim succeed (`200 OK`, sets `hb_display`, wipes `handoffCiphertext`); loser receives `401 PAIRING_CODE_INVALID`. |
| Pairing code approved, then `10 minutes` pass before display calls `claim` | `claim` transitions row to `expired`, wipes `handoffCiphertext`/`handoffNonce` to `NULL`, clears `hb_pair_poll`, and returns `401 PAIRING_CODE_INVALID`. |
| `API_TOKEN (write)` calls `GET /api/v1/access/house-code` or `GET /api/v1/promotion/displays` | Rejected with `403 API_TOKEN_INSUFFICIENT_SCOPE` (`details: { requiredScope: "admin", actualScope: "write" }`). |
| `API_TOKEN (read)` calls `POST /api/v1/access/invite-links` | Rejected with `403 API_TOKEN_INSUFFICIENT_SCOPE` (`details: { requiredScope: "write", actualScope: "read" }`). |
| `POST /api/v1/auth/house-code` receives 11th failed attempt within 15 minutes from same IP | Returns `429 RATE_LIMITED` with `Retry-After`, `X-RateLimit-Remaining: 0`, and `details: { retryAfterSeconds, bucket: "hc" }`. |
| `GET /api/v1/promotion/displays?limit=500` or `?offset=-1` | Rejected with `422 VALIDATION_ERROR` (never clamped, `ADR-004`). |
| Case-variant or percent-encoded entry URL (`/ENTER/qr`, `/%65nter/qr`) *(routed from `STR-002` review `SEC-T2`)* | Recheck `src/middleware.ts` `Referrer-Policy: no-referrer` matching on `/enter/*` and `/auth/google/*` when landing entry routes to confirm non-canonical paths either 404 or emit `no-referrer`. |
| Approved pairing code expires without ever being claimed *(routed from `STR-006` review `SEC-N1`)* | Add an opportunistic wipe of elapsed `approved` rows (`SET status = 'expired', handoff_ciphertext = NULL, handoff_nonce = NULL WHERE status = 'approved' AND expires_at <= NOW()`) during pairing code creation/approval so unclaimed sealed tokens do not linger past expiry. |
| Crypto seam guards on entry, unlock, decrypt, and pairing approve *(routed from `STR-007` review `DI-N1`, `SEC-N2`, `SEC-N3`, `COR-N1`, `COR-N2`)* | Verify active non-idle `dsid` on `/enter/qr`; apply length (`1..128`) and `hc:<ip>` rate limits before scrypt on unlock; emit a secret-free diagnostic when `CryptoDecryptionError` fires; decide explicitly whether malformed pairing codes (`422` from `normalizePairingCode`) increment `pair_approve_*` limits; note Greek NFC-then-uppercase non-idempotence on 8 code points (`DI-N1`). |
| Rate-limit burst atomicity, pairing limit exhaustion tests, and `guardedTransaction` *(routed from `STR-009` review `DI-N1`, `COR-N2`, `COR-N7`)* | Use `guardedTransaction` (rather than `getDb().transaction()`) for `STR-010` transactions; exhaust `pair_create`, `pair_approve_actor`, and `pair_approve_ip` in handler tests; note check-then-record parallel burst overshoot on `hc:<ip>` / `pair_approve_*` (use atomic reserve or document bounded overshoot). |

## Verification
- Verified by `VER-002` cases `T17` (`/enter/qr` & `/enter/invite` redemption, Co-Host preservation, `24h` refresh, deleted `cid` fallback, `429` HTML gate), `T18` (House Code verify/view/rotate, `409 CONFIRMATION_REQUIRED`, `Idempotency-Key` `houseCode: null` replay, immediate epoch revocation), `T19` (Invite Link `[3600, 604800]` strict `422` bounds & scope checks), and `T20` (Display Pairing challenge/approve/claim race + `handoffCiphertext` wipe + immediate revocation killing minted Rolling QR Tokens + `local-unpair`).
