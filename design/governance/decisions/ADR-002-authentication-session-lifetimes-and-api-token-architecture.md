---
id: ADR-002
type: adr
title: "Authentication, Session Lifetimes, and API Token Architecture"
altitude: logical
status: accepted
owner: "@zalmb8"
updated: 2026-12-24
links:
  informed_by: [RFC-001, RFC-002]
  # answers: [QST-001]
  # blocked_by: [QST-002, SPK-001]
  # supersedes: ADR-000
---

# ADR-002: Authentication, Session Lifetimes, and API Token Architecture

## Context

Home Bar is a private, single-household web application (`SYS-001`) that must enforce strict guest privacy and least-privilege access across **four distinct credential classes** while running comfortably inside a `$0–$15/month` personal-tier hosting budget (`NFR-004`) with zero Redis clusters, external session brokers, or manual server patching:

1. **Household Co-Host Session** (and Bar Guest Google identity session) via Google OpenID Connect (`EXT-001`).
2. **Guest Pass** (24-hour browser session unlocked via **Rolling QR Token**, **Invite Link**, or **House Code**).
3. **Promotion Display Session** (persistent, strictly read-only paired TV/tablet session that is the sole credential permitted to render Promotion Mode and mint Rolling QR Tokens).
4. **API Token** (labeled, explicitly scoped `read`/`write`/`admin` programmatic credential for household **API Clients** per `RFC-001` and `FLW-005`).

Upstream foundations (`NFR-001`, `NFR-003`, `NFR-004`) and resolved context reviews (`REV-002`, `REV-004`) explicitly deferred concrete security lifetimes, cryptographic formats, revocation kill switches, and audit boundaries to this ADR—specifically:

- `NFR-001` & `REV-002 [G1]`: Bounded Co-Host session lifetime, Google OIDC state/nonce handling, per-request allowlist re-check on verified email only, and deployment-level "sign out all Co-Hosts" emergency revocation.
- `NFR-001` & `REV-002 [B2]`: `HttpOnly` signed Guest Pass cookie bound to `access_epoch`, separation from Bar Guest Google identity cookies, token-stripping redirect, Invite Link and Rolling QR Token signing (bound to both `access_epoch` and minting `display_session_id`), House Code storage, and brute-force rate limiting.
- `NFR-001` & `NFR-003`: Short-lived single-use Pairing Code exchange, Promotion Display Session strict read-only isolation, 30-day idle check-in expiry, and immediate revocation invalidating all minted Rolling QR Tokens.
- `RFC-001` & `REV-004 [D1]`, `[D2]`, `[D5]`: API Token maximum lifetime cap/default TTL/custom bounds/idle expiry, HTTP authentication scheme, recognizable token prefix/format, non-reversible server-side hashing, whether a one-time CLI bootstrap minting helper is provided, deployment-level "revoke all API tokens" kill switch, creator audit attribution (including after allowlist removal), and server-side enforcement of scopes and the three hard bans.

## Decision Drivers

- **Zero Extra Stateful Infrastructure (`NFR-004`):** Everything must operate cleanly on a single full-stack web monolith + relational database (PostgreSQL or SQLite) and managed environment variables—no Redis, no dedicated identity broker, and `$0` incremental auth infrastructure cost.
- **Immediate, Surgically Scoped Revocation (`NFR-001`):** House Code rotation must invalidate `100%` of Guest Passes, Invite Links, and Rolling QR Tokens immediately without disrupting Co-Hosts, paired TVs, or API Clients; display revocation must kill that display's Rolling QR Tokens immediately; emergency Co-Host sign-out and API Token revoke-all kill switches must work with zero manual server patching even when no Co-Host can reach the browser UI.
- **Strict Principal Isolation (`NFR-001`, `REV-002 [B2]`, `RFC-001`):** No credential may silently escalate into another role. Guest Passes cannot render Promotion Mode; Co-Host sessions cannot mint live Rolling QR Tokens; `admin` API Tokens cannot manage API Tokens, render Promotion Mode, or author Reviews; non-allowlisted Google users stay locked behind Guest Access until they hold a Guest Pass.
- **Zero PII / Secret Leakage (`NFR-001`, `NFR-004`):** Guest emails and raw OAuth tokens never appear in cookies, HTML, API payloads, or portable exports; ephemeral credentials and hashes are excluded from backups by schema design.
- **Household Usability (`NFR-002`, `NFR-003`):** Party guests auto-unlock in one scan with zero account creation; Co-Hosts can view the active House Code to read aloud at the bar; household automations are not broken by routine House Code rotations or surprise idle expiry.

## Options Considered

### Session & Token Architecture (Stateless vs. Hybrid DB-Backed)

