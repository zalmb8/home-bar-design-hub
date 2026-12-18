---
id: CTR-002
type: ctr
title: "Guest Access, Auth, Pairing, and API Token API"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-002, ADR-004]
  informed_by: [RFC-001]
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
- Cookie-authenticated state-changing requests (`POST`, `PUT`, `PATCH`, `DELETE`) enforce `SameSite=Lax` plus server-side `Origin` (or `Referer`) exact-origin matching against the configured app origin. Requests carrying `Authorization: Bearer <token>` are evaluated exclusively as `API Client` (`ACT-003`), exempt from cookie CSRF checks, and never fall back to browser cookies (`ADR-002`).
- JSON bodies and query parameters use strict `camelCase`, ISO-8601 UTC `Z` timestamps, and explicit `null` for unset optional scalars (`ADR-004`).

## Interface Definition
- **Protocol:** HTTPS REST/JSON (`/api/v1/*`, `application/json; charset=utf-8`) + HTTP browser redirects (`/enter/*`, `/auth/google/*`) + in-process TypeScript service contract for `CMP-002`–`CMP-005`.
- **Auth & Principal Classes:**
  - `ANONYMOUS`: No valid credential.
  - `GUEST_PASS`: Valid `hb_guest_pass` signed cookie (`gp1.*`, `<= 24h`, matching active `accessEpoch`).
  - `BAR_GUEST_AUTH`: Valid `hb_identity` session whose `verifiedEmail` is NOT on `COHOST_ALLOWLIST` (or is `null`); grants Review authorship only when paired with `GUEST_PASS`.
  - `COHOST_BROWSER`: Valid `hb_identity` session (`<= 14d` max, `<= 7d` idle, matching `COHOST_SESSION_GENERATION`) whose `verifiedEmail` is non-null and currently in `COHOST_ALLOWLIST` (re-checked on every request).
  - `DISPLAY_SESSION`: Valid `hb_display` cookie (`revokedAt IS NULL`, `now - lastCheckInAt <= 30d`). Strictly read-only on Promotion Mode routes (`CTR-006`) and eligible Hero Photo/avatar media (`CTR-007`). **Auth-before-scope invariant (`REV-002 [D5]`):** `401 DISPLAY_SESSION_*` is always evaluated before `403 FORBIDDEN_SCOPE`.
  - `API_TOKEN (<scope>)`: `Authorization: Bearer hb_tok_<8-char-base62>_<43-char-base64url>` (`read`, `write`, or `admin`, `revokedAt IS NULL`, `expiresAt > now`, matching `API_TOKEN_GENERATION`). Query-parameter and cookie-based API Token submission are rejected (`REV-004 [D2]`). No CLI bootstrap minting helper exists (`ADR-002`).

