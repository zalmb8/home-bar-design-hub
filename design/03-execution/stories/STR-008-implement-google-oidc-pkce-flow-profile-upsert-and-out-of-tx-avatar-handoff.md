---
id: STR-008
type: str
title: "Implement Google OIDC PKCE Flow, Profile Upsert, and Out-of-Tx Avatar Handoff"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-002]
  implements: [CMP-001, CTR-001, CTR-002, DOM-001]
  governed_by: [NFR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-002]
---

# STR-008: Implement Google OIDC PKCE Flow, Profile Upsert, and Out-of-Tx Avatar Handoff

## Goal
Implement the outbound Google OpenID Connect 1.0 Authorization Code + PKCE (`S256`) + JWKS verifier (`CTR-001`) and browser redirect routes (`/auth/google/start`, `/auth/google/callback`) that upsert `user_profiles`, hand off profile picture ingestion outside any PostgreSQL transaction to `CMP-005` (`ingestGoogleAvatar`), preserve `CMP-001` as the sole writer of `user_profiles.avatar_hash16` with transactional `enqueueMediaDeletions`, and issue `hb_identity` sessions without persisting raw OAuth tokens. Prerequisites: `STR-003`, `STR-007`, `STR-014` (`ingestGoogleAvatar`), `STR-015` (`enqueueMediaDeletions`, `triggerOutboxDrain`).

## Scope
**In Scope:**

- Google OIDC Discovery (`https://accounts.google.com/.well-known/openid-configuration`) and JWKS (`jwks_uri`) memory-cached fetcher with `<= 5s` HTTP timeout, `1` automatic retry on transient `5xx`/network timeout, `<= 24h` Discovery cache ceiling, and unknown-`kid` forced JWKS refresh rate-limited to `<= 1` refresh per `60s`.
- PKCE `S256` challenge generation, `10-minute` signed `hb_oidc_tx` (`otx1.*`) cookie creation/verification, strict same-origin `returnTo` sanitization, and `POST <token_endpoint>` exchange (`<= 3s` connect, `<= 8s` total, `1` retry on pre-consumption network reset only, zero retry on `invalid_grant`).
- Strict Google `id_token` JWS verification (`RS256` / `ES256` only; reject `none` and `HS*`), `iss`, `aud`/`azp`, `exp`/`iat` (`60s` clock-skew leeway), constant-time `nonce`, non-empty `sub` (`<= 255` chars), `email_verified === true` capture, and `displayName` normalization (`1..120` chars, fallback `"Bar Guest"`).
- Out-of-transaction avatar handoff calling `CMP-005` (`src/modules/media/avatar-ingest.ts`) `ingestGoogleAvatar(userId, pictureUrl, { existingAvatarHash16 })`, followed by short single-writer PostgreSQL transaction updating `user_profiles.avatar_hash16`, invoking `CMP-005` (`src/modules/media/outbox.ts`) `enqueueMediaDeletions(tx, [oldKey])` when a prior hash is superseded, inserting the `user_sessions` row (`14d` hard max, `deployment_gen = env.COHOST_SESSION_GENERATION`), and calling `triggerOutboxDrain()` post-commit.
- Route handlers `GET /auth/google/start` and `GET /auth/google/callback` emitting `Cache-Control: no-store`, `Referrer-Policy: no-referrer`, and `X-Robots-Tag: noindex, nofollow`.

**Out of Scope:**

- SSRF allowlist fetch, image decoding, `128×128` WebP encoding, R2 upload, and `media_deletion_outbox` worker implementation (owned by `EPC-003` / `STR-014` & `STR-015`).
- Session validation middleware (`authenticateRequest`), logout, and session introspection routes (owned by `STR-009` and `STR-010`).
- Locked Gate / Co-Host sign-in UI components (owned by `STR-012`).

## Target Files / Modules
- `home-bar-app:src/modules/access/oidc.ts` — Google OIDC Discovery & JWKS cache, PKCE `S256` & `returnTo` validator, authorization URL builder, token code exchanger, and `jose`-backed `id_token` verifier.
- `home-bar-app:src/app/auth/google/start/route.ts` — `GET /auth/google/start?returnTo=<path>` handler setting `hb_oidc_tx` (`Max-Age=600`) and redirecting `302` to Google.
- `home-bar-app:src/app/auth/google/callback/route.ts` — `GET /auth/google/callback` handler verifying `hb_oidc_tx` & ID token, running profile upsert + out-of-tx avatar handoff + single-writer commit + `hb_identity` session creation, and redirecting `303 See Other`.

