---
id: CTR-001
type: ctr
title: "Google OIDC Identity Integration"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [EXT-001]
  governed_by: [NFR-001, ADR-002, ADR-003]
---

# CTR-001: Google OIDC Identity Integration

## Overview
Defines the outbound OpenID Connect 1.0 / OAuth 2.0 integration contract between **Home Bar** (`CMP-001`, consumer) and **Google Identity Provider** (`EXT-001`, provider). This contract authenticates **Household Co-Hosts** (`ACT-001`) and unlocked **Bar Guests** (`ACT-002`) without storing per-user passwords, verifies identity claims needed for per-request Co-Host allowlist matching (`NFR-001`), enforces zero raw OAuth token persistence (`ADR-002`), and hands off the verified Google profile image URL to `CMP-005` (`CTR-007`) for SSRF-safe Home Bar-held avatar caching (`ADR-003`).

**Isolation Boundary:** Only interactive browser sign-in flows invoke `CTR-001`. Guest Pass catalog browsing, paired **Promotion Display Sessions**, and programmatic **API Client** (`ACT-003`) traffic never call `EXT-001` (`NFR-001`, `FLW-005`).

## Interface Definition
- **Protocol:** HTTPS (TLS 1.2+) OAuth 2.0 Authorization Code Flow with OpenID Connect 1.0 Discovery, PKCE (`S256`, RFC 7636), and JWKS RS256/ES256 ID Token verification.
- **Discovery Document:** `GET https://accounts.google.com/.well-known/openid-configuration` (cached in memory per HTTP `Cache-Control` `max-age`, bounded `<= 24h`).
- **Operations:**
  1. **Authorization Redirect (Browser via `CMP-001`):** `GET <authorization_endpoint>` (typically `https://accounts.google.com/o/oauth2/v2/auth`) with `response_type=code`, `scope=openid profile email`, `code_challenge` (`S256`), `state`, `nonce`, and environment-specific `redirect_uri`.
  2. **Authorization Code Exchange (Server-to-Server):** `POST <token_endpoint>` (typically `https://oauth2.googleapis.com/token`, `Content-Type: application/x-www-form-urlencoded`) exchanging `code` + PKCE `code_verifier` for an OIDC `id_token`.
  3. **Public Key Retrieval (Server-to-Server):** `GET <jwks_uri>` (typically `https://www.googleapis.com/oauth2/v3/certs`) to verify the `id_token` JWS signature.
  4. **Post-Verification Avatar Handoff (Internal to `CMP-005` / `CTR-007` — Single-Writer Boundary):** When `id_token.picture` is present, `CMP-001` invokes `CMP-005` `ingestGoogleAvatar(userId, pictureUrl)` **outside** any PostgreSQL transaction to execute the SSRF-safe allowlisted HTTP fetch (`^lh[3-6]\.googleusercontent\.com$`, `https` port `443`, `<= 2s` connect / `<= 5s` total / `<= 2 MB` cap), `128×128` stripped WebP encode, and R2 put (`ADR-003`), returning `{ avatarHash16 }`. `CMP-001` remains the **sole writer** of `user_profiles.avatar_hash16` and invokes `CMP-005` `enqueueMediaDeletions(tx, ...)` inside its short PostgreSQL commit transaction if a prior `avatarHash16` was superseded.
- **Auth:**
  - Confidential Web Application Client credentials (`GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` from deployment configuration, sent in `POST <token_endpoint>` body; never exposed to browsers).
  - Pre-redirect anti-CSRF/replay transaction state stored exclusively in the short-lived (`10-minute` TTL) `HttpOnly`, `Secure`, `SameSite=Lax`, `Path=/` signed cookie **`hb_oidc_tx`** (HMAC-SHA256 using the `oidc-tx` HKDF-SHA256 subkey from `APP_SIGNING_SECRET` per `ADR-002`).
  - OAuth consent screen runs in **Production** mode requesting only non-sensitive scopes (`openid profile email`), avoiding Testing mode's 100-user cap and 7-day expiry (`EXT-001`).

## Request / Event Schema

### 1. Pre-Redirect Transaction Cookie (`hb_oidc_tx`)
Signed compact payload (`otx1.<base64url(json)>.<base64url(mac)>`, `Max-Age=600`, cleared immediately on callback):

```json
{
  "v": 1,
  "state": "22-char-base64url-128bit-csprng",
  "nonce": "22-char-base64url-128bit-csprng",
  "codeVerifier": "43-char-base64url-256bit-pkce-verifier",
  "returnTo": "/cocktails/0193c9e0-7d4b-7b2a-9c4f-1a2b3c4d5e6f",
  "iat": 1797630000,
  "exp": 1797630600
}
```