### Endpoint & Authorization Matrix
| Method & Path | Allowed Principals | `Idempotency-Key` | Notes / Deferred Resolution |
| :--- | :--- | :---: | :--- |
| `GET /enter/qr?t=<token>` | Public (browser) | No | Validates `qr1.*` (`45m` TTL, active `accessEpoch`, active non-revoked `dsid`). Preserves `COHOST_BROWSER` without downgrade; otherwise issues fresh `24h` `hb_guest_pass` (**`REV-002 [D4]`**). `303 See Other` to `/cocktails/{cid}` or `/` (with notice if `cid` deleted). |
| `GET /enter/invite?t=<token>` | Public (browser) | No | Validates `inv1.*` (active `accessEpoch`, valid TTL). Preserves `COHOST_BROWSER`; otherwise issues fresh `24h` `hb_guest_pass` (**`REV-002 [D4]`**). `303 See Other` to `/`. |
| `GET /auth/google/start?returnTo=<path>` | Public (browser) | No | Validates same-origin `returnTo`, sets `10m` signed `hb_oidc_tx`, redirects `302` to Google (`CTR-001`). |
| `GET /auth/google/callback` | Public (browser) | No | Verifies `hb_oidc_tx` & Google ID token (`CTR-001`), upserts `UserProfile` (`DOM-001`), triggers SSRF-safe avatar copy (`CMP-005`), issues `hb_identity`, redirects `303` to `returnTo` (non-allowlisted users without `hb_guest_pass` stay locked at gate). |
| `GET /api/v1/auth/session` | Browser (`ANONYMOUS`, `GUEST_PASS`, `BAR_GUEST_AUTH`, `COHOST_BROWSER`) | No | Returns caller's non-sensitive session state (zero emails/tokens). Rejects `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) and `API_TOKEN` (`403 API_TOKEN_ACTION_FORBIDDEN`). |
| `POST /api/v1/auth/logout` | Browser (`BAR_GUEST_AUTH`, `COHOST_BROWSER`) | No | Revokes current `user_sessions` row and clears `hb_identity` (optionally clears `hb_guest_pass` when `clearGuestPass: true`). |
| `POST /api/v1/auth/house-code` | Browser (`ANONYMOUS`, `GUEST_PASS`, `BAR_GUEST_AUTH`, `COHOST_BROWSER`) | No | Verifies canonicalized House Code against Argon2id/scrypt hash. Preserves `COHOST_BROWSER`; otherwise sets fresh `24h` `hb_guest_pass` (**`REV-002 [D4]`**). DB rate-limited (`<= 10` failures / `15m` per IP). |
| `GET /api/v1/access/house-code` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No | Decrypts `house_code_ciphertext` on demand and returns active `houseCode`, `accessEpoch`, and `rotatedAt`. `read`/`write` API Tokens → `403 API_TOKEN_INSUFFICIENT_SCOPE`. |
| `POST /api/v1/access/house-code` | `COHOST_BROWSER`, `API_TOKEN (admin)` | Yes* | Rotates active House Code and atomically increments `accessEpoch`. **`REV-004 [D6]`:** requires `confirmEpochRotation: true` (`409 CONFIRMATION_REQUIRED` when omitted/`false`). *Replay cache stores only non-secret `{ accessEpoch, rotatedAt }`. |
| `POST /api/v1/access/invite-links` | `COHOST_BROWSER`, `API_TOKEN (write \| admin)` | Yes | Mints expiring `inv1.*` Invite Link. **`REV-004 [D4]`:** optional `ttlSeconds` defaults to `86400`; strict `[3600, 604800]` range (`422 VALIDATION_ERROR` outside bounds, never clamped). |
| `POST /api/v1/promotion/pairings` | Public unpaired display browser | No | Issues `10m` single-use `Pairing Code` (`XXXX-XXXX`), sets `hb_pair_poll` cookie. DB rate-limited (`<= 10` / `15m` per IP). Zero Cocktail data. |
| `POST /api/v1/promotion/pairings/claim` | Display browser with `hb_pair_poll` | No | Polls pairing status; once `approved`, atomically marks `claimed`, wipes `handoffCiphertext`, clears `hb_pair_poll`, and sets persistent `hb_display` cookie. |
| `POST /api/v1/promotion/pairings/approve` | `COHOST_BROWSER`, `API_TOKEN (admin)` | Yes | Approves a pending `Pairing Code` with optional device `label`. DB rate-limited (`<= 10` failures / `15m` per caller ID and IP). |
| `GET /api/v1/promotion/displays` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No | Paginated list of paired Promotion Display Sessions (`limit` default `50`, range `1–100`; `offset` default `0`; `status` filter). |
| `DELETE /api/v1/promotion/displays/{id}` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No (idempotent) | Immediately revokes one display session and all Rolling QR Tokens it minted. Returns `200 OK` even if already revoked; `404 NOT_FOUND` if nonexistent. |
| `DELETE /api/v1/promotion/displays` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No (idempotent) | Immediately revokes all active Promotion Display Sessions and their minted Rolling QR Tokens. |
| `POST /api/v1/tokens` | **`COHOST_BROWSER` ONLY** | **No** | **Hard Ban 1:** any `API_TOKEN` (including `admin`) → `403 API_TOKEN_ACTION_FORBIDDEN`. **`REV-004 [D1]`:** `ttlSeconds` default `7776000` (`90d`), strict `[3600, 31536000]` (`[1h, 365d]`). Returns raw `hb_tok_*` secret **once**; omits `Idempotency-Key` caching so raw secrets are never persisted. |
| `GET /api/v1/tokens` | **`COHOST_BROWSER` ONLY** | No | **Hard Ban 1:** any `API_TOKEN` → `403 API_TOKEN_ACTION_FORBIDDEN`. Paginated token audit list with `maskedToken`, `scope`, `expiresAt`, `lastUsedAt`, `createdByDisplayName`, and `creatorIsFormerCoHost` (**`REV-004 [D5]`**). |
| `DELETE /api/v1/tokens/{id}` | **`COHOST_BROWSER` ONLY** | No (idempotent) | **Hard Ban 1:** any `API_TOKEN` → `403 API_TOKEN_ACTION_FORBIDDEN`. Immediately revokes one API Token; `200 OK` if already revoked, `404 NOT_FOUND` if unknown. |
| `DELETE /api/v1/tokens` | **`COHOST_BROWSER` ONLY** | No (idempotent) | **Hard Ban 1:** any `API_TOKEN` → `403 API_TOKEN_ACTION_FORBIDDEN`. Immediately revokes all active API Tokens in-app. |
| `DELETE /api/v1/users/{userId}?confirm=true` | `COHOST_BROWSER`, `API_TOKEN (admin)` | No | **`REV-002 [D6]`:** Purges a non-Co-Host guest `UserProfile` once it has `0` Reviews and `0` retained hides. Requires `confirm=true` (`409 CONFIRMATION_REQUIRED`). Atomically revokes sessions, enqueues avatar deletion in `media_deletion_outbox`, and deletes the profile while preserving `api_tokens` creator attribution (`ON DELETE SET NULL`). |
| `GET /api/v1/openapi.json` | `COHOST_BROWSER`, `API_TOKEN (read \| write \| admin)` | No | **`REV-004 [D4]`:** Gated OpenAPI 3.1.0 specification. `401 AUTH_REQUIRED` unauthenticated; `403 FORBIDDEN_COHOST_REQUIRED` for Bar Guests; `403 FORBIDDEN_SCOPE` for `DISPLAY_SESSION`. |