## Implementation Details
1. **`returnTo` Sanitization (`CTR-001` §1):**
   - `sanitizeReturnTo(raw: string | null): string`: accept only strings matching `^\/(?!\/|\\)` containing zero CR (`\r`), LF (`\n`), or NUL (`\0`) characters, length `<= 512`, and excluding `/auth/google/*` loops; any invalid value defaults to `"/"`.
2. **`GET /auth/google/start` (`src/app/auth/google/start/route.ts`):**
   - Generates 16-byte CSPRNG `state` (22-char `base64url`), 16-byte CSPRNG `nonce` (22-char `base64url`), and 32-byte CSPRNG PKCE `codeVerifier` (43-char `base64url`).
   - Computes `code_challenge = base64url(sha256(codeVerifier))` (`code_challenge_method = "S256"`).
   - Signs `otx1.*` via `STR-007` (`oidc-tx` subkey, `exp = iat + 600`) and sets cookie `hb_oidc_tx` (`HttpOnly`, `Secure` in prod, `SameSite=Lax`, `Path=/`, `Max-Age=600`).
   - Redirects `302 Found` to `<authorization_endpoint>` with exact query params: `client_id`, `redirect_uri = "${getEnv().APP_ORIGIN}/auth/google/callback"`, `response_type=code`, `scope="openid profile email"`, `state`, `nonce`, `code_challenge`, `code_challenge_method="S256"`, `prompt="select_account"`.
   - Emits `Cache-Control: no-store`, `Referrer-Policy: no-referrer`, `X-Robots-Tag: noindex, nofollow`.
3. **Google Discovery, Token Exchange & ID Token Verification (`src/modules/access/oidc.ts`, `CTR-001`):**
   - **Discovery cache:** Fetch `https://accounts.google.com/.well-known/openid-configuration` (configurable override URL in tests only) with `5s` `AbortController` timeout and `1` retry on network/`5xx`. Honor `Cache-Control: max-age` clamped to `[60s, 86400s]`.
   - **JWKS cache:** Fetch `jwks_uri` with `5s` timeout and `1` retry on network/`5xx`. Verify JWS via `jose` allowing **strictly** `algorithms: ["RS256", "ES256"]` (rejecting `none`, `HS256`, etc.). On unknown `kid`, trigger at most `1` forced JWKS refresh per `60 seconds`.
   - **Token exchange:** `POST <token_endpoint>` (`application/x-www-form-urlencoded`) with `grant_type=authorization_code`, `code`, `redirect_uri`, `client_id`, `client_secret`, `code_verifier`. Total timeout `<= 8s` (connect `<= 3s`); retry at most once on pre-consumption DNS/TLS/network reset; **never** retry `400 invalid_grant` or `401 invalid_client`.
   - **Claim checks (all mandatory before persistence):**
     - `iss` ∈ `{"https://accounts.google.com", "accounts.google.com"}`.
     - `aud === getEnv().GOOGLE_CLIENT_ID` (and if `azp` is present, `azp === getEnv().GOOGLE_CLIENT_ID`).
     - `nowUnix < exp + 60` and `iat <= nowUnix + 60` (`60s` max leeway).
     - Constant-time `nonce === txCookie.nonce`.
     - `sub`: non-empty string, `1..255` chars.
     - `verifiedEmail`: `claims.email_verified === true && typeof claims.email === "string" && claims.email.trim().length > 0 ? claims.email.trim().toLowerCase() : null`.
     - `displayName`: trimmed `claims.name` truncated to `120` chars; if absent or blank, `"Bar Guest"` (**never** fall back to `claims.email`).
     - `pictureUrl`: optional `string | null`.
   - **Zero Raw OAuth Token Persistence:** Immediately drop `access_token`, `refresh_token`, and raw `id_token` inside `oidc.ts`; return only the verified claims DTO `{ googleSub, displayName, verifiedEmail, pictureUrl }`. Never include raw tokens or `code` in logs or errors.