1. **Option A — Purely Stateless JWTs for All Four Credential Classes:**
   - *Pros:* Zero database reads for token verification.
   - *Cons:* Cannot support immediate individual revocation of Promotion Display Sessions or API Tokens, cannot track `last_check_in_at` or `last_used_at`, cannot immediately invalidate a single revoked display's Rolling QR Tokens without rotating global signing keys (which would break unrelated credentials), and risks leaking metadata inside client-readable JWT payloads. Rejected.
2. **Option B — Redis Session Store + Opaque Tokens:**
   - *Pros:* Fast in-memory revocation and built-in TTL expiry + rate-limit counters.
   - *Cons:* Adds a paid or operationally noisy second stateful service, violating `NFR-004`'s minimal-maintenance `$0–$15/month` personal hosting goal for `< 50` concurrent guests. Rejected.
3. **Option C — Hybrid Relational-DB Opaque Credentials + Stateless Signed Guest/Entry Tokens (Chosen):**
   - *Pros:* Uses DB-backed opaque tokens where individual revocation, idle tracking, or audit metadata is required (`user_sessions`, `promotion_display_sessions`, `api_tokens`), while keeping high-churn guest browsing (`hb_guest_pass`) and shareable entry URLs (`Invite Link`, `Rolling QR Token`) as compact HMAC-SHA256 signed tokens validated against the relational DB's `access_epoch` (and `display_session_id` for Rolling QR). Zero extra infrastructure, `< 1 ms` indexed lookups at household scale, and immediate (`0` requests accepted) revocation across all classes.
   - *Cons:* Requires small relational auth tables and periodic pruning of expired rows (trivial at household volume).

### API Token Lifetime Cap, Idle Expiry & CLI Bootstrap (`REV-004 [D1]`, `[D2]`)

1. **Option A — Tight Cap (90d max) + 30d Idle Expiry + CLI Bootstrap Minting Helper:**
   - *Pros:* Shorter default exposure window; allows headless initial token creation before signing into a browser.
   - *Cons:* Breaks infrequent seasonal/party household scripts via surprise idle expiry; CLI minting creates an exception to `NFR-001`'s Co-Host browser-only management rule and leaves orphan tokens with no creating Co-Host identity. Rejected.
2. **Option B — 365-Day Hard Cap, 90-Day Default, No Idle Expiry, Browser-Only Minting (Chosen):**
   - *Pros:* Bounded maximum lifetime (never unlimited), practical for home automation and personal AI agents, custom shorter expiries down to `1 hour` for one-off scripts, strict adherence to `NFR-001` browser-only token creation with full Co-Host creator attribution (`REV-004 [D5]`), and negligible setup friction (signing into Google once takes seconds).
   - *Cons:* Long-lived (`365d`) tokens rely on Co-Host vigilance via `last_used_at` visibility in `FLW-004` and immediate revocation if a client host is compromised.

### Emergency Kill Switches (`NFR-001`, `REV-002 [G1]`, `REV-004 [D5]`)

1. **Option A — Rotate Global `APP_SIGNING_SECRET`:**
   - *Pros:* Single environment variable.
   - *Cons:* Blunt instrument—rotating it simultaneously breaks Guest Passes, Invite Links, Rolling QR Tokens, and encrypted House Code viewing even when only Co-Host sessions or API Tokens need revocation. Rejected as primary kill switch (retained only for master-key compromise).
2. **Option B — Dedicated Deployment-Config Generation Strings + Optional DB CLI Helpers (Chosen):**
   - *Pros:* Separate `COHOST_SESSION_GENERATION` and `API_TOKEN_GENERATION` environment variables allow surgical, zero-SSH, zero-patch emergency revocation from the hosting platform dashboard (changing either value to any new string guarantees `100%` immediate invalidation on restart without numeric counter drift). Bundled single-command CLI helpers provide an instant zero-restart alternative when operator DB exec is available.
   - *Cons:* Changing an environment variable triggers a brief managed app restart (acceptable for an emergency security event at personal-hosting scale).

## Decision

Home Bar adopts **Option C (Hybrid Relational-DB + Stateless Signed Guest/Entry Tokens)** with **purpose-separated HKDF-SHA256 subkeys**, **dedicated deployment-config generation kill switches**, and **centralized default-deny server-side authorization**.

### 1. Master Key Derivation & Deployment Configuration

All cryptographic keys derive from a single high-entropy deployment secret—keeping personal-tier secret management minimal (`NFR-004`) while maintaining strict domain separation:

