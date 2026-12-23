---
id: STR-009
type: str
title: "Implement Centralized Auth Middleware, Multi-Cookie Precedence, Hybrid Rate Limits, and Idempotency"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-002]
  implements: [CMP-001, CTR-002, DOM-002]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-002, ADR-004]
  verified_by: [VER-002]
  informed_by: [RFC-001]
---

# STR-009: Implement Centralized Auth Middleware, Multi-Cookie Precedence, Hybrid Rate Limits, and Idempotency

## Goal
Implement `CMP-001`'s centralized default-deny request authentication and authorization service (`authenticateRequest(req, routePolicy)`), zero-broker hybrid PostgreSQL + in-process LRU rate limiting with throttled timestamp writes, and `24-hour` `Idempotency-Key` replay protection consumed uniformly across all Home Bar HTTP routes (`CMP-001`–`CMP-005`), plus the `authenticatePage` adapter for Server Components. Prerequisites: `STR-002`, `STR-003`, `STR-006`, `STR-007`.

## Scope
**In Scope:**

- Hybrid rate-limiting and conditional write-throttling service (`home-bar-app:src/modules/access/rate-limit.ts`): PostgreSQL-backed `rate_limit_buckets` for security-critical brute-force buckets (`hc:<ip>`, `pair_approve_actor:<id>`, `pair_approve_ip:<ip>`, `pair_create:<ip>`, `entry:<ip>`, `tok401:<ip>`), bounded in-process LRU token-bucket map (`<= 10,000` keys) for steady-state API/pairing/sibling `routePolicy.rateLimitBucket` quotas, trusted reverse-proxy IP extraction, and non-blocking conditional `5m` `last_used_at` / `15m` `last_seen_at` & `last_check_in_at` throttling.
- `24-hour` `idempotency_keys` replay service (`home-bar-app:src/modules/access/idempotency.ts`) enforcing advisory-locked `withIdempotencyKey`, `409 IDEMPOTENCY_KEY_CONFLICT` on fingerprint/method/path mismatch and supporting secret-scrubbing response serializers (never persisting raw API Tokens or plaintext House Codes).
- Centralized `authenticateRequest(req, routePolicy)` middleware (`home-bar-app:src/modules/access/auth-middleware.ts`) enforcing zero credential mixing, route-aware multi-cookie precedence (including stale-cookie and `BAR_GUEST_AUTH_LOCKED` fall-through to `hb_display` on non-Promotion routes that allow `DISPLAY_SESSION`), auth-before-scope `401 DISPLAY_SESSION_*` against `COALESCE(last_check_in_at, created_at) > 30d` before `403 FORBIDDEN_SCOPE`, cookie CSRF exact-origin verification returning `400 BAD_REQUEST` (`csrf_origin_mismatch`), all three API Token hard bans, per-request `COHOST_ALLOWLIST` and `*_GENERATION` checks, and `failureMode` rendering (`"api_json" | "html_gate_redirect" | "promotion_pairing_screen"`).
- `home-bar-app:src/modules/access/page-auth.ts`: `authenticatePage(policy)` for Server Components.

**Out of Scope:**

- Individual endpoint handlers for entry redirects, House Code, Invite Links, Pairing, API Tokens, Guest Purge, and OpenAPI (owned by `STR-010` and `STR-011`).
- Global Next.js root middleware attaching `X-Robots-Tag`, `X-Request-Id`, and `Strict-Transport-Security` (owned by `EPC-001` / `STR-002`; `auth-middleware.ts` composes with `src/lib/http/headers.ts`, `errors.ts`, and `cookies.ts`).
- Media-specific `CTR-007` Hero Photo / High-Rater avatar eligibility checks (owned by `EPC-003` / `STR-016`, which runs immediately after `authenticateRequest` returns `DISPLAY_SESSION`).