4. **Callback Upsert, Out-of-Tx Avatar Handoff & Single-Writer Commit (`src/app/auth/google/callback/route.ts`):**
   - Always append `serializeClearCookie("hb_oidc_tx", getEnv())` (`STR-003`) on every callback exit path (success or failure).
   - Handle `error=access_denied` (or missing `code`/`state`, invalid/expired `hb_oidc_tx`, or constant-time `state` mismatch) by preserving any existing `hb_guest_pass` cookie and redirecting `303 See Other` to safe `returnTo` (or `/gate` if caller lacks Guest Access) with non-sensitive query notice `?authError=cancelled | expired | failed | unavailable`. `/gate` (`STR-012`) renders all four values, and catalog pages (`STR-023`) show the same notice to a signed-in or unlocked guest returned there.
   - **Step A — Short DB Transaction 1 (Ensure `UserProfile` ID exists):**
     - Upsert `user_profiles` on `google_sub` updating `display_name`, `verified_email`, and `updated_at = now` (without touching `avatar_hash16` yet) and returning `{ id: userId, avatarHash16: existingAvatarHash16 }`.
     - This guarantees a stable UUIDv7 `userId` before calling `CMP-005`, while holding zero DB locks during external HTTP I/O.
   - **Step B — Strictly Outside Any PostgreSQL Transaction (`ADR-003`, `DOM-001` Invariant 6):**
     - If `pictureUrl` is a non-empty string, invoke `const { avatarHash16: ingestedHash } = await ingestGoogleAvatar(userId, pictureUrl, { existingAvatarHash16 })` (so `STR-014` skips a duplicate blob write) inside a `try/catch` (non-fatal: on any error or `null` return, retain `existingAvatarHash16`).
   - **Step C — Short DB Transaction 2 (Single-Writer Avatar Update + Outbox + `UserSession` Insert):**
     - If `ingestedHash !== null && ingestedHash !== existingAvatarHash16`:
       - Lock `user_profiles` row (`SELECT avatar_hash16 FROM user_profiles WHERE id = $userId FOR UPDATE`), update `user_profiles.avatar_hash16 = ingestedHash, updated_at = now`, and if the locked prior hash was non-null and different from `ingestedHash`, call `await enqueueMediaDeletions(tx, ["avatars/${userId}/${lockedOldHash}.webp"])`.
     - Generate a 256-bit CSPRNG `rawSessionToken`, compute `tokenHash = sha256Bytes(rawSessionToken)`, and insert into `user_sessions`: `{ id: uuidv7(), userProfileId: userId, tokenHash, deploymentGen: getEnv().COHOST_SESSION_GENERATION, createdAt: now, expiresAt: now + 14 days, lastSeenAt: now, revokedAt: null }`.
   - **Step D — Post-Commit Outbox Drain & Redirect:**
     - If a prior avatar deletion was enqueued, call `triggerOutboxDrain()`.
     - Set `hb_identity=<rawSessionToken>` (`HttpOnly`, `Secure` in prod, `SameSite=Lax`, `Path=/`, `Max-Age=1209600`).
     - Evaluate whether caller now has Guest Access: `isCoHost = verifiedEmail !== null && getEnv().COHOST_ALLOWLIST.has(verifiedEmail)`, or browser holds a valid active `hb_guest_pass`.
     - If `isCoHost` or valid active `hb_guest_pass`, redirect `303 See Other` to `returnTo`; otherwise (non-allowlisted Google user without `hb_guest_pass`, i.e., `BAR_GUEST_AUTH_LOCKED`), redirect `303 See Other` to `/gate?signedIn=1` with zero Cocktail/photo/Review data (`NFR-001`, `CTR-001`).