| Deployment Config Variable | Type / Format | Purpose |
| :--- | :--- | :--- |
| `APP_SIGNING_SECRET` | `>= 256-bit` random secret (hex/base64) | Input keying material for **HKDF-SHA256** domain-separated subkeys: `oidc-tx`, `guest-pass`, `invite-link`, `rolling-qr`, `house-code-aead`, and `pairing-handoff`. |
| `COHOST_ALLOWLIST` | Comma-separated emails (trimmed, lowercased at boot) | Authoritative Co-Host allowlist (`NFR-001`). Read-only at runtime; zero in-app or API mutation endpoints exist. |
| `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` | OAuth 2.0 Web Client credentials (`EXT-001`) | Standard OIDC Authorization Code exchange; separate redirect URIs per environment (local dev vs. production). |
| `COHOST_SESSION_GENERATION` | Non-empty opaque string (default `"1"`) | Deployment-level kill switch for emergency Co-Host sign-out (`NFR-001`, `REV-002 [G1]`). |
| `API_TOKEN_GENERATION` | Non-empty opaque string (default `"1"`) | Deployment-level kill switch to revoke all API Tokens (`NFR-001`, `REV-004 [D5]`). |

**Transport, Cookie, and Privacy Baseline:**

- All deployed traffic runs over HTTPS/TLS (`Strict-Transport-Security`, `Secure` cookies; local `localhost` HTTP exception is strictly disabled when `APP_ENV=production`).
- Every HTTP route emits `X-Robots-Tag: noindex, nofollow`, paired with a disallow-all `robots.txt` (`NFR-001`).
- Cookie-authenticated state-changing requests (`POST`, `PUT`, `PATCH`, `DELETE`) enforce `SameSite=Lax` plus server-side `Origin` (or `Referer`) exact-origin verification against the configured app origin to block cross-site request forgery without stateful CSRF stores. Requests authenticated via `Authorization: Bearer` are exempt from cookie CSRF checks and never fall back to cookies.

### 2. Credential Class 1: Google OIDC, Co-Host Sessions & Emergency Sign-Out (`NFR-001`, `REV-002 [G1]`)

1. **OIDC Authorization Code Flow (`EXT-001`):**
   - Requests only the non-sensitive scopes `openid profile email` (Production OAuth consent screen, no Google app verification required).
   - Before redirecting to Google, the server generates CSPRNG `state` (`128+` bits), `nonce` (`128+` bits), and PKCE `code_verifier` (`S256`, RFC 7636), storing `{state, nonce, code_verifier, return_to}` inside a short-lived (`10-minute`), `HttpOnly`, `Secure`, `SameSite=Lax`, HMAC-SHA256-signed cookie (`hb_oidc_tx`, signed with the `oidc-tx` subkey).
   - `return_to` is validated strictly as a same-origin relative path (must begin with `/` and not `//`).
   - On callback, the server verifies `state` in constant time, clears `hb_oidc_tx`, exchanges the code + `code_verifier` at Google's token endpoint, validates the ID token signature (Google JWKS), `iss`, `aud`, `exp`, and `nonce`, and immediately discards Google's access, refresh, and ID tokens (zero raw OAuth tokens are ever persisted).
   - Home Bar upserts the `user_profiles` row keyed by Google `sub`: updates `display_name`, refreshes its Home Bar-held copy of the Google profile avatar (handed off to `ADR-003` for storage/sizing/fallback), and stores `verified_email = lowercase(email)` **only when `email_verified === true`** (otherwise `NULL`).
2. **Server-Side Identity Session (`hb_identity` Cookie):**
   - Both Household Co-Hosts and Google-signed-in Bar Guests receive an `hb_identity` cookie (`HttpOnly`, `Secure`, `SameSite=Lax`, `Path=/`) containing a 256-bit CSPRNG opaque token, stored server-side as `SHA-256(token)` in `user_sessions` (`id`, `user_profile_id`, `token_hash`, `deployment_gen`, `created_at`, `expires_at`, `last_seen_at`, `revoked_at`).
   - **Bounded Maximum Lifetime & Idle Rule:**
     - **Absolute maximum lifetime:** **`14 days`** (`expires_at = created_at + 14 days`, hard non-extendable cap—never unlimited).
     - **Sliding idle timeout:** **`7 days`** (sessions with `now - last_seen_at > 7 days` are rejected and cleared; `last_seen_at` writes are throttled to at most once every `15 minutes` to avoid unnecessary DB writes).
   - **Per-Request Co-Host Allowlist Re-Check:**
     - Role is **never** cached in the cookie or `user_sessions` row. On every request presenting a valid `hb_identity`, the server joins `user_profiles` and checks `verified_email IS NOT NULL AND verified_email IN COHOST_ALLOWLIST`.
     - Removing an account from `COHOST_ALLOWLIST` in deployment config immediately terminates Co-Host privileges on the first request after reload (`0` Co-Host requests accepted). If that user still holds a valid `hb_guest_pass`, they remain a Bar Guest; without one, they are locked behind Guest Access (`FLW-004`).
     - A non-allowlisted user who signs in with Google from the locked House Code gate screen receives `hb_identity` but **no** `hb_guest_pass` and stays `100%` blocked from catalog, photo, and Review endpoints until unlocking a Guest Pass (`FLW-002`).
     - An allowlisted Co-Host holding a valid `hb_identity` automatically bypasses the Guest Access gate across catalog, photo, and Review routes.