### Internal Server-Side Auth & Token Contract (Consumed by `CMP-002`–`CMP-005`)
- `authenticateRequest(request, routePolicy) -> AuthContext | ErrorResponse`:
  - Resolves principal class with auth-before-scope ordering (`REV-002 [D5]`), enforces zero credential mixing, checks `accessEpoch` / `COHOST_ALLOWLIST` / `COHOST_SESSION_GENERATION` / `API_TOKEN_GENERATION` / `revokedAt` / idle expiry, checks rate limits, and triggers non-blocking throttled `lastUsedAt` (`5m`), `lastCheckInAt` (`15m`), or `lastSeenAt` (`15m`) updates (`REV-004 [D3]`).
  - Returns typed `AuthContext`: `{ principalType, userProfileId, displayName, isCoHost, guestPassEpoch, displaySessionId, apiTokenId, apiTokenScope, requestId }`.
- `mintRollingQrToken(authContext, cocktailId | null) -> { token, redeemUrl, expiresAt, serverTime }`:
  - Invoked exclusively by `CMP-004` (`CTR-006`) when `authContext.principalType === "DISPLAY_SESSION"`; rejects any other principal type at runtime with `PROMOTION_DISPLAY_REQUIRED` (`NFR-001`). Mints a `45-minute` (`2700s`) `qr1.*` token bound to current `accessEpoch` and `authContext.displaySessionId`.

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
  "houseCode": "VESPER-42",
  "confirmEpochRotation": true
}
```
- `confirmEpochRotation`: **Required boolean `true`**. Omitting it or passing `false` returns `409 CONFIRMATION_REQUIRED`.
- `houseCode`: Optional string (`6..64` chars after trim/NFC/uppercase). When omitted or `null`, the server generates an unambiguous household code (`8+` chars).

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

## Response / Ack Schema

### 1. Browser Session Introspection (`GET /api/v1/auth/session` — `200 OK`)
```json
{
  "principalType": "cohost_browser",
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
*(Note: `verifiedEmail` is never included; `avatarUrl` is `null` when no Home Bar-held avatar copy exists.)*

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
*(Sets `Set-Cookie: hb_guest_pass=gp1...; HttpOnly; Secure; SameSite=Lax; Path=/; Max-Age=86400` unless `preservedCoHostSession` is `true`. When an unlocked Bar Guest re-submits the valid House Code, `guestPassExpiresAt` resets to `now + 86400s` per `REV-002 [D4]`.)*

### 3. View / Rotate House Code (`GET` / `POST /api/v1/access/house-code` — `200 OK`)
```json
{
  "houseCode": "VESPER-42",
  "accessEpoch": 5,
  "rotatedAt": "2026-12-18T21:20:00Z"
}
```
*(When `POST /api/v1/access/house-code` is replayed via `Idempotency-Key`, `houseCode` is returned as `null` so plaintext codes are never persisted in `idempotency_keys`; callers fetch the current code via `GET /api/v1/access/house-code`.)*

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
Claim response (pending vs. claimed; on `claimed`, clears `hb_pair_poll` and sets `hb_display` cookie with `Max-Age=31536000`):
```json
{
  "status": "claimed",
  "displaySessionId": "0193c9e5-2222-7000-8000-000000000002",
  "label": "Living Room TV",
  "serverTime": "2026-12-18T21:21:05Z"
}
```

### 6. Approve Pairing (`POST /api/v1/promotion/pairings/approve` — `201 Created`) & List Displays (`GET /api/v1/promotion/displays` — `200 OK`)
Approve response:
```json
{
  "displaySessionId": "0193c9e5-2222-7000-8000-000000000002",
  "label": "Living Room TV",
  "status": "active",
  "createdAt": "2026-12-18T21:21:00Z",
  "lastCheckInAt": "2026-12-18T21:21:00Z"
}
```
List response (`ADR-004` collection envelope):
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

### 7. Revoke Display(s) (`DELETE /api/v1/promotion/displays/{id}` & `DELETE /api/v1/promotion/displays` — `200 OK`)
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
| `BAD_REQUEST` | `400` | Malformed JSON body or unparseable query parameter syntax. | No |
| `AUTH_REQUIRED` | `401` | No valid credential presented on a gated API route (including `GET /api/v1/openapi.json`). | No |
| `GUEST_PASS_EXPIRED` | `401` | `hb_guest_pass` exceeded its `24h` TTL (server clears cookie, leaves `hb_identity` untouched). | No |
| `GUEST_PASS_REVOKED` | `401` | `hb_guest_pass` `accessEpoch` no longer matches after a House Code rotation (clears cookie, leaves `hb_identity` untouched). | No |
| `COHOST_SESSION_EXPIRED` | `401` | `hb_identity` exceeded `14d` max lifetime, `7d` idle timeout, or was invalidated by `COHOST_SESSION_GENERATION` sign-out-all. | No |
| `GOOGLE_AUTH_REQUIRED` | `401` | Route requires Google-authenticated `hb_identity` in addition to Guest Access. | No |
| `DISPLAY_SESSION_INVALID` | `401` | Missing, malformed, or unknown `hb_display` on a Promotion endpoint (`REV-002 [D5]`: display MUST wipe cache). | No |
| `DISPLAY_SESSION_REVOKED` | `401` | `hb_display` was revoked individually or via revoke-all (`REV-002 [D5]`: display MUST wipe cache). | No |
| `DISPLAY_SESSION_EXPIRED` | `401` | `hb_display` exceeded `30 days` without a check-in (`REV-002 [D5]`: display MUST wipe cache). | No |
| `API_TOKEN_INVALID` | `401` | Missing, malformed, or unrecognized `Authorization: Bearer` token (counts toward per-IP invalid-token rate limit). | No |
| `API_TOKEN_EXPIRED` | `401` | `API Token` exceeded its bounded `expiresAt`. | No |
| `API_TOKEN_REVOKED` | `401` | `API Token` revoked individually, in-app revoke-all, CLI, or `API_TOKEN_GENERATION` kill switch. | No |
| `HOUSE_CODE_INVALID` | `401` | Non-revealing mismatch on `POST /api/v1/auth/house-code` (increments per-IP brute-force bucket). | No |
| `ENTRY_TOKEN_INVALID` | `401` | Malformed, expired, epoch-mismatched, or revoked-display Rolling QR Token or Invite Link (browser `/enter/*` routes render the locked House Code gate screen instead of JSON). | No |
| `PAIRING_CODE_INVALID` | `401` | Unknown, expired (`> 10m`), or already-used Pairing Code or invalid `hb_pair_poll` claim secret. | No |
| `FORBIDDEN_COHOST_REQUIRED` | `403` | Authenticated non-allowlisted Google user (or account removed from `COHOST_ALLOWLIST`) called a Co-Host route or `GET /api/v1/openapi.json`. | No |
| `FORBIDDEN_SCOPE` | `403` | Valid, active `DISPLAY_SESSION` called a non-Promotion endpoint (`REV-002 [D5]`: display MUST NOT wipe cache). | No |
| `PROMOTION_DISPLAY_REQUIRED` | `403` | `GUEST_PASS` or `COHOST_BROWSER` attempted to render Promotion Mode or mint a Rolling QR Token (`NFR-001`). | No |
| `API_TOKEN_INSUFFICIENT_SCOPE` | `403` | Valid `API Token` lacks required scope (e.g., `read` calling `POST /api/v1/access/invite-links`, or `read`/`write` calling `GET /api/v1/access/house-code` or `GET /api/v1/promotion/displays`). `details: { requiredScope, actualScope }`. | No |
| `API_TOKEN_ACTION_FORBIDDEN` | `403` | Any `API Token` (including `admin`) attempted a hard-blocked action: `/api/v1/tokens*`, Promotion Mode / Rolling QR minting, or Review authorship. `details: { reason }`. | No |
| `NOT_FOUND` | `404` | Target `displaySessionId`, `apiTokenId`, or `userId` does not exist (never returned before authentication). | No |
| `REFERENCE_CONFLICT` | `409` | Guest profile purge (`DELETE /api/v1/users/{userId}`) rejected because target is an active allowlisted Co-Host or still has Reviews or retained hides (`details: { isActiveCoHost, remainingReviews, retainedHides }`). | No |
| `IDEMPOTENCY_KEY_CONFLICT` | `409` | Reused `Idempotency-Key` with a different request payload on a supported `POST` route. | No |
| `CONFIRMATION_REQUIRED` | `409` | Destructive mutation omitted its required confirmation flag: `confirmEpochRotation: true` on `POST /api/v1/access/house-code` (**`REV-004 [D6]`**) or `confirm=true` on `DELETE /api/v1/users/{userId}`. `details: { requiredField, impact }`. | No |
| `VALIDATION_ERROR` | `422` | Domain/schema constraint violation, including Invite Link `ttlSeconds` outside `[3600, 604800]` (**`REV-004 [D4]`**), API Token `ttlSeconds` outside `[3600, 31536000]` (**`REV-004 [D1]`**), House Code `< 6` or `> 64` chars, invalid pagination bounds, or conflicting `ttlSeconds` + `expiresAt`. `details: { fields: [...] }`. | No |
| `RATE_LIMITED` | `429` | Rate-limit quota exceeded. Paired with `Retry-After` and `X-RateLimit-*` headers and `details: { retryAfterSeconds, bucket }`. | Yes |
| `INTERNAL_ERROR` | `500` | Unexpected server error (details logged internally with `requestId`). | Yes |
| `SERVICE_UNAVAILABLE` | `503` | Transient PostgreSQL, media storage, or Google OIDC unavailability (fails closed). | Yes |
| `GATEWAY_TIMEOUT` | `504` | Downstream timeout before completion. | Yes |

### Rate-Limit Buckets & Write-Throttling Policy (`REV-004 [D3]`, `ADR-004`)
| Bucket / Operation | Keying | Quota | Store |
| :--- | :--- | :--- | :--- |
| House Code unlock failures (`POST /api/v1/auth/house-code`) | Client IP | `<= 10` failed attempts / `15 min` | PostgreSQL `rate_limit_buckets` |
| Pairing Code approval failures (`POST /api/v1/promotion/pairings/approve`) | Caller ID **and** Client IP | `<= 10` failed attempts / `15 min` | PostgreSQL `rate_limit_buckets` |
| Pairing Code generation (`POST /api/v1/promotion/pairings`) | Client IP | `<= 10` requests / `15 min` | PostgreSQL `rate_limit_buckets` |
| Entry token redemption failures (`/enter/qr`, `/enter/invite`) | Client IP | `<= 30` failed attempts / `15 min` | PostgreSQL `rate_limit_buckets` |
| Invalid/malformed/revoked API Token attempts (`401`) | Client IP | `<= 20` failed attempts / `15 min` | PostgreSQL `rate_limit_buckets` |
| Authenticated API Client reads (`GET`/`HEAD`) | `apiTokenId` | `120` req / `min` (burst `30`) | In-process LRU (`<= 10,000` keys) |
| Authenticated API Client mutations (`POST`/`PUT`/`PATCH`/`DELETE`) | `apiTokenId` | `30` req / `min` (burst `10`) | In-process LRU (`<= 10,000` keys) |

- Every `2xx` programmatic API response includes `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset`; every `429` additionally emits `Retry-After` and `X-RateLimit-Remaining: 0`.
- `api_tokens.last_used_at` writes immediately on first use and thereafter `<= 1` write per `5 minutes` per token via a restart-safe conditional `WHERE` guard; `promotion_display_sessions.last_check_in_at` and `user_sessions.last_seen_at` throttle to `<= 1` write per `15 minutes` (`ADR-004`).

## Compatibility & Versioning
- **Path-Prefix Major Versioning:** All JSON endpoints live under `/api/v1/`. Adding optional request fields, new response fields, new non-breaking error `details` keys, or new endpoints is backward-compatible within `v1` (clients MUST ignore unknown JSON fields). Removing fields, narrowing allowed input ranges, or changing field types/semantics requires `/api/v2/`.
- **Signed Token Payload Versioning:** Compact signed tokens embed `"v": 1` and a type-version prefix (`gp1.`, `inv1.`, `qr1.`, `otx1.`), allowing clean key or format migration without cross-type token confusion.
- **OpenAPI Spec Freshness:** `GET /api/v1/openapi.json` is generated from or validated against the live Zod route schemas in CI so published schemas cannot drift from runtime validation (`ADR-001`, `ADR-004`).