## Acceptance Criteria
- [ ] `GET /auth/google/start` rejects protocol-relative (`//evil.com`), backslash (`/\evil.com`), and CRLF `returnTo` values by defaulting to `/`, sets `hb_oidc_tx` (`Max-Age=600`), and redirects `302` to Google with `S256` PKCE, `state`, `nonce`, and `scope=openid profile email`.
- [ ] `GET /auth/google/callback` always clears `hb_oidc_tx` (`Max-Age=0`) on both success and failure, and rejects missing/expired/tampered `hb_oidc_tx`, mismatched `state`, invalid JWS signature, `alg: none`/`HS256`, wrong `iss`/`aud`/`azp`, expired `exp` (`> 60s`), future `iat` (`> 60s`), or mismatched `nonce` with zero session issued.
- [ ] `verified_email` is persisted strictly as `lowercase(trim(email))` when `email_verified === true`, and `null` when `email_verified === false` or omitted; blank `name` falls back to `"Bar Guest"`, never `email`.
- [ ] `ingestGoogleAvatar(userId, pictureUrl, { existingAvatarHash16 })` executes strictly outside any PostgreSQL transaction; when it fails or times out, sign-in still succeeds, preserving any existing `avatar_hash16` (or `null`).
- [ ] When `ingestGoogleAvatar` returns a new `avatarHash16` differing from the previous stored hash, `CMP-001` updates `user_profiles.avatar_hash16`, calls `enqueueMediaDeletions(tx, ["avatars/${userId}/${oldHash}.webp"])` in the same DB transaction, and triggers `triggerOutboxDrain()` after commit.
- [ ] Zero Google `access_token`, `refresh_token`, or raw `id_token` strings are written to PostgreSQL, cookies, logs, or responses.
- [ ] A non-allowlisted Google user signing in from `/gate` without `hb_guest_pass` receives `hb_identity` (`BAR_GUEST_AUTH_LOCKED`) and redirects to `/gate`, remaining `100%` blocked from catalog, media, and Review endpoints.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| User clicks "Cancel" on Google consent (`?error=access_denied`) | Clear `hb_oidc_tx`, preserve existing `hb_guest_pass` if present, redirect `303` to `returnTo` (or `/gate`) with `?authError=cancelled`. |
| Google JWKS rotates keys (unknown `kid` on `id_token`) | Force `1` JWKS refresh (rate-limited to `<= 1 / 60s`) and verify signature cleanly; reject if still unknown. |
| Google Discovery, JWKS, or token endpoint times out (`> 5s` / `> 8s`) or returns `5xx` | Clear `hb_oidc_tx`, preserve any active `hb_guest_pass`, log sanitized error with `requestId` (never `code` or `client_secret`), and redirect `303` to `/gate?authError=unavailable` (or return `503`/`504` when requested non-interactively). Existing sessions, Guest Passes, Displays, and API Tokens remain unaffected. |
| Replayed authorization `code` (`400 invalid_grant`) | Never retry; clear `hb_oidc_tx`, log sanitized code + `requestId`, redirect `303` with `?authError=expired`. |
| Concurrent sign-in callback race for same `google_sub` | `INSERT ... ON CONFLICT (google_sub) DO UPDATE` handles first-sign-in race cleanly without `23505` duplicate errors, and `FOR UPDATE` in Step C serializes avatar hash swap + outbox enqueue. |
| Returning user previously had `email_verified: true`, now `email_verified: false` | Overwrites `verified_email = null` so stale allowlist match cannot persist (`NFR-001`). |
| `ingestGoogleAvatar` returns `{ avatarHash16: null }` or takes summed fetch/slot/encode/put budget *(routed from `STR-014` review `DI-N1`, `RES-N1`)* | Treat `null` strictly as "retain existing `avatar_hash16`" (never clear it) and cover this explicitly in tests; account for the summed out-of-tx avatar budget (~5s fetch + 3s slot wait + sharp + 5s put) outside any DB transaction. |
| Concurrent avatar hash swap or `57014` lock timeout during `FOR UPDATE` *(routed from `STR-015` review `DI-N2`, `RES-N1`)* | Never commit a skipped-upload hash if the locked row's `avatar_hash16` changed since Step A; if the `FOR UPDATE` waits past `3s` `statement_timeout` (`57014`) on a concurrent outbox `FOR SHARE` delete, skip the avatar swap and still commit the `user_sessions` row so sign-in succeeds. |
| Design-doc wording alignment *(routed from `STR-008` review `COR-N1`)* | Track future wording alignment across `STR-008`, `CTR-001`, and `DOM-001` regarding outage redirect target for unlocked callers (`returnTo` vs `/gate`) and Step A profile refresh timing before final session commit. |

## Verification
- Verified by `VER-002` cases `T8` (PKCE `S256`, `returnTo` sanitization, `state`/`nonce`/`iss`/`aud`/`exp`/`alg`/`email_verified` failure matrix), `T9` (out-of-tx `ingestGoogleAvatar` timing/failure resilience + single-writer `avatar_hash16` update + `enqueueMediaDeletions` outbox verification), and `T10` (non-allowlisted sign-in staying `BAR_GUEST_AUTH_LOCKED` & zero raw OAuth token persistence).