3. **Deployment-Level "Sign Out All Co-Hosts" Kill Switch:**
   - Every `user_sessions` row captures `deployment_gen = env.COHOST_SESSION_GENERATION` at creation.
   - Every request validating `hb_identity` requires `revoked_at IS NULL`, `expires_at > now`, `now - last_seen_at <= 7 days`, AND **`deployment_gen == env.COHOST_SESSION_GENERATION`**.
   - **Primary action (zero SSH / zero manual server patching):** Change `COHOST_SESSION_GENERATION` in deployment config to any new string (e.g., `"1"` → `"2"`) and redeploy/restart. Immediately invalidates `100%` of Co-Host (and Google identity) sessions—even if the lost device's user was simultaneously removed from `COHOST_ALLOWLIST`—forcing fresh Google sign-in while leaving Guest Passes, Promotion Display Sessions, and API Tokens unaffected.
   - **Secondary action (zero-restart CLI):** Run `homebar auth signout-all-cohosts`, atomically setting `revoked_at = NOW()` on all active `user_sessions` rows.

### 3. Credential Class 2: Guest Access Gate, Access Epoch, Guest Pass, Invite Links & Rolling QR Tokens (`NFR-001`, `REV-002 [B2]`)

1. **House Code Storage, Access Epoch & Brute-Force Protection (`guest_access_policy` singleton row):**
   - A singleton relational row (`id = 1`) stores:
     - `access_epoch` (`BIGINT`, starts at `1`, monotonically incremented on every House Code rotation).
     - `house_code_hash`: salted **Argon2id** hash (`m=19456 KiB, t=2, p=1`; or `scrypt` if `ADR-001`'s chosen runtime omits native Argon2 bindings) over the canonicalized House Code (`trim`, Unicode NFC, uppercased UTF-8; minimum length `12` characters for a custom code when it is set, per `RFC-002`).
     - `house_code_ciphertext` + `house_code_nonce`: **AES-256-GCM** encryption of the canonical House Code using the `house-code-aead` HKDF subkey—enabling authorized Co-Hosts (`FLW-004`) and `admin` API Clients (`FLW-005`) to **view** the active House Code without ever storing plaintext in the database.
     - `rotated_at` and non-sensitive rotation audit metadata.
   - **Gate Verification & Rate Limiting:** Public House Code entry normalizes input and verifies against `house_code_hash` in constant time (never decrypting `house_code_ciphertext` on the public path). Failed attempts are tracked per client IP in a lightweight relational `rate_limit_buckets` table (surviving restarts with zero Redis) and capped at **`<= 10` failed attempts per `15 minutes` per IP**, returning `429 Too Many Requests` (`Retry-After` header) once exceeded and a non-revealing error message on mismatch (`NFR-001`, `FLW-002`).
   - **Atomic Rotation:** Rotating the House Code atomically updates `house_code_hash`, `house_code_ciphertext`, `house_code_nonce`, `rotated_at`, and increments `access_epoch = access_epoch + 1` in a single DB transaction. Because `access_epoch` is read directly from the 1-row indexed table (no stale in-memory TTL cache), revocation latency is **immediate (`0` previously issued Guest Passes, Invite Links, or Rolling QR Tokens accepted)**.
2. **24-Hour Signed Guest Pass Cookie (`hb_guest_pass`):**
   - Separate from `hb_identity` so Guest Pass expiry or House Code rotation blocks `100%` of catalog reads, Cocktail Photos, and Review writes immediately while leaving a Bar Guest's underlying `hb_identity` session intact (`NFR-001`, `FLW-002`).
   - Format: Compact HMAC-SHA256 signed token (`gp1.<base64url(json)>.<base64url(mac)>`, signed with the `guest-pass` subkey).
   - Payload: `{ "v": 1, "ep": <access_epoch>, "iat": <unix_s>, "exp": <iat + 86400>, "src": "qr"|"invite"|"code" }` (zero PII).
   - Cookie flags: `HttpOnly`, `Secure`, `SameSite=Lax`, `Path=/`, `Max-Age=86400`.
   - Verification checks constant-time MAC, `now < exp`, `exp - iat <= 86400`, and `ep == current_access_epoch`. Failure clears `hb_guest_pass` (`Max-Age=0`), leaves `hb_identity` untouched, and redirects HTML routes to the House Code entry screen (`401 Unauthorized` on API/media routes).
   - Re-redeeming a valid entry token or House Code while holding an active Guest Pass issues a fresh 24-hour Guest Pass (`exp = now + 86400`; baseline for `REV-002 [D4]` in `CTR-002`/`DOM-002`).
3. **Expiring Invite Links (`24h` default, `7d` max):**
   - Stateless compact HMAC-SHA256 signed token (`inv1.<base64url(json)>.<base64url(mac)>`, signed with the `invite-link` subkey).
   - Payload: `{ "v": 1, "ep": <access_epoch>, "iat": <unix_s>, "exp": <iat + ttl_s> }`, where default `ttl_s = 86400` (`24 hours`), minimum `3600` (`1 hour`), and hard cryptographic ceiling `604800` (`7 days`). (Input validation behavior—reject vs. clamp above `7 days`—is specified in `ADR-004` per `REV-004 [D4]`.)
   - Verification checks constant-time MAC, `now < exp`, `exp - iat <= 604800`, and `ep == current_access_epoch`. Individual Invite Links cannot be revoked; rotating the House Code immediately invalidates all of them.
4. **Rolling QR Tokens (`45m` TTL, Bound to Epoch + Minting Display Session):**
   - Stateless compact HMAC-SHA256 signed token (`qr1.<base64url(json)>.<base64url(mac)>`, signed with the `rolling-qr` subkey).
   - **Concrete TTL:** **`45 minutes` (`2700 seconds`)**—centered in `NFR-001`/`NFR-003`'s `30–60 minute` band so QR codes remain scannable across transient Wi-Fi drops while expiring promptly after guests leave; verification enforces `exp - iat <= 3600`.
   - Payload: `{ "v": 1, "ep": <access_epoch>, "dsid": "<display_session_id>", "iat": <unix_s>, "exp": <iat + 2700>, "cid": "<cocktail_id_or_null>" }`.
   - **Minting Isolation:** Only a valid, non-revoked, non-idle-expired **Promotion Display Session** (`hb_display`) may mint Rolling QR Tokens (`NFR-001`, `REV-002 [B2]`).
   - **Redemption Verification:** Checks constant-time MAC, `now < exp`, `exp - iat <= 3600`, `ep == current_access_epoch`, **AND** queries `promotion_display_sessions` by `dsid` to confirm `revoked_at IS NULL` and `now - last_check_in_at <= 30 days`. Revoking a display (or rotating the House Code) immediately rejects `100%` of its outstanding Rolling QR Tokens.
5. **Token-Stripping Redirect Flow (`NFR-001`, `FLW-002`):**
   - Entry redemption routes emit `Cache-Control: no-store` and `Referrer-Policy: no-referrer`.
   - On valid Rolling QR Token or Invite Link:
     - If the caller already holds an allowlisted Co-Host `hb_identity` session: preserve the Co-Host session (do **not** issue or downgrade to `hb_guest_pass`) and respond with `303 See Other` to the clean target path (`/cocktails/<cid>` or `/`).
     - Otherwise: set `hb_guest_pass` and respond with `303 See Other` to `/cocktails/<cid>` (when `cid` is present and exists) or `/` (with a non-blocking notice if `cid` was deleted, per `FLW-002`), stripping the entry token from the browser URL bar before any content renders.
   - On invalid, expired, or revoked token: set no cookie and render the minimal House Code entry screen with zero Cocktail data.

### 4. Credential Class 3: Promotion Display Pairing & Session Architecture (`NFR-001`, `NFR-003`)

1. **Short-Lived, Single-Use Pairing Code Flow (`display_pairing_codes` table):**
   - An unpaired TV/tablet opens Promotion Mode and receives zero Cocktail data. It requests a pairing challenge from the server, which generates:
     - An **8-character unambiguous uppercase Pairing Code** (32-character alphabet excluding `0`, `O`, `1`, `I`, `L`, formatted `XXXX-XXXX` → `40 bits` of entropy), rendered both as text and as a scannable pairing QR linking to the Co-Host approval page.
     - A separate **256-bit CSPRNG `poll_secret`** bound to that display browser (via an `HttpOnly`, `Secure`, `SameSite=Lax` temporary cookie `hb_pair_poll` with `Max-Age=600`), preventing an uninvolved third party from claiming the approved session.
   - The server stores `code_hash` (`SHA-256` of normalized code), `poll_secret_hash` (`SHA-256`), `status` (`pending | approved | claimed | expired`), and `expires_at = created_at + 10 minutes` (`<= 10m` per `NFR-001`).
   - **Approval & Rate Limiting (`FLW-004` / `FLW-005`):** An allowlisted Co-Host (`hb_identity`) or `admin`-scoped API Client approves the Pairing Code (with optional device `label`). Invalid code submissions are rate-limited to **`<= 10` failed attempts per `15 minutes` per IP / principal** (`rate_limit_buckets`). Approval executes atomically (`WHERE code_hash = ? AND status = 'pending' AND expires_at > NOW()`), creating a `promotion_display_sessions` row (storing `SHA-256(display_token)`, `label`, `created_at`, `last_check_in_at = created_at`, `revoked_at = NULL`, and pairing actor metadata) and sealing the one-time `display_token` in `handoff_ciphertext` (AES-256-GCM with the `pairing-handoff` subkey).
   - **Single-Use Claim:** When the waiting display polls with its matching `poll_secret`, the server atomically transitions the pairing row to `claimed`, wipes `handoff_ciphertext`, clears `hb_pair_poll`, and sets the persistent **`hb_display`** cookie (`HttpOnly`, `Secure`, `SameSite=Lax`, `Path=/`, `Max-Age=31536000`).
2. **Promotion Display Session Isolation, Idle Expiry & Revocation:**
   - **Strict Read-Only Route Allowlist:** `hb_display` is authorized **solely** on the Promotion Mode view, the Promotion Deck check-in endpoint (which updates `last_check_in_at` and mints 45-minute Rolling QR Tokens), and gated Hero Photo / reviewer-avatar media routes. Any other endpoint (Catalog Viewer, Reviews, Co-Host admin, Invite Links, API Tokens) returns **`403 Forbidden`** with a scope-violation error code (distinguished from `401 Unauthorized` revoked/expired session errors so a client bug never wipes a healthy display—resolving the auth boundary of `REV-002 [D5]`, with exact error codes defined in `ADR-004`).
   - **Exclusive Promotion Mode Access:** Promotion Mode routes never accept `hb_guest_pass`, `hb_identity`, or `Authorization: Bearer` tokens (`NFR-001`). A Co-Host browser without `hb_display` sees only the unpaired pairing screen; API Token requests receive `403 Forbidden`.
   - **30-Day Idle Check-In Expiry:** Every check-in (`<= 60s` cadence per `NFR-003`) verifies `revoked_at IS NULL` AND `now - last_check_in_at <= 30 days`, then updates `last_check_in_at` (write-throttled to at most once every `15 minutes` per `ADR-004` to avoid DB write amplification, while revocation/expiry checks stay immediate). Once `30 days` elapse without a successful check-in, the session is expired (`401 Unauthorized`, clears `hb_display`, and invalidates any Rolling QR Tokens minted by it).
   - **Immediate Revocation:** Individual revocation or revoke-all (via Co-Host in `FLW-004` or `admin` API Token in `FLW-005`) sets `revoked_at = NOW()` idempotently. Both subsequent display check-ins (`401`, triggering immediate cached-slide wipe per `NFR-003`) and outstanding Rolling QR Token redemptions fail immediately (`0` requests accepted).

### 5. Credential Class 4: Programmatic API Token Architecture (`RFC-001`, `REV-004 [D1]`, `[D2]`, `[D5]`)

1. **Lifetime Cap, Default TTL, Custom Bounds & Idle Policy (`REV-004 [D1]`):**
   - **Absolute maximum lifetime cap:** **`365 days`** (`31,536,000 seconds`) across all scopes (`read`, `write`, `admin`)—never unlimited (`NFR-001`).
   - **Default TTL:** **`90 days`** when creating a token in `FLW-004`.
   - **Custom shorter expiry bounds:** Allowed from **`1 hour` minimum** up to **`365 days` maximum** (e.g., UI presets `7d`, `30d`, `90d`, `180d`, `365d`, plus custom date/duration within `[1h, 365d]`; requests outside this range are rejected with `400`/`422`).
   - **Idle expiry:** **None.** Tokens remain valid until their bounded `expires_at` or explicit revocation so infrequent household scripts do not break silently; `last_used_at` is tracked and displayed in `FLW-004` for Co-Host housekeeping (`last_used_at` write-throttling window is specified in `ADR-004` per `REV-004 [D3]`).
2. **HTTP Auth Scheme, Recognizable Token Format & Non-Reversible Hashing (`REV-004 [D2]`):**
   - **HTTP Scheme:** **`Authorization: Bearer <token>`** over HTTPS/TLS exclusively. Query-parameter and cookie-based API Token submission are rejected.
   - **No Credential Mixing:** Presence of an `Authorization: Bearer` header binds the request exclusively to `ACT-003` (`API Client`) evaluation; the server never falls back to browser cookies (`hb_identity`, `hb_guest_pass`, `hb_display`) on failure or for higher privileges.
   - **Token Format:** `hb_tok_<8-char-base62-prefix>_<43-char-base64url-secret>` (`59` ASCII characters total):
     - `hb_tok_`: recognizable static prefix for secret scanners and log redaction.
     - `<8-char-base62-prefix>`: random public identifier stored in `api_tokens.token_prefix` and displayed masked in `FLW-004` (`hb_tok_a1b2c3d4…`) so Co-Hosts can distinguish active tokens without exposing the secret.
     - `<43-char-base64url-secret>`: **256 bits (`32 bytes`)** of CSPRNG entropy encoded as unpadded URL-safe Base64.
   - **Non-Reversible Server-Side Hashing:** The server computes **`SHA-256(raw_token)`** (32-byte digest) and stores only `token_hash` (unique index) alongside `token_prefix`, `label`, `scope`, `deployment_gen`, `created_by_user_id`, `created_by_display_name`, `created_at`, `expires_at`, `last_used_at`, and `revoked_at`. Because the secret carries 256 bits of cryptographic entropy, `SHA-256` provides `O(1)` verification with constant-time digest comparison and zero risk of offline cracking, while keeping API Token verification decoupled from `APP_SIGNING_SECRET`. The raw token is returned **once** upon creation and never logged or stored.
   - **Gated Media Delivery for API Clients:** `API Clients` (`read`+ scope) fetch gated Cocktail Photos directly from Home Bar's authenticated media endpoints using `Authorization: Bearer <token>`, receiving `Cache-Control: private` responses (`NFR-002`; storage/streaming details live in `ADR-003`).
   - **No One-Time CLI Bootstrap Minting Helper (`REV-004 [D2]`):** Home Bar intentionally provides **no** headless CLI command to mint an initial API Token. API Token creation remains restricted exclusively to Google-authenticated Household Co-Host browser sessions (`NFR-001`, `FLW-004`), guaranteeing every token has an audited creating Co-Host identity and zero bypasses around Google OIDC + allowlist verification.
3. **Deployment-Level "Revoke All API Tokens" Kill Switch & Creator Attribution (`REV-004 [D5]`):**
   - **Kill Switch Verification:** Every `api_tokens` row records `deployment_gen = env.API_TOKEN_GENERATION` at creation. Every programmatic request requires `revoked_at IS NULL`, `expires_at > now`, AND **`deployment_gen == env.API_TOKEN_GENERATION`**.
   - **Immediate Revocation Paths (`0` requests accepted afterward):**
     1. *In-app individual revoke (`FLW-004`):* Sets `revoked_at = NOW()` on the target row.
     2. *In-app revoke-all (`FLW-004`):* Atomically sets `revoked_at = NOW()` on all unrevoked `api_tokens` rows.
     3. *Deployment-level kill switch — Primary (zero SSH, zero manual server patching per `NFR-004`):* Change `API_TOKEN_GENERATION` in deployment environment config to any new non-empty string (e.g., `"1"` → `"2"`) and trigger managed redeploy/restart. Immediately invalidates `100%` of API Tokens minted under any prior generation even if no Co-Host can access the browser UI; on startup, mismatched rows are marked revoked (`revoked_at = NOW()`, reason `"deployment_kill_switch"`) so `FLW-004` displays zero active tokens.
     4. *Deployment-level kill switch — Secondary (zero-restart CLI):* Run `homebar auth revoke-all-api-tokens`, atomically setting `revoked_at = NOW()` on all active `api_tokens` rows.
   - **Creating Co-Host Audit Visibility (`REV-004 [D5]`):** Every `api_tokens` row persists `created_by_user_id` (FK to `user_profiles.id`, `ON DELETE SET NULL`) and a `created_by_display_name` snapshot (never email). The `FLW-004` management table displays each token's label, masked prefix, scope, creator's display name, expiry, and `last_used_at`. If the creating Co-Host is later removed from `COHOST_ALLOWLIST`, their tokens **remain active** until revoked by a remaining Co-Host or expired (`NFR-001`, `FLW-004`), and `FLW-004` dynamically annotates those rows with a non-sensitive `"Former Co-Host"` badge (computed server-side from `COHOST_ALLOWLIST` without exposing any email) so remaining Co-Hosts can audit and revoke them promptly.
4. **Centralized Scope Enforcement & The Three Hard Bans (`NFR-001`, `RFC-001`, `FLW-005`):**
   - Every HTTP route declares an explicit server-side authorization policy evaluated by a centralized auth middleware (default-deny: undeclared routes return `403 Forbidden`):
     - Missing, malformed, unknown, expired, or revoked API Token → **`401 Unauthorized`**.
     - Valid API Token with insufficient scope (`read` < `write` < `admin`)—including `read`/`write` tokens requesting `admin`-only operational reads (hidden Reviews, paired Promotion Display Sessions, or active House Code)—→ **`403 Forbidden`**.
     - **Hard Ban 1 — No API Token Management:** Token create, list, and revoke routes accept **only** `COHOST_BROWSER` (`403 Forbidden` for any API Token, including `admin`).
     - **Hard Ban 2 — No Promotion Mode / Rolling QR Minting:** Promotion Mode and Rolling QR endpoints accept **only** `DISPLAY_SESSION` (`403 Forbidden` for any API Token, Co-Host session, or Guest Pass).
     - **Hard Ban 3 — No Review Authorship:** Review submit, edit, and author self-delete routes accept **only** Google-authenticated browser sessions (`COHOST_BROWSER`, or `GUEST_PASS` + `BAR_GUEST_AUTH`); any API Token receives `403 Forbidden` (while `admin` API Tokens retain access to moderation endpoints: read hidden Reviews, soft-hide/un-hide, and hard-delete).

### 6. Revocation Matrix, Full Lockdown & Export Exclusions

| Action | Immediately Invalidated | Remains Active |
| :--- | :--- | :--- |
| **Rotate House Code** (`access_epoch++`) | All Guest Passes, Invite Links, and Rolling QR Tokens | Co-Host sessions, Promotion Display Sessions (mint fresh QR tokens within `<= 60s`), API Tokens |
| **Revoke Display** (individual or all) | Target Promotion Display Session(s) + all Rolling QR Tokens they minted | Already-redeemed Guest Passes, Co-Host sessions, API Tokens |
| **Revoke API Token** (individual, in-app all, or `API_TOKEN_GENERATION` bump) | Target / all API Tokens | Invite Links already minted and Promotion Display Sessions already paired by that token, Guest Passes, Co-Host sessions |
| **Emergency Co-Host Sign-Out** (`COHOST_SESSION_GENERATION` bump or CLI) | `100%` of Co-Host (and Google identity) sessions | Guest Passes, Promotion Display Sessions, API Tokens |
| **Full Household Lockdown** | **All credentials:** Rotate House Code + Revoke All Displays + Revoke All API Tokens (+ bump `COHOST_SESSION_GENERATION` if a Co-Host device is lost/stolen) | None |

**Portable Export Exclusions (`NFR-004`):** Backup/export routines (`ADR-001`, `CMP-005`) MUST exclude all credential and secret tables/columns: `guest_access_policy`, `user_sessions`, `user_profiles.verified_email` (exporting only `display_name` and Home Bar-held avatar copies), `display_pairing_codes`, `promotion_display_sessions`, `api_tokens`, `rate_limit_buckets`, and all deployment environment secrets.

## Consequences

- **Positive:**
  - Runs entirely on a single monolith + relational database with `$0` extra auth/session infrastructure (`NFR-004`).
  - Resolves every upstream auth/session deferral (`REV-002 [B2]`, `[G1]`; `REV-004 [D1]`, `[D2]`, `[D5]`) with concrete, testable bounds and zero-ambiguity revocation semantics.
  - Strictly isolates all four credential classes, enforces the three API Token hard bans by default-deny routing, and prevents email or raw OAuth token persistence/leakage.
  - Allows Co-Hosts and `admin` API Clients to view the active House Code while keeping database storage encrypted at rest and verified via salted Argon2id/scrypt hash.
- **Negative / Trade-offs:**
  - Reading `access_epoch` (and `promotion_display_sessions` / `api_tokens` / `user_sessions`) from the relational DB adds one indexed primary-key lookup per authenticated request; at `< 50` concurrent household users this adds `< 1 ms` and guarantees immediate (`0` stale window) revocation.
  - Omitting a headless CLI API Token minting helper requires one interactive Co-Host Google sign-in in a browser before scripting; this is a deliberate security trade-off preserving `NFR-001`'s Co-Host-only token management boundary and complete creator audit trails.
  - Omitting API Token idle expiry means unused tokens live up to their bounded `expires_at` (`<= 365 days`) unless pruned by a Co-Host using `last_used_at` in `FLW-004`.
  - Bumping `COHOST_SESSION_GENERATION` or `API_TOKEN_GENERATION` in deployment config requires a managed app restart; optional single-command CLI revocation helpers cover zero-restart scenarios.
- **Follow-up Actions:**
  - `CMP-001` (*Access, Identity & Pairing*), `CTR-001` (*Google OIDC*), `CTR-002` (*Guest Access, Auth, Pairing & API Token API*), `DOM-001` (*User Profile & Identity*), and `DOM-002` (*Guest Access Policy, Display Sessions & API Tokens*) must add `governed_by: [ADR-002]` and realize the exact tables, token schemas, and middleware policies above.
  - `CMP-004` / `CTR-006` (*Promotion Mode*) and `CMP-005` / `CTR-007` (*Gated Media & Portable Export*) must add `governed_by: [ADR-002]` to enforce `hb_display` exclusivity, gated media credential rules, and secret-table export exclusions.
  - `ADR-001` must ensure the chosen relational stack supports Argon2id (or scrypt fallback), AES-256-GCM, HKDF-SHA256, managed env var updates, and a single-command CLI entrypoint for optional zero-restart emergency revocations.
  - `ADR-003` owns Home Bar-held Google avatar resizing/storage/fallback and `Cache-Control: private` media streaming mechanics for all four authorized credential classes.
  - `ADR-004` owns the JSON error envelope and machine-readable error codes distinguishing `401` revoked/expired displays from `403` scope violations (`REV-002 [D5]`), general API rate-limit quotas and `last_used_at` write-throttling (`REV-004 [D3]`), and Invite Link TTL API validation rules above `7 days` (`REV-004 [D4]`).