## Target Files / Modules
- `home-bar-app:src/modules/access/rate-limit.ts` — Trusted proxy IP extractor, PostgreSQL `rate_limit_buckets` brute-force limiter, bounded in-process LRU (`<= 10,000` keys) limiter with `peekLruQuota` / `consumeLruQuota`, rate-limit header builder, and non-blocking conditional `5m`/`15m` timestamp throttlers.
- `home-bar-app:src/modules/access/idempotency.ts` — `withIdempotencyKey`.
- `home-bar-app:src/modules/access/auth-middleware.ts` — `authenticateRequest(request, routePolicy): Promise<AuthResult>` (types from `./types`, `STR-006`).
- `home-bar-app:src/modules/access/page-auth.ts` — `authenticatePage(policy): Promise<AuthResult>`.

## Implementation Details
1. **Trusted Client IP & Hybrid Rate Limiter (`src/modules/access/rate-limit.ts`, `ADR-004` §3, `CTR-002`):**
   - **Trusted IP Extraction:** read the header named by `getEnv().TRUSTED_PROXY_IP_HEADER`; for a comma-separated `X-Forwarded-For`, take the **rightmost** non-empty entry (appended by Railway's single trusted edge proxy) and never a client-prepended one. When `NODE_ENV === "production"` and the header is absent or empty, fail closed with `503 SERVICE_UNAVAILABLE`. In `development`/`test` only, fall back to the constant `"unknown-peer"` (route handlers expose no socket address).
   - **PostgreSQL `rate_limit_buckets` (Fail-Closed on DB Error → `503 SERVICE_UNAVAILABLE`):**
     - Implement `checkDbBucket(bucketKey, limit, windowSeconds)` and `recordDbBucketFailure(bucketKey, limit, windowSeconds)` using atomic `INSERT ... ON CONFLICT (bucket_key) DO UPDATE` with rolling window reset (`CASE WHEN window_start + interval <= now THEN 1 ELSE count + 1 END`) and `blocked_until = window_start + interval` once `count >= limit`.
     - **Threshold:** the first `limit` failures (or counted requests) receive their normal response; `checkDbBucket` rejects every later request in the window with `429` before evaluating it. So `entry:<ip>` returns `429` from the 31st request (`> 30`), `hc:<ip>` from the 11th, and `tok401:<ip>` from the 21st. `429` responses carry `Retry-After` and `X-RateLimit-*`.
     - Enforce exact brute-force quotas:
       - `hc:<ip>`: `<= 10` failures / `900s` (`15m`)
       - `pair_approve_actor:<actorKey>` **and** `pair_approve_ip:<ip>`: `<= 10` failures / `900s` (`15m`) on either key
       - `pair_create:<ip>`: `<= 10` requests / `900s` (`15m`)
       - `entry:<ip>`: `<= 30` failures / `900s` (`15m`)
       - `tok401:<ip>`: `<= 20` failures / `900s` (`15m`) — **incremented strictly when an `Authorization: Bearer` header is present** and fails with `401 API_TOKEN_*`; missing `Authorization` header (`401 AUTH_REQUIRED`) MUST NOT increment `tok401:<ip>`.
     - Opportunistically delete expired rows (`window_start < now - 1h AND (blocked_until IS NULL OR blocked_until < now)`) on write.
   - **In-Process LRU Token-Bucket Limiter (`<= 10,000` Keys):**
     - Implement a deterministic LRU `Map` evicting least-recently-used entries when `size > 10_000`.
     - Buckets (burst is the token-bucket capacity) and who they apply to:

       | Bucket | Quota | Applies to and key |
       | :--- | :--- | :--- |
       | `api_read` | `120 / 60s` (burst `30`) | `API_TOKEN` by `apiTokenId` |
       | `api_mutation` | `30 / 60s` (burst `10`) | `API_TOKEN` by `apiTokenId` |
       | `photo_upload` | `10 / 60s` | `API_TOKEN` by `apiTokenId`, `COHOST_BROWSER` by `userProfileId` |
       | `promotion_checkin` | `10 / 60s` (`CTR-006`) | `DISPLAY_SESSION` by `displaySessionId` |
       | `pairing_claim` | `30 / 60s` | any browser by `ip` and by `pollSecretHashPrefix` |
       | `admin_export` | `2 / 900s` (`CTR-007`) | `userProfileId`; not a `RoutePolicy` value, used only through the helpers below |

       A browser principal is never charged `api_read` / `api_mutation`, even when the route names that bucket.
     - Export `peekLruQuota(bucket, key)` (reports without consuming) and `consumeLruQuota(bucket, key)` (consumes one), both returning `RateLimitDecision = { allowed, limit, remaining, resetUnixSeconds, retryAfterSeconds, bucket }`, where `bucket` is any name in the table. They share one store with the middleware. `STR-017` calls `peek`, then takes its `max 1` export lock (a `503` there consumes nothing), then `consume`.
     - `auth.rateLimitHeaders` is `{}` whenever no quota applies to the caller, and otherwise holds `{ "X-RateLimit-Limit", "X-RateLimit-Remaining", "X-RateLimit-Reset" }` built via `STR-003`'s `applyRateLimitHeaders` (using `resetUnixSeconds`). Callers pass `auth.rateLimitHeaders` directly to `buildApiJsonHeaders` / `buildConditionalJsonHeaders` / `buildGatedMediaHeaders` on `2xx` responses; rejections add `Retry-After`, `X-RateLimit-Remaining: 0`, and `429 RATE_LIMITED` (`details: { retryAfterSeconds, bucket }`).
   - **Non-Blocking Conditional Timestamp Throttling (`ADR-004` §3.3):**
     - Maintain small in-process `Map<string, number>` caches (`lastPersistedMs`) to avoid unnecessary DB round-trips, backed by restart-safe conditional SQL guards executed fire-and-forget inside `try/catch` (logging a structured warning on DB contention without failing `2xx` responses):
       - `touchApiTokenLastUsed(id, currentLastUsedAt, now)`: immediate when `currentLastUsedAt === null`, else throttle `>= 300s` (`5m`) via `WHERE id = $id AND (last_used_at IS NULL OR last_used_at < $nowMinus5m)`.
       - `touchUserSessionLastSeen(id, currentLastSeenAt, now)`: throttle `>= 900s` (`15m`) via `WHERE id = $id AND last_seen_at < $nowMinus15m`.
       - `touchDisplayLastCheckIn(id, currentLastCheckInAt, now)`: invoked **only** when `routePolicy.isCheckIn === true`; immediate when `currentLastCheckInAt === null`, else throttle `>= 900s` (`15m`) via `WHERE id = $id AND (last_check_in_at IS NULL OR last_check_in_at < $nowMinus15m)`.
2. **`24-Hour` `Idempotency-Key` Replay Service (`src/modules/access/idempotency.ts`, `ADR-004` §1.7):**
   ```ts
   export function withIdempotencyKey<T>(input: {
     actorKey: string;                    // "api_token:<apiTokenId>" | "cohost:<userProfileId>"
     idempotencyKey: string | null;       // the Idempotency-Key header
     method: string;
     path: string;
     requestFingerprint: string | Buffer; // caller-defined, e.g. the raw body
     sanitizeForCache?: (body: T) => unknown;
     execute: (tx: DbTransaction) => Promise<{ statusCode: number; body: T }>;
   }): Promise<{ statusCode: number; body: unknown; replayed: boolean }>;
   ```
   - The key is `1..128` printable ASCII (`^[\x21-\x7e]{1,128}$`), else `400 BAD_REQUEST`. When `null`, run `execute` in a transaction and cache nothing.
   - In **one** PostgreSQL transaction: take `pg_advisory_xact_lock(hashtextextended(actorKey || ':' || idempotencyKey, 0))`; delete this key's row if `expires_at <= now`; look it up; then either replay or execute. `request_sha256 = sha256(method + "\n" + path + "\n" + requestFingerprint)`.
   - Row found with equal `method`, `path`, and hash (`timingSafeEqual`): return the cached response with `replayed: true` and a fresh `X-Request-Id`. Any difference: `409 IDEMPOTENCY_KEY_CONFLICT`.
   - Otherwise call `execute(tx)`; for a `2xx`, insert `sanitizeForCache(body)` (or the body) with `expires_at = now + 24h`. A non-`2xx` result or a throw caches nothing (a throw also rolls back). Concurrent duplicates wait on the lock and then replay; if the wait hits the statement timeout, return `503 SERVICE_UNAVAILABLE`.
   - Also export a short read-only pre-check `lookupIdempotencyKey({ actorKey, idempotencyKey, method, path, requestFingerprint }): Promise<{ hit: true; statusCode: number; body: unknown } | { hit: false }>` (throwing `409 IDEMPOTENCY_KEY_CONFLICT` on mismatch) so `STR-022` can short-circuit replays before running `sharp` + R2 **outside** any PostgreSQL transaction, then wrap only its short `cocktails FOR UPDATE` DB commit in `withIdempotencyKey` (rolling back redundant uploaded keys if `replayed === true`). Opportunistically prune other rows with `expires_at <= now`.
3. **Centralized `authenticateRequest(request, routePolicy)` (`src/modules/access/auth-middleware.ts`, `CTR-002`, `REV-009 [G1]`, `[G3]`):**
   - **Contract:** returns `AuthResult` and uses `RoutePolicy` / `AuthContext` exactly as defined in `types.ts` (`STR-006`). On `ok: false`, `response` already carries the error envelope (or redirect) and every cookie clear; on `ok: true`, the handler appends each `auth.setCookieHeaders` entry and `auth.rateLimitHeaders` to its response. An empty `allowedPrincipals` is default-deny.
   - **Behaviors derived from the policy (there are no other flags):**
     - `BAR_GUEST_AUTH_LOCKED` is accepted only when listed in `allowedPrincipals` (session, logout, House Code unlock, pairing, and `/gate` policies).
     - A route that lists `BAR_GUEST_AUTH_UNLOCKED` but not `GUEST_PASS`, without `isCoHostOnly`, requires Google sign-in (`/reviews/me`): a valid Guest Pass alone returns `401 GOOGLE_AUTH_REQUIRED`.
     - When `!isPromotionRoute && allowedPrincipals.includes("DISPLAY_SESSION")` (for example `/api/v1/media/*`), a `BAR_GUEST_AUTH_LOCKED` caller falls through to `hb_display`.
     - `isCoHostOnly: true` governs the codes returned to non-Co-Host browsers (Step 3.5).
   - **Step 1 — Reject Query/Cookie API Token Smuggling & Evaluate `Authorization: Bearer` Exclusively (Zero Credential Mixing):**
     - If query parameter `api_token` or cookie `hb_api_token` is submitted without a valid Bearer flow, reject (`401 API_TOKEN_INVALID`).
     - If `Authorization` header starts with `Bearer` followed by whitespace (case-insensitive scheme): **NEVER** fall back to cookies and **NEVER** run cookie CSRF checks.
       - Check `tok401:<ip>` DB lockout first (`429 RATE_LIMITED`).
       - Validate `isValidApiTokenFormat(rawToken)` and lookup `api_tokens` by `sha256Bytes(rawToken)` (using `getEnv()` for every env value below).
       - If missing → record `tok401:<ip>`, return `401 API_TOKEN_INVALID`.
       - If `revokedAt !== null || deploymentGen !== getEnv().API_TOKEN_GENERATION` → record `tok401:<ip>`, return `401 API_TOKEN_REVOKED`.
       - If `now >= expiresAt` → record `tok401:<ip>`, return `401 API_TOKEN_EXPIRED`.
       - Check `routePolicy.hardBanReason` or `!"API_TOKEN" in allowedPrincipals` → return `403 API_TOKEN_ACTION_FORBIDDEN` (`details: { reason }`).
       - Check scope hierarchy (`read: 1, write: 2, admin: 3`) against `requiredApiTokenScope` → if insufficient, return `403 API_TOKEN_INSUFFICIENT_SCOPE` (`details: { requiredScope, actualScope }`).
       - Enforce in-process LRU rate limit (`routePolicy.rateLimitBucket` when it applies to tokens, otherwise `api_read` for `GET`/`HEAD` vs. `api_mutation` for writes) and trigger `touchApiTokenLastUsed`.
       - Return `AuthContext` (`principalType: "API_TOKEN"`, `apiTokenId`, `apiTokenScope`, `displayName` = the token's `label`, `hasGuestAccess: true`, `isCoHost: false`, plus `rateLimitHeaders`).
   - **Step 2 — Cookie CSRF Exact-Origin Check (`ADR-002` §1, `REV-009 [G3]`):**
     - On browser state-changing methods (`POST`, `PUT`, `PATCH`, `DELETE`) when any session/pairing cookie (`hb_identity`, `hb_guest_pass`, `hb_display`, `hb_pair_poll`) is present (or whenever `Origin` is present on a state-changing request): verify `Origin` (or `new URL(Referer).origin` if `Origin` is absent) strictly equals `new URL(getEnv().APP_ORIGIN).origin`.
     - Mismatch or missing both `Origin` and `Referer` on a cookie-bearing mutation MUST return **`400 BAD_REQUEST`** with `details: { reason: "csrf_origin_mismatch" }` (**NEVER** `403 FORBIDDEN_SCOPE`).
   - **Step 3 — Route-Aware Multi-Cookie Precedence (`CTR-002`, `REV-009 [G1]`):**
     - **Path A (`routePolicy.isPromotionRoute === true` — `/promotion`, `GET /api/v1/promotion/deck`):**
       - Evaluate `hb_display` exclusively:
         - Present: lookup `promotion_display_sessions` by `sha256Bytes(rawDisplayToken)`. Missing/malformed → `401 DISPLAY_SESSION_INVALID`; `revokedAt !== null` → `401 DISPLAY_SESSION_REVOKED`; `now - (lastCheckInAt ?? createdAt) > 30 days` → `401 DISPLAY_SESSION_EXPIRED` (each queuing `serializeClearCookie("hb_display", getEnv())`).
         - Active: enforce `routePolicy.rateLimitBucket` (`promotion_checkin` `10/min`; `photo_upload` for a `COHOST_BROWSER` is enforced the same way in Step 3.5), trigger `touchDisplayLastCheckIn` when `isCheckIn === true`, and return `DISPLAY_SESSION`.
         - Absent: if `hb_identity` or `hb_guest_pass` is present → `403 PROMOTION_DISPLAY_REQUIRED` (or unpaired pairing screen under `promotion_pairing_screen`); else → `401 DISPLAY_SESSION_INVALID` (or unpaired pairing screen under `promotion_pairing_screen`).
     - **Path B (`routePolicy.isPromotionRoute === false` — all non-Promotion routes):**
       1. Validate `hb_identity` (if present) against `user_sessions JOIN user_profiles`: require `revoked_at IS NULL`, `now < expires_at`, `now - last_seen_at <= 7d`, `deployment_gen === getEnv().COHOST_SESSION_GENERATION`. If invalid/expired/revoked, queue `serializeClearCookie("hb_identity", getEnv())` and record `staleIdentity = true`. If valid, compute `isCoHost = verifiedEmail !== null && getEnv().COHOST_ALLOWLIST.has(verifiedEmail)` per request and trigger `touchUserSessionLastSeen`.
       2. Validate `hb_guest_pass` (if present) via `STR-007` against live `guest_access_policy.access_epoch` (`id = 1`, zero TTL cache). If invalid/expired/epoch-mismatched, queue `serializeClearCookie("hb_guest_pass", getEnv())` and record `staleGuestPassReason` (`"GUEST_PASS_EXPIRED"` vs. `"GUEST_PASS_REVOKED"` vs. `"AUTH_REQUIRED"`).
       3. Resolve primary user/guest principal first:
          - Valid `hb_identity` with `isCoHost === true` → **`COHOST_BROWSER`** (`hasGuestAccess: true`, clears any stale `hb_guest_pass`).
          - Valid `hb_guest_pass` + valid non-allowlisted `hb_identity` → **`BAR_GUEST_AUTH_UNLOCKED`** (`hasGuestAccess: true`).
          - Valid `hb_guest_pass` (no valid `hb_identity`; stale `hb_identity` cleared if present) → **`GUEST_PASS`** (`hasGuestAccess: true`).
          - Valid non-allowlisted `hb_identity` without valid `hb_guest_pass` → **`BAR_GUEST_AUTH_LOCKED`** (`hasGuestAccess: false`, preserves `hb_identity`, clears stale `hb_guest_pass`).
       4. **Fall-through to `hb_display` (Auth-Before-Scope — `REV-002 [D5]`, `REV-009 [G1]`):**
          - Whenever Step 3 produced no authorizing user/guest principal (i.e., anonymous, stale cleared `hb_guest_pass`/`hb_identity`, OR `BAR_GUEST_AUTH_LOCKED` on a route whose `allowedPrincipals` includes `DISPLAY_SESSION`) **AND** `hb_display` is present:
            - Validate `hb_display` **first** (`401 DISPLAY_SESSION_INVALID | DISPLAY_SESSION_REVOKED | DISPLAY_SESSION_EXPIRED` against `COALESCE(last_check_in_at, created_at) > 30d`, clearing `hb_display` cookie).
            - Only if `hb_display` is `Active`: if `"DISPLAY_SESSION"` is in `routePolicy.allowedPrincipals`, return `DISPLAY_SESSION`; otherwise return **`403 FORBIDDEN_SCOPE`** while **preserving** `hb_display` cookie.
       5. **Evaluate resolved principal against `routePolicy.allowedPrincipals` and `failureMode`:**
          - If `GUEST_PASS` hits a Google-sign-in route (see derived behaviors) → `401 GOOGLE_AUTH_REQUIRED` (preserving `hb_guest_pass`, clearing any stale `hb_identity`).
          - If `GUEST_PASS` or `BAR_GUEST_AUTH_UNLOCKED` hits a Co-Host route (`isCoHostOnly === true`) → `401 COHOST_SESSION_EXPIRED` when `staleIdentity === true` else `403 FORBIDDEN_COHOST_REQUIRED`.
          - If `BAR_GUEST_AUTH_LOCKED` hits an `isCoHostOnly` route → **`403 FORBIDDEN_COHOST_REQUIRED`** (aligned with `CTR-005`, `CTR-007`, `STR-017`).
          - If `BAR_GUEST_AUTH_LOCKED` hits any other route that does not list it → `401 GUEST_PASS_EXPIRED` / `401 GUEST_PASS_REVOKED` (matching `staleGuestPassReason`) or `401 AUTH_REQUIRED`, preserving `hb_identity` and clearing stale `hb_guest_pass`.
          - If `ANONYMOUS` hits a route that does not list it → `401` (`GUEST_PASS_EXPIRED` / `GUEST_PASS_REVOKED` / `COHOST_SESSION_EXPIRED` / `AUTH_REQUIRED` per stale cookie reason).
          - For an accepted browser principal, apply any `rateLimitBucket` that the table above assigns to it (`429` on excess).
          - Under `failureMode: "html_gate_redirect"`, convert `401` responses into a `303 See Other` redirect to `/gate` in `response` (carrying any `Set-Cookie` clear headers and zero Cocktail data); under `"promotion_pairing_screen"`, signal the page to render the zero-data pairing screen.
4. **Server Component Adapter (`src/modules/access/page-auth.ts`):**
   - `authenticatePage(policy: RoutePolicy): Promise<AuthResult>` reads Next.js `headers()` and `cookies()`, builds a `GET` `Request`, and calls `authenticateRequest`.
   - Server Components cannot set cookies during render, so the adapter **discards** `setCookieHeaders`; stale cookies are cleared by the next Route Handler request. `PairingScreen` retries once when its first `POST /api/v1/promotion/pairings` returns `401 DISPLAY_SESSION_*` while that response clears the stale cookie.
   - For `failureMode: "html_gate_redirect"`, a `401` calls Next.js `redirect("/gate")`, which responds `307` during render (tests assert `307`/`303` and zero Cocktail HTML). Every other failure is returned as `ok: false` for the page to render or redirect.

## Acceptance Criteria
- [ ] Requests carrying `Authorization: Bearer` never fall back to `hb_identity`, `hb_guest_pass`, or `hb_display`, and missing `Authorization` headers (`401 AUTH_REQUIRED`) do **not** increment `tok401:<ip>`.
- [ ] Cookie-authenticated `POST`/`PUT`/`PATCH`/`DELETE` requests with mismatched or missing `Origin`/`Referer` fail with `400 BAD_REQUEST` and `details: { reason: "csrf_origin_mismatch" }` (never `403 FORBIDDEN_SCOPE`).
- [ ] Co-Host browser holding both `COHOST_BROWSER` (`hb_identity`) and paired `hb_display` succeeds on Admin, Preview/Settings, Catalog Viewer media, and Export routes (`isPromotionRoute: false`), while `GET /api/v1/promotion/deck` evaluates `hb_display` exclusively (`403 PROMOTION_DISPLAY_REQUIRED` if `hb_display` is absent).
- [ ] Paired household tablet holding `hb_display` alongside an epoch-revoked `hb_guest_pass` or `BAR_GUEST_AUTH_LOCKED` `hb_identity` clears the stale `hb_guest_pass` (preserving `hb_identity` if valid) and authorizes `/api/v1/media/*` as `DISPLAY_SESSION`, surviving House Code rotation (`NFR-003`).
- [ ] Revoked or `> 30d` idle (`COALESCE(last_check_in_at, created_at) > 30d`) sole `hb_display` on a non-Promotion route returns `401 DISPLAY_SESSION_REVOKED` / `DISPLAY_SESSION_EXPIRED` (clearing `hb_display`) **before** `403 FORBIDDEN_SCOPE`; an active sole `hb_display` returns `403 FORBIDDEN_SCOPE` without clearing `hb_display`.
- [ ] Removing an email from `COHOST_ALLOWLIST` or changing `COHOST_SESSION_GENERATION` / `API_TOKEN_GENERATION` rejects `100%` of affected credentials on the very next request (`0` stale requests accepted).
- [ ] PostgreSQL `rate_limit_buckets` lockouts persist across in-process memory reset/restart, fail closed (`503`) on DB error, and in-process LRU evicts cleanly at `10,000` keys.
- [ ] `last_used_at` writes immediately on first use and `<= 1` write per `5 minutes`; `last_check_in_at` writes **only** when `routePolicy.isCheckIn === true` (immediately on `NULL`, then `<= 1` write per `15 minutes`); `last_seen_at` writes `<= 1` write per `15 minutes`.
- [ ] `Idempotency-Key` replays identical payloads within `24h`, returns `409 IDEMPOTENCY_KEY_CONFLICT` on mismatched fingerprint/method/path, executes once for two concurrent requests with one key, replaces an expired row, and omits raw secrets via `sanitizeForCache`.
- [ ] A locked Google guest gets `403 FORBIDDEN_COHOST_REQUIRED` on a Co-Host-only route; a `COHOST_BROWSER` 11th upload within `60s` gets `429`; `peekLruQuota` consumes nothing.
- [ ] `authenticatePage` emits no `Set-Cookie` during render and redirects unauthenticated `html_gate_redirect` pages to `/gate`.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| PostgreSQL unavailable during auth, `access_epoch` lookup, or `rate_limit_buckets` check | Fail closed with `503 SERVICE_UNAVAILABLE` (`retryable: true`) on API/media routes and minimal zero-data unavailable page on HTML routes. |
| Valid `hb_guest_pass` + expired `hb_identity` on `GET /api/v1/cocktails/{id}/reviews` vs. `PUT /api/v1/cocktails/{id}/reviews/me` | Clears stale `hb_identity`; `GET` succeeds as `GUEST_PASS`; `PUT .../reviews/me` returns `401 GOOGLE_AUTH_REQUIRED` while keeping `hb_guest_pass`. |
| `API_TOKEN (admin)` calls any hard-banned route (`/api/v1/tokens*`, `/api/v1/promotion/deck`, `/reviews/me`, `/api/v1/admin/export`, browser-only auth/pairing) | Returns `403 API_TOKEN_ACTION_FORBIDDEN` with structured `details: { reason }`. |
| Non-blocking `last_used_at` / `last_seen_at` / `last_check_in_at` SQL `UPDATE` encounters transient DB error | Logs structured warning with `requestId` and does **not** fail the valid `2xx` request. |
| `Idempotency-Key` header exceeds `128` chars or contains control characters | Returns `400 BAD_REQUEST` before executing route handler. |
| Request hits a route with undeclared or empty `allowedPrincipals` | Default-deny `403 FORBIDDEN_SCOPE` / `403` (zero accidental open routes). |
| `db.transaction()` fails or times out during `BEGIN` *(routed from `STR-002` review `RES-T3`)* | Verify Drizzle ORM's `BEGIN` error handling (`drizzle-orm@0.45.4` ran `BEGIN` outside `try`, leaking the pool client on failure) and upgrade or guard transaction entry so a failed `BEGIN` cannot leak pool connections. |
| Internal/DB schema parsing throws `ZodError`, duplicate cookie header planted, or `rateLimited()` called *(routed from `STR-003` review `SEC-N1`, `SEC-N3`, `COR-N1`)* | Use `safeParse` on internal/DB payloads (never raw `.parse()`, which `toErrorResponse` maps to unlogged `422`); verify first-wins duplicate cookies safely so a planted sibling-subdomain cookie cannot bypass auth; always pass `X-RateLimit-*` headers alongside `rateLimited()` per `ADR-004` §3.2. |
| Drizzle `jsonb` double-parses top-level JSON strings and rejects `NULL` on `idempotency_keys.response_body` *(routed from `STR-006` review `DI-N1`)* | Enforce object bodies (or wrap non-object bodies inside an envelope object) in `withIdempotencyKey<T>` so cached responses never corrupt string values or hit `23502 NOT NULL` violations. |
| Startup `API_TOKEN_GENERATION` reconciliation warns and continues on transient DB error *(routed from `STR-007` review `SEC-N4`)* | Request auth MUST check `deployment_gen === getEnv().API_TOKEN_GENERATION` on every API Token request so fail-closed revocation holds even if startup reconciliation skipped. |

## Verification
- Verified by `VER-002` cases `T11` (zero credential mixing & `tok401:<ip>` strict Bearer-only increment), `T12` (route-aware multi-cookie precedence matrix including Co-Host paired browser & tablet surviving House Code rotation), `T13` (auth-before-scope `401 DISPLAY_SESSION_*` with `COALESCE(last_check_in_at, created_at)` vs. `403 FORBIDDEN_SCOPE` vs. `403 PROMOTION_DISPLAY_REQUIRED`), `T14` (`400 BAD_REQUEST` `csrf_origin_mismatch` & all 3 API Token hard bans), `T15` (per-request `COHOST_ALLOWLIST` removal & `*_GENERATION` kill switches), and `T16` (DB-backed rate limits persisting across restart, LRU `10,000` cap, `5m`/`15m` write throttling, and `24h` `Idempotency-Key` replay/conflict).