- `returnTo` MUST be validated before cookie issuance as a strict same-origin relative path (starts with `/` and does not start with `//`, `/\`, or contain CR/LF); invalid values default to `/`.

### 2. Authorization Request Query Parameters (`GET <authorization_endpoint>`)
```json
{
  "client_id": "<GOOGLE_CLIENT_ID>",
  "redirect_uri": "https://<app-origin>/auth/google/callback",
  "response_type": "code",
  "scope": "openid profile email",
  "state": "<hb_oidc_tx.state>",
  "nonce": "<hb_oidc_tx.nonce>",
  "code_challenge": "BASE64URL(SHA256(codeVerifier))",
  "code_challenge_method": "S256",
  "prompt": "select_account"
}
```

### 3. Token Exchange Request (`POST <token_endpoint>`, `application/x-www-form-urlencoded`)
```json
{
  "grant_type": "authorization_code",
  "code": "<callback_query_code>",
  "redirect_uri": "https://<app-origin>/auth/google/callback",
  "client_id": "<GOOGLE_CLIENT_ID>",
  "client_secret": "<GOOGLE_CLIENT_SECRET>",
  "code_verifier": "<hb_oidc_tx.codeVerifier>"
}
```

- **Timeouts:** Connect timeout `<= 3s`, total request timeout `<= 8s` (`1` retry only on network/DNS/TLS reset before code consumption; never retry an `invalid_grant` response).

## Response / Ack Schema

### 1. Google Token Endpoint Response (`200 OK`, `application/json`)
```json
{
  "id_token": "<compact-jws-string>",
  "access_token": "<ephemeral-discarded-immediately>",
  "token_type": "Bearer",
  "expires_in": 3599,
  "scope": "openid https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/userinfo.profile"
}
```

- **Zero Raw OAuth Token Persistence (`NFR-001`, `ADR-002`):** `access_token`, any `refresh_token`, and the raw `id_token` string are discarded immediately in memory after claim verification. They are never written to PostgreSQL, cookies, logs, error payloads, or portable exports.

### 2. Verified ID Token Claims (`id_token` JWS Payload)
```json
{
  "iss": "https://accounts.google.com",
  "aud": "<GOOGLE_CLIENT_ID>",
  "sub": "110248495921238986420",
  "email": "cohost@example.com",
  "email_verified": true,
  "name": "Alex Rivera",
  "picture": "https://lh3.googleusercontent.com/a/example-avatar=s96-c",
  "iat": 1797630005,
  "exp": 1797633605,
  "nonce": "<hb_oidc_tx.nonce>"
}
```

### 3. Mandatory Server-Side Claim Validation & `DOM-001` Mapping
Every callback MUST verify all checks below before creating or updating a `UserProfile` (`DOM-001`) or issuing `hb_identity`:

| Check | Exact Rule | On Failure |
| :--- | :--- | :--- |
| Transaction cookie (`hb_oidc_tx`) | Present, valid HMAC-SHA256 (`oidc-tx` subkey), `now < exp`, constant-time `query.state === cookie.state`. Always clear `hb_oidc_tx` (`Max-Age=0`) on callback. | Abort sign-in; redirect to `returnTo` (or `/`) with non-blocking auth error notice (`FLW-002`). |
| JWS signature & `kid` | Verify against cached Google JWKS (`alg` ∈ `RS256`, `ES256`; reject `none` and symmetric `HS*`). On unknown `kid`, force one JWKS refresh (rate-limited to `<= 1` refresh per `60s`). | Abort sign-in; log correlation ID only. |
| Issuer (`iss`) | Must equal `"https://accounts.google.com"` or `"accounts.google.com"`. | Reject token; abort sign-in. |
| Audience (`aud`) | Must equal `GOOGLE_CLIENT_ID` (and if `azp` is present, `azp === GOOGLE_CLIENT_ID`). | Reject token; abort sign-in. |
| Timestamps (`exp`, `iat`) | `now < exp + 60s` and `iat <= now + 60s` (`60s` max clock-skew leeway). | Reject token; abort sign-in. |
| Nonce (`nonce`) | Constant-time match against `hb_oidc_tx.nonce`. | Reject token; abort sign-in. |
| Subject (`sub`) | Required non-empty string (`<= 255` chars). Key for `user_profiles.google_sub` upsert. | Reject token; abort sign-in. |
| Verified email (`email`, `email_verified`) | Persist `verified_email = lowercase(trim(email))` **only when `email_verified === true`** and `email` is a non-empty string; otherwise persist `verified_email = null` (so unverified emails can **never** match `COHOST_ALLOWLIST` per `NFR-001`). Never expose in HTML/JSON/exports. | Non-fatal for Bar Guests (`verified_email = null`, never Co-Host). |
| Display name (`name`) | Trim and bound to `1..120` chars. If absent/blank, fall back to `"Bar Guest"` (never fall back to `email`). | Safe fallback; sign-in succeeds. |
| Profile avatar (`picture`) | Optional HTTPS URL passed to `CMP-005` (`CTR-007`) `ingestGoogleAvatar(userId, pictureUrl)` **outside** any PostgreSQL transaction (`^lh[3-6]\.googleusercontent\.com$`, `<= 5s` fetch, `128×128` WebP encode + R2 put) returning `{ avatarHash16 }`. `CMP-001` alone writes `user_profiles.avatar_hash16` and calls `enqueueMediaDeletions(tx, ...)` inside its short DB commit if a prior hash changed. Never store or expose raw Google URL. | Non-fatal: retain existing Home Bar-held avatar copy if present, else `avatarHash16 = null` (initials badge per `EXT-001`, `ADR-003`). |

## Error & Failure Contract
| Code / Condition | Meaning | Retryable |
| :--- | :--- | :---: |
| Callback `error=access_denied` (user cancelled Google consent) | Guest or Co-Host cancelled sign-in at Google. Clear `hb_oidc_tx`, preserve any active `hb_guest_pass`, and redirect cleanly to `returnTo` (or `/`) with a non-blocking retry prompt (`FLW-002`). | Yes (user-initiated) |
| Missing, expired (`> 10m`), tampered, or `state`-mismatched `hb_oidc_tx` cookie | CSRF attempt, expired login tab, or cookies blocked by browser. Clear `hb_oidc_tx` and redirect to `returnTo` (or `/`) with a generic `"Sign-in expired, please try again"` notice; never issue `hb_identity`. | Yes (restart `/auth/google/start`) |
| Google token endpoint `400 invalid_grant` / `401 invalid_client` | Replayed/expired authorization code or misconfigured deployment client credentials. Abort sign-in, log sanitized error code (never log `code` or `client_secret`), and show non-destructive retry notice. | No for same `code` (restart flow); alert operator on `invalid_client` |
| Google `5xx`, network error, or `> 8s` timeout on discovery/token/JWKS | Transient `EXT-001` unavailability. Surface non-blocking `"Google sign-in is temporarily unavailable"` notice while leaving Guest Pass browsing, Promotion Mode displays, and API Client calls unaffected (`EXT-001`, `NFR-001`). | Yes (`1` automatic retry on JWKS/discovery; user retry on sign-in) |
| Invalid `id_token` signature, `iss`, `aud`, `exp`, or `nonce` | Untrusted or replayed identity token. Reject strictly, clear `hb_oidc_tx`, emit security warning log with `requestId`, and grant zero session. | No |
| `CMP-005` avatar fetch rejected (SSRF guard, non-allowlisted host, `> 2 MB`, timeout, corrupt image) | Profile avatar could not be copied safely from Google CDN (`ADR-003`). Complete sign-in normally, preserve prior `avatarHash16` if any, or leave `null` for initials fallback. | Next sign-in retries automatically |
| Non-allowlisted user signs in from the locked House Code gate screen | Valid Google identity established (`hb_identity` issued), but `verified_email` is not in `COHOST_ALLOWLIST` and caller holds no `hb_guest_pass`. Redirect to locked gate screen with zero Cocktail/photo/Review access (`NFR-001`, `FLW-002`). | No (must unlock a Guest Pass) |

## Compatibility & Versioning
- **Upstream Protocol Stability:** Tracks Google OpenID Connect 1.0 Discovery (`/.well-known/openid-configuration`) dynamically rather than hardcoding signing keys or rotating endpoints, absorbing routine Google JWKS key rotations automatically without code changes.
- **Internal Transaction Cookie Versioning:** `hb_oidc_tx` embeds `"v": 1` in its signed payload so future format revisions can reject or migrate prior transaction cookies cleanly within their 10-minute lifetime.
- **Scope Stability:** Scopes remain locked to `openid profile email`. Requesting any additional Google scope requires a governance update to `EXT-001` and `NFR-001`.
- **Avatar Host Allowlist Maintenance:** Google avatar CDN host matching (`^lh[3-6]\.googleusercontent\.com$` per `ADR-003`) is centralized in `CMP-005` configuration so Google CDN hostname additions can be rolled out via configuration without changing `CTR-001`'s OIDC protocol.
