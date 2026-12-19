---
id: ADR-004
type: adr
title: "API Conventions, Error Taxonomy, and Promotion Mode Sync Strategy"
altitude: logical
status: accepted
owner: "@zalmb8"
updated: 2026-12-18
links:
  informed_by: [RFC-001]
---

# ADR-004: API Conventions, Error Taxonomy, and Promotion Mode Sync Strategy

## Context

With Foundations (`NFR-001`–`NFR-004`) and 10,000' Context (`SYS-001`, `ACT-001`–`ACT-003`, `FLW-001`–`FLW-005`) approved, Home Bar's `02-logical/` tier splits into four vertical component streams exposing six internal HTTP contracts (`CTR-002` through `CTR-007`) used by mobile browsers (**Bar Guests** and **Household Co-Hosts**), unattended TV/tablet browsers (**Promotion Mode** via **Promotion Display Sessions**), and non-browser **API Clients** (personal AI agents, CLI scripts, Shortcuts, and home-automation tools via **API Tokens**).

Without a single cross-cutting ADR locking shared wire conventions, error semantics, rate limiting, and display synchronization before Wave 2 begins, individual contracts risk drifting on JSON casing, pagination shapes, error handling, and database write patterns. In particular, this ADR resolves three deferred items from upstream advisory reviews and one foundation resilience guardrail:

- **`REV-004 [D4]`:** API versioning, OpenAPI/schema publication, pagination/filtering, media upload encoding, and **Invite Link** TTL validation (`24h` default, `7 days` maximum per `NFR-001`).
- **`REV-002 [D5]`:** Distinguishing a revoked or idle-expired **Promotion Display Session** (must immediately clear cached slides and return to the unpaired pairing screen per `NFR-003`) from a scope-violation rejection (client bug calling a non-Promotion endpoint must **not** wipe a healthy display).
- **`REV-004 [D3]`:** Per-token and per-IP rate-limit quotas, retry signals, and `last_used` persistence without excessive database write amplification under personal-tier hosting (`NFR-004`).
- **`NFR-003`:** Unattended Promotion Mode background sync (`<= 60s` freshness lag, `>= 8 hour` smart-TV browser stability, Hero Photo preloading, expired **Rolling QR Token** fallback, and the 12-hour offline cache wipe).

## Decision Drivers

- **Zero-Broker Personal Hosting (`NFR-004`):** Every mechanism must run inside a single-household full-stack web monolith backed by a relational database (SQLite or personal-tier Postgres) within `$0–$15/month`, with no Redis, message broker, or separate API gateway required.
- **Strict Privacy & Trust-Boundary Isolation (`NFR-001`, `RFC-001`):** Every route carries `X-Robots-Tag: noindex, nofollow`; no unauthenticated endpoint leaks catalog data or internal admin surfaces; error payloads never leak guest emails, raw credentials, or stack traces; and `API Token` hard bans (token management, Promotion Mode, Review authorship) are unmistakably distinguishable from missing credentials or insufficient scope.
- **First-Class Programmatic Ergonomics (`FLW-005`, `ACT-003`):** Personal AI agents and scripts need a single predictable JSON style, explicit validation errors, machine-readable OpenAPI 3.1 discovery, and deterministic retryability/idempotency rules.
- **Mobile & Media Efficiency (`NFR-002`):** Photo uploads (`<= 10 MB`) must avoid base64 payload inflation, and media delivery must respect `Cache-Control: private` gating.
- **Unattended TV/Tablet Resilience (`NFR-003`, `FLW-003`):** Smart-TV and tablet browsers must run `>= 8 hours` without memory leaks, frozen timers, blank slide transitions, or stale QR codes, surviving flaky Wi-Fi and House Code rotations while wiping immediately on session revocation or 12 hours offline.

## Options Considered

### 1. API Versioning, Serialization, and Schema Discovery

1. **Option A — `/api/v1/` Path Prefix, `camelCase` JSON, Authenticated OpenAPI 3.1 (`GET /api/v1/openapi.json`):**
   - *Pros:* Clear major-version boundary; native `camelCase` alignment with full-stack browser UI, Promotion Mode client, and TypeScript/JSON tooling without translation layers; gating OpenAPI 3.1 behind `API Token (read+) | Co-Host session` gives AI agents full self-discovery while honoring `NFR-001` (zero unauthenticated API surface disclosure).
   - *Cons:* Requires a valid `read`+ API Token or Co-Host session before fetching the schema; snake-case-native CLI tools (e.g., Python scripts) use `camelCase` keys.
2. **Option B — Unversioned `/api/`, `snake_case` JSON, Public `/openapi.json`:**
   - *Pros:* Slightly simpler initial URLs; public OpenAPI requires no auth header to inspect.
   - *Cons:* No clean migration path for breaking changes; forces `snake_case` ↔ `camelCase` mapping in browser/TV clients; publishing `/openapi.json` unauthenticated exposes admin/moderation/House Code endpoint paths to internet scanners and contradicts `NFR-001`'s "`401 Unauthorized` for API routes" rule.

### 2. Invite Link TTL Validation (`REV-004 [D4]`)

1. **Option A — Strict Rejection (`422 Unprocessable Entity` when `ttlSeconds > 604800` or `< 3600`):**
   - *Pros:* Explicit contract; AI agents and Co-Host UIs learn the `NFR-001` `7-day` ceiling immediately rather than assuming a longer requested TTL succeeded.
   - *Cons:* Callers sending out-of-range values must handle a `422` and re-request within bounds.
2. **Option B — Silent Clamping to `7 days`:**
   - *Pros:* Request succeeds even with out-of-range input.
   - *Cons:* Silently violates caller expectations (a host or agent expecting a 14-day link gets a surprise 7-day lockout).

### 3. Rate Limiting & `last_used` Persistence (`REV-004 [D3]`)

1. **Option A — Hybrid Persistence (DB-Backed Auth/Brute-Force Buckets + Bounded In-Process Quotas) and Throttled `last_used_at` / `last_check_in_at` Writes:**
   - *Pros:* Zero Redis or external services (`NFR-004`); container restarts cannot reset House Code or Pairing Code brute-force lockouts; steady-state reads perform zero DB writes for rate limiting and cut `last_used_at` / `last_check_in_at` write volume by `> 95%` (preventing SQLite write-lock contention or personal Postgres IOPS spikes).
   - *Cons:* `last_used_at` lags by up to 5 minutes and `last_check_in_at` lags by up to 15 minutes; steady-state per-token quotas are per-process if ever scaled horizontally beyond one instance.
2. **Option B — Synchronous DB Write on Every Request (Rate-Limit Counters + `last_used_at`):**
   - *Pros:* Exact per-second timestamps and multi-instance counter accuracy.
   - *Cons:* Turns every `GET` request into a write transaction, creating severe write amplification and lock contention on SQLite / hobby Postgres under bursty AI agent queries or multi-TV polling (`NFR-004`).
3. **Option C — Managed Redis Rate-Limit Store:**
   - *Pros:* Atomic distributed counters with native TTLs.
   - *Cons:* Adds recurring cost, operational state, and a new failure mode unjustified at single-household scale (`< 50` guests, `NFR-004`).

### 4. Promotion Mode Sync Transport (`NFR-003`)

1. **Option A — Conditional Periodic HTTP Polling (`30s` + `ETag` → `304 Not Modified`):**
   - *Pros:* Fully stateless server-side (no long-lived socket limits, proxy idle timeouts, or Redis pub/sub needed for restarts); immune to silent socket freezes common in smart-TV browsers (WebOS, Tizen, Silk, iPad Safari) over `>= 8 hour` runs; `30s` interval meets `<= 60s` freshness (`NFR-003`) even across a single dropped poll; `304 Not Modified` keeps idle bandwidth negligible while serving directly as the authoritative **Check-In**.
   - *Cons:* Steady-state propagation lag is up to `30s` (still half the `60s` `NFR-003` ceiling) rather than sub-second.
2. **Option B — Server-Sent Events (SSE) or WebSockets:**
   - *Pros:* Sub-second update delivery.
   - *Cons:* Hobby-tier reverse proxies and smart-TV browsers routinely kill or silently stall long-lived connections, forcing a polling fallback anyway; requires an in-memory/broker pub/sub fan-out layer and increases server connection pressure during restarts.

## Decision

We adopt **Option A across all four decision areas**: versioned `/api/v1/` `camelCase` JSON conventions with authenticated OpenAPI 3.1 discovery, strict `422` Invite Link TTL validation, a standardized JSON error envelope resolving `REV-002 [D5]`, zero-broker hybrid rate limiting with throttled `last_used` persistence (`REV-004 [D3]`), and `30s` conditional HTTP polling (`ETag` / `304`) with bounded browser caching and strict 12-hour offline wipe enforcement (`NFR-003`).

---

### 1. Shared HTTP API Conventions & Programmatic Ergonomics (`REV-004 [D4]`)

#### 1.1 URL Prefix, Versioning, and Privacy Headers
- **Base prefix:** All programmatic and first-party JSON/media API endpoints live under **`/api/v1/`** (e.g., `/api/v1/cocktails`, `/api/v1/ingredients`, `/api/v1/promotion/deck`, `/api/v1/auth/...`). Browser HTML pages, `/robots.txt`, OAuth callbacks, and auto-unlock redirect routes (which set `HttpOnly` Guest Pass cookies and strip entry tokens from the URL per `NFR-001`) remain outside `/api/v1/`.
- **Versioning policy:** Path-prefix major versioning. Adding optional request fields, new response fields, or new endpoints is non-breaking within `v1` (clients MUST ignore unknown JSON fields). Breaking changes require `/api/v2/`.
- **Mandatory headers:**
  - Every HTTP response (HTML, API, OpenAPI, and media) includes **`X-Robots-Tag: noindex, nofollow`** (`NFR-001`).
  - Every API response includes **`X-Request-Id`** matching the server-generated correlation ID.
  - Authenticated JSON API responses default to **`Cache-Control: no-store`** and **`Vary: Authorization, Cookie`**. Conditional polling endpoints (e.g., Promotion Deck) use **`Cache-Control: private, no-cache`** with an `ETag`. Gated media delivery uses **`Cache-Control: private`** per `NFR-002` and `ADR-003`.

#### 1.2 JSON Naming, Identifiers, and Timestamps
- **Casing:** Standardized strictly to **`camelCase`** across all JSON request/response bodies and query parameter names (e.g., `isMakeable`, `heroPhotoId`, `inStock`, `lastUsedAt`, `expiresAt`, `ttlSeconds`).
- **Identifiers:** Resource IDs are opaque, URL-safe strings (e.g., UUIDv7 or ULID; exact generator locked in `ADR-001`/`DOM`s), never exposed as sequential bare integers.
- **Timestamps:** ISO-8601 UTC strings ending in `Z` (`YYYY-MM-DDTHH:MM:SSZ`, e.g., `2026-12-14T20:15:00Z`).
- **Nullability:** Documented optional scalar fields serialize explicitly as `null` when unset (`pinnedBottleId: null`, `lastUsedAt: null`); empty collections serialize as `[]`.
- **Payload shapes:** Single-resource endpoints return the resource JSON object directly (no `{ "data": ... }` wrapper). Collection endpoints return `{ "items": [...], "pagination": { ... } }`.

#### 1.3 Pagination, Filtering, and Sorting
- **Standard list query parameters:**
  - `limit`: integer, default `50`, range `1–100`. Values outside `1–100` or non-integers are rejected (`400`/`422`), never silently clamped.
  - `offset`: integer, default `0`, minimum `0`. Negative or non-integer values are rejected (`400`/`422`).
  - `q`: trimmed free-text search string (maximum `200` characters); resource-specific matching semantics (including brand-name matching for `REV-002 [D3]`) are defined in each `CTR`.
  - `sort`: allowlisted field name (`name` ascending, `-updatedAt` descending); unknown sort keys return `422 VALIDATION_ERROR`.
  - Multi-value filters use repeated query parameters (OpenAPI `style: form, explode: true`, e.g., `?tag=citrus&tag=refreshing`).
- **Standard list response envelope:**

```json
{
  "items": [],
  "pagination": {
    "limit": 50,
    "offset": 0,
    "total": 0,
    "hasMore": false
  }
}
```

#### 1.4 Media Upload Encoding
- Cocktail Photo uploads (`FLW-001`, `FLW-005`) use **`multipart/form-data`** on dedicated photo sub-resource endpoints (e.g., `POST /api/v1/cocktails/{cocktailId}/photos`) rather than base64-encoded JSON, avoiding ~33% payload overhead and JSON-parser memory spikes on `<= 10 MB` uploads (`NFR-002`, `NFR-004`).
- Standard multipart parts: `file` (required binary image part validated by magic bytes + MIME allowlist per `NFR-002` and `ADR-003`), optional `isHero` (`"true"` / `"false"`), and optional `displayOrder` (integer).
- Uploads exceeding the `10 MB` cap fail with `413 PAYLOAD_TOO_LARGE`; unsupported MIME types fail with `415 UNSUPPORTED_MEDIA_TYPE`; corrupt/unreadable image payloads fail with `422 VALIDATION_ERROR`.

#### 1.5 OpenAPI 3.1 Schema Publication
- Home Bar serves a machine-readable **OpenAPI 3.1.0** specification at **`GET /api/v1/openapi.json`**, generated from or validated against the server's route schemas in CI so it cannot drift from live contracts.
- **Access policy (`NFR-001`):** `GET /api/v1/openapi.json` is **gated**—it requires either a valid **API Token** (any scope: `read`, `write`, or `admin`) or an authenticated **Household Co-Host** browser session. Unauthenticated requests receive `401 AUTH_REQUIRED`, Bar Guests receive `403 FORBIDDEN_COHOST_REQUIRED`, valid Promotion Display Sessions receive `403 FORBIDDEN_SCOPE` (never wiping the display), and every response carries `X-Robots-Tag: noindex, nofollow` and `Cache-Control: private, no-cache`.
- The schema contains strictly static interface definitions (endpoints, `camelCase` schemas, security schemes, scope requirements, error codes, and hard-blocked API Token notes)—never live household data or secrets.

#### 1.6 Invite Link TTL Validation Rule (`REV-004 [D4]`)
- Invite Link creation (`CTR-002`) accepts an optional integer **`ttlSeconds`** defaulting to **`86400`** (`24 hours`), with allowed range **`3600` to `604800`** (`1 hour` to `7 days`, matching `NFR-001` and `ADR-002`).
- **Strict rejection (no clamping):** Any request with `ttlSeconds < 3600` or `ttlSeconds > 604800` MUST be rejected with **`422 Unprocessable Entity`** (`code: "VALIDATION_ERROR"`) and structured `details.fields` reporting `min: 3600` and `max: 604800`.

#### 1.7 HTTP Method Semantics, Idempotency, and Retryability
- **`GET` / `HEAD`:** Safe and idempotent (aside from throttled `last_used_at` / `last_check_in_at` metadata updates).
- **`PUT`:** Full resource replacement or idempotent state assignment (e.g., upserting a user's single Review on a Cocktail per `conceptual-domain.md` Rule 3, replacing Promotion Mode Settings, setting an explicit `inStock` boolean).
- **`PATCH`:** Partial field updates with JSON merge semantics; idempotent for absolute field assignments.
- **`DELETE`:**
  - **Display & token revocation (`FLW-004`, `FLW-005`):** Revoking an individual **Promotion Display Session** or **API Token** (or invoking revoke-all) is **idempotent**. If the target ID exists and is already revoked, the server returns `200 OK` (with `{ "id": "...", "status": "revoked", "alreadyRevoked": true }`) rather than failing; only a nonexistent ID returns `404 NOT_FOUND`.
  - **Hard deletion of domain entities** (Cocktail, Photo, Ingredient, Bottle, Review): returns `204 No Content` (or `200 OK` with deletion summary) on first deletion; subsequent calls for the removed ID return `404 NOT_FOUND`.
- **Optional `Idempotency-Key` header on mutating `POST` routes:** Non-idempotent `POST` endpoints (creating Cocktails, uploading Photos, generating Invite Links, rotating House Code, approving Pairing Codes) MAY accept an optional `Idempotency-Key` header (opaque string, `<= 128` ASCII characters). When present, the server caches `(actorKey, idempotencyKey, method, path, requestSha256, statusCode, responseBody, expiresAt)` in a lightweight relational table for `24 hours` (pruned opportunistically). Replaying the same key with an identical payload returns the cached response; reusing the same key with a different payload returns `409 IDEMPOTENCY_KEY_CONFLICT`.
- **Retryability rule:** Automated clients retry **only** when `error.retryable === true` (`429`, `500`, `503`, `504`), honoring `Retry-After` on `429`. Clients MUST NOT blindly retry `retryable: false` responses (`400`, `401`, `403`, `404`, `409`, `413`, `415`, `422`).

---

### 2. Standard Error Envelope & Machine-Readable Error Taxonomy (`REV-002 [D5]`)

#### 2.1 Standard JSON Error Envelope
Every non-2xx response under `/api/v1/*` (and gated media error responses) returns `Content-Type: application/json; charset=utf-8` with this exact structure:

```json
{
  "error": {
    "code": "DISPLAY_SESSION_REVOKED",
    "message": "This Promotion Display Session has been revoked. Re-pair the display to continue.",
    "retryable": false,
    "requestId": "req_01JFK7Q8Z3M6X9N2P4R5T6V7W8",
    "details": null
  }
}
```

- `error.code`: Stable `UPPER_SNAKE_CASE` enum string. Clients MUST branch on `error.code` (never parse `error.message`).
- `error.message`: Concise human-readable explanation safe for logs and UIs; MUST NEVER include stack traces, SQL fragments, House Codes, raw tokens, or guest emails (`NFR-001`).
- `error.retryable`: Boolean (`true` only for `429`, `500`, `503`, `504`).
- `error.requestId`: Matches the `X-Request-Id` response header for log correlation.
- `error.details`: `null` or a structured JSON object for machine-actionable context (e.g., `fields` array for `VALIDATION_ERROR`, `retryAfterSeconds` and `bucket` for `RATE_LIMITED`, `requiredScope` and `actualScope` for `API_TOKEN_INSUFFICIENT_SCOPE`, `reason` for `API_TOKEN_ACTION_FORBIDDEN`, `referencingCocktails` count for `REFERENCE_CONFLICT`).

#### 2.2 Resolution of `REV-002 [D5]`: Promotion Display Session Invalid vs. Scope Violation
To guarantee that a revoked or idle-expired display immediately wipes cached slides (`NFR-003`) while a client bug calling a non-Promotion endpoint never wipes a healthy TV or tablet, Home Bar enforces two strict invariants:

1. **Server evaluation order invariant:** On every request presenting a **Promotion Display Session** credential, the server MUST validate session authenticity, revocation status, and 30-day idle expiry **first** (emitting `401` on failure) **before** evaluating endpoint authorization/scope (emitting `403` only for an active, valid display session).
2. **Unambiguous status + code separation and client action contract:**

| Condition | HTTP Status | `error.code` | Promotion Display Client Action (`CMP-004` / `CTR-006`) |
| :--- | :---: | :--- | :--- |
| Display session explicitly revoked (individual or revoke-all) | `401` | `DISPLAY_SESSION_REVOKED` | **MUST immediately wipe** cached deck, Rolling QR Tokens, and cached Hero Photos from memory + `IndexedDB` + Cache API, and render the unpaired Pairing Code screen (`NFR-001`, `NFR-003`). |
| Display session idle-expired (`> 30 days` without check-in) | `401` | `DISPLAY_SESSION_EXPIRED` | **MUST immediately wipe** all cached data/media and render the unpaired Pairing Code screen (`NFR-001`, `NFR-003`). |
| Missing, malformed, or unknown display session on a Promotion endpoint | `401` | `DISPLAY_SESSION_INVALID` | **MUST immediately wipe** any stale local cache and render the unpaired Pairing Code screen. |
| Active, valid display session calls a non-Promotion endpoint (client bug) | `403` | `FORBIDDEN_SCOPE` | **MUST NOT wipe** cached slides or unpair; log diagnostic warning and keep rotating normally (`REV-002 [D5]`). |
| Network drop, timeout, `429`, or `5xx` during check-in | `429`/`5xx`/net | `RATE_LIMITED` / `5xx` | **MUST NOT wipe** cached slides (until the 12-hour offline cutoff); retry silently with bounded backoff (`NFR-003`). |

#### 2.3 Canonical Error Code Taxonomy

| HTTP Status | `error.code` | `retryable` | When Returned & `details` Shape |
| :---: | :--- | :---: | :--- |
| `400` | `BAD_REQUEST` | `false` | Malformed JSON body, missing multipart boundary/file part, or unparseable query parameter syntax. |
| `401` | `AUTH_REQUIRED` | `false` | No valid credential presented on a gated API or media route (`NFR-001`). |
| `401` | `GUEST_PASS_EXPIRED` | `false` | Guest Pass cookie exceeded its 24-hour TTL (`NFR-001`). |
| `401` | `GUEST_PASS_REVOKED` | `false` | Guest Pass cookie invalidated by a House Code rotation (access epoch mismatch). |
| `401` | `COHOST_SESSION_EXPIRED` | `false` | Co-Host session exceeded its bounded max lifetime or was invalidated by deployment-level sign-out-all (`NFR-001`, `ADR-002`). |
| `401` | `GOOGLE_AUTH_REQUIRED` | `false` | Action requires Google-authenticated identity in addition to Guest Access (e.g., Review write by an anonymous Guest Pass holder, `NFR-001`). |
| `401` | `DISPLAY_SESSION_INVALID` | `false` | Missing, malformed, or unknown Promotion Display Session on a Promotion Mode endpoint (`REV-002 [D5]`). |
| `401` | `DISPLAY_SESSION_REVOKED` | `false` | Promotion Display Session revoked individually or via revoke-all (`REV-002 [D5]`). |
| `401` | `DISPLAY_SESSION_EXPIRED` | `false` | Promotion Display Session idle-expired after 30 days without a check-in (`REV-002 [D5]`). |
| `401` | `API_TOKEN_INVALID` | `false` | Missing, malformed, or unrecognized `API Token` credential (`NFR-001`). |
| `401` | `API_TOKEN_EXPIRED` | `false` | `API Token` exceeded its bounded expiry timestamp (`NFR-001`). |
| `401` | `API_TOKEN_REVOKED` | `false` | `API Token` revoked individually, via in-app revoke-all, or via the deployment-level revoke-all kill switch (`NFR-001`). |
| `401` | `HOUSE_CODE_INVALID` | `false` | Submitted House Code does not match the active household House Code. |
| `401` | `ENTRY_TOKEN_INVALID` | `false` | Rolling QR Token or Invite Link is malformed, expired, epoch-mismatched, or minted by a revoked display. |
| `401` | `PAIRING_CODE_INVALID` | `false` | Display Pairing Code is unrecognized, already used, or expired (`> 10 minutes`). |
| `403` | `FORBIDDEN_COHOST_REQUIRED` | `false` | Authenticated non-allowlisted Google user (or account removed from deployment allowlist) attempted a Co-Host action (`NFR-001`). |
| `403` | `FORBIDDEN_NOT_OWNER` | `false` | Non-Co-Host user attempted to edit or delete another user's Review (`NFR-001`). |
| `403` | `FORBIDDEN_SCOPE` | `false` | Valid Promotion Display Session called a non-Promotion endpoint (`REV-002 [D5]`; must not wipe display). |
| `403` | `PROMOTION_DISPLAY_REQUIRED` | `false` | Guest Pass or Co-Host browser session attempted to render Promotion Mode or mint Rolling QR Tokens (`NFR-001`). |
| `403` | `API_TOKEN_INSUFFICIENT_SCOPE` | `false` | Valid `API Token` lacks required scope (`read` calling `write`/`admin`, or `read`/`write` calling `admin`-only operational reads/mutations). `details: { requiredScope, actualScope }`. |
| `403` | `API_TOKEN_ACTION_FORBIDDEN` | `false` | Any `API Token` (including `admin`) attempted a hard-blocked action (`NFR-001`, `RFC-001`): API Token management (`create`/`list`/`revoke`), Promotion Mode / Rolling QR minting, Review authorship (`create`/`edit`/`self-delete`), or allowlist modification. `details: { reason }`. |
| `404` | `NOT_FOUND` | `false` | Target resource ID does not exist (never returned in place of `401` on unauthenticated gated routes). |
| `409` | `REFERENCE_CONFLICT` | `false` | Cannot delete a Canonical Ingredient or pinned Stocked Bottle still referenced by existing Cocktails (`FLW-001`, `FLW-005`). `details: { referencingCocktails }`. |
| `409` | `DUPLICATE_RESOURCE` | `false` | Uniqueness constraint violation (e.g., duplicate Canonical Ingredient name or Stocked Bottle name under the same ingredient). |
| `409` | `IDEMPOTENCY_KEY_CONFLICT` | `false` | Reused `Idempotency-Key` with a different request payload. |
| `409` | `CONFIRMATION_REQUIRED` | `false` | Destructive `admin` API mutation omitted a required confirmation parameter (`REV-004 [D6]`, exact parameter defined in `CTR-002`/`CTR-004`). |
| `413` | `PAYLOAD_TOO_LARGE` | `false` | Uploaded Cocktail Photo exceeds configured size cap (default `10 MB`, `NFR-002`). |
| `415` | `UNSUPPORTED_MEDIA_TYPE` | `false` | Unsupported `Content-Type` header or disallowed uploaded image MIME type (`NFR-002`). |
| `422` | `VALIDATION_ERROR` | `false` | Syntactically valid input failed domain/schema rules (e.g., Invite Link `ttlSeconds > 604800` per `REV-004 [D4]`, rating outside `1.0–5.0` or not `0.5`-step, pinned bottle mismatched to Canonical Ingredient, corrupt image). `details: { fields: [...] }`. |
| `429` | `RATE_LIMITED` | `true` | Rate-limit quota exceeded. Always paired with HTTP `Retry-After` header and `details: { retryAfterSeconds, bucket }`. |
| `500` | `INTERNAL_ERROR` | `true` | Unexpected server failure (internal details logged with `requestId`, never exposed to client). |
| `503` | `SERVICE_UNAVAILABLE` | `true` | Transient database, media storage, or Google OIDC (`EXT-001`) unavailability. |
| `504` | `GATEWAY_TIMEOUT` | `true` | Downstream operation timed out before completion. |

---

### 3. Rate Limiting & `last_used` Write-Amplification Strategy (`REV-004 [D3]`, `NFR-001`, `NFR-004`)

#### 3.1 Zero-Broker Hybrid Rate-Limiting Architecture
Home Bar uses **no Redis or external broker** (`NFR-004`). Rate limiting splits cleanly by persistence requirement:

- **Security-critical brute-force buckets (DB-backed):** Stored in a tiny relational table `rate_limit_buckets (bucket_key PRIMARY KEY, count INTEGER, window_start TIMESTAMP, blocked_until TIMESTAMP)` updated **only on failed authentication/pairing attempts** (and Pairing Code creation). Because failures are infrequent, write overhead is negligible while container restarts or cold starts can never reset House Code or Pairing Code lockouts. Expired rows are pruned opportunistically during writes.
- **Steady-state authenticated quotas (bounded in-process token bucket):** Enforced via an in-process LRU-bounded map (maximum `10,000` active keys) keyed by `apiTokenId`, `displaySessionId`, or `sessionId`. Happy-path reads perform **zero database writes**.
- **Trusted client IP extraction:** The server extracts client IP exclusively from the deployment platform's trusted proxy header (configured via deployment config in `ADR-001`), never trusting arbitrary client-supplied `X-Forwarded-For` values.

#### 3.2 Concrete Personal-Tier Quotas

| Surface / Bucket | Keying | Quota | Backing Store | Rationale |
| :--- | :--- | :--- | :--- | :--- |
| Manual House Code failures (`POST /api/v1/auth/house-code`) | Client IP | `<= 10` failed attempts / `15 min` | Relational DB | Directly enforces `NFR-001` brute-force threshold across restarts. |
| Display Pairing Code approval failures (`POST /api/v1/promotion/pairings/approve`) | Caller ID **and** Client IP | `<= 10` failed attempts / `15 min` | Relational DB | Protects short-lived (`<= 10m`) Pairing Codes against guessing (`NFR-001`). |
| Unpaired Display Pairing Code generation (`POST /api/v1/promotion/pairings`) | Client IP | `<= 10` requests / `15 min` | Relational DB | Prevents unauthenticated pairing-table flooding. |
| Entry token redemption failures (Rolling QR / Invite Link) | Client IP | `<= 30` failed attempts / `15 min` | Relational DB | Blocks probing while tolerating multiple party guests behind one household NAT IP. |
| Invalid / malformed / revoked API Token attempts (`401`) | Client IP | `<= 20` failed attempts / `15 min` | Relational DB | Blocks credential scanning (`REV-004 [D3]`). |
| Authenticated API Client reads (`GET`/`HEAD`) | `apiTokenId` | `120` req / `min` (burst `30`) | In-process | Generous for AI agents and scripts; protects single-node CPU/DB. |
| Authenticated API Client mutations (`POST`/`PUT`/`PATCH`/`DELETE`) | `apiTokenId` | `30` req / `min` (burst `10`) | In-process | Supports batch recipe bootstrapping without saturating SQLite/hobby Postgres. |
| Cocktail Photo uploads (`POST .../photos`) | `apiTokenId` or Co-Host ID | `10` uploads / `min` | In-process | Bounds concurrent image resizing/derivative CPU & RAM spikes (`NFR-002`, `NFR-004`). |
| Promotion Display Check-In (`GET /api/v1/promotion/deck`) | `displaySessionId` | `10` req / `min` | In-process | Normal polling is `2/min`; allows reload/recovery headroom while capping runaway loops. |

- **Response headers:** Every `429 RATE_LIMITED` response MUST return **`Retry-After: <integer seconds>`** plus `X-RateLimit-Limit`, `X-RateLimit-Remaining: 0`, and `X-RateLimit-Reset` (Unix epoch seconds). Successful programmatic API responses (`2xx`) also include `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset` so AI agents can self-pace cleanly.

#### 3.3 `last_used_at` and `last_check_in_at` Write-Amplification Throttling (`REV-004 [D3]`)
To prevent read-heavy programmatic API traffic or continuous 30-second TV polling from causing write amplification on SQLite or personal-tier Postgres (`NFR-004`):

- **API Token `last_used_at` (5-minute throttle):**
  - The server tracks `lastPersistedAt` per active `apiTokenId` in an in-process map (`< 100` entries at household scale).
  - On each authenticated API Token request, the server writes `api_tokens.last_used_at` **immediately on first use** (`last_used_at IS NULL`), and thereafter **at most once every `5 minutes` (`300 seconds`) per token**.
  - The database update uses a restart-safe conditional guard (`WHERE id = :id AND (last_used_at IS NULL OR last_used_at < :nowMinus5m)`) executed as a non-blocking post-auth best-effort update so transient DB write-lock contention never fails an otherwise valid read request.
  - This caps token tracking at `<= 12` writes/hour per active token while keeping `FLW-004`'s Co-Host audit view accurate to within 5 minutes.
- **Promotion Display Session `last_check_in_at` (15-minute throttle):**
  - Displays poll every `30 seconds` (`2,880` requests/day/screen). Because idle expiry is `30 days` (`NFR-001`) and offline cutoff is `12 hours` (`NFR-003`), the server persists `promotion_display_sessions.last_check_in_at` immediately on first check-in after pairing and thereafter **at most once every `15 minutes` (`900 seconds`)** using the same conditional `WHERE` guard—reducing display writes by `30x` (`<= 96` writes/day per screen).
- **Zero-delay revocation invariant:** Revocation and expiry checks NEVER rely on throttled timestamps; every request validates active session/token status against authoritative state (or immediately invalidated cache on revoke), preserving `0` accepted requests after revocation (`NFR-001`).

---

### 4. Promotion Mode Sync, Preloading & Offline Resilience Strategy (`NFR-003`)

#### 4.1 Conditional Polling Protocol (`GET /api/v1/promotion/deck`)
- **Interval:** Paired Promotion Mode displays poll `GET /api/v1/promotion/deck` every **`30 seconds`** (with `±3 seconds` random jitter), guaranteeing inventory toggles, pin/exclude overrides, Review moderation, and House Code rotations propagate well within `<= 60 seconds` (`NFR-003`) even if one poll drops.
- **Strong `ETag` & `304 Not Modified`:**
  - The client sends `If-None-Match: "<lastETag>"`.
  - The server computes `ETag` deterministically from the assembled Promotion Deck (ordered eligible slide IDs, Hero Photo derivative versions, aggregate ratings, eligible High-Rater Comments, Promotion Mode rotation settings, active `accessEpoch`, and current Rolling QR Token rotation bucket).
  - When unchanged, the server responds with **`304 Not Modified`** (empty body). Both `200 OK` and `304 Not Modified` count as a successful **Check-In** and reset the client's offline timer.
- **Rolling QR Token refresh cadence & TV clock-drift protection:**
  - Using `ADR-002`'s concrete **`45-minute` (`2700s`) Rolling QR Token TTL** (within `NFR-001`/`NFR-003`'s `30–60 minute` band), the server rotates a display's Rolling QR Token bucket once remaining TTL drops below **50%** (`~22.5 minutes`, keeping active slides well-buffered across brief Wi-Fi drops), and rotates **immediately** whenever `accessEpoch` increments from a House Code rotation (`NFR-003`).
  - Every `200 OK` deck response includes both **`serverTime`** and **`qrTokenExpiresAt`** (ISO-8601 UTC). The display client computes `remainingMs = Date.parse(qrTokenExpiresAt) - Date.parse(serverTime)` at check-in and tracks expiry using a **monotonic elapsed clock** (`performance.now()`, anchored against persisted `lastSuccessfulCheckInAt` across browser reloads), preventing broken QR expiry logic on smart TVs with drifted system clocks.

#### 4.2 Bounded Exponential Backoff on Transient Failures
- Each poll uses a **`10-second` request timeout** (`AbortController`).
- On network errors, timeouts, `429 RATE_LIMITED`, or `5xx` responses, the client displays **zero blocking error modals**, keeps rotating the last known good Promotion Deck, and backs off on the sequence **`15s → 30s → 60s → 120s`** (capped at **`120 seconds`**, `±15%` jitter; honoring `Retry-After` if greater than the current backoff step).
- On the next `200` or `304` response, backoff immediately resets to `30s` and any subtle reconnecting indicator clears.
- On `401` (`DISPLAY_SESSION_REVOKED`, `DISPLAY_SESSION_EXPIRED`, `DISPLAY_SESSION_INVALID`), backoff stops immediately and the client runs the full cache wipe + Pairing Code screen transition (Section 2.2).

#### 4.3 Expired Rolling QR Token Replacement (`NFR-003`)
- On every slide transition and a lightweight `5-second` local watchdog check, the display evaluates remaining Rolling QR Token validity with a **`60-second` safety buffer** prior to `qrTokenExpiresAt`.
- Once expired (or within the 60-second safety margin while unable to check in), the client **stops rendering the QR code** (`0` expired QR codes shown per `NFR-003`) and substitutes a clean fallback prompt (e.g., `"Ask a host for the House Code"`) plus a subtle `"Reconnecting..."` indicator while slides keep rotating. Live QR codes return automatically on the next successful check-in.

#### 4.4 Browser Storage & 12-Hour Offline Cache Wipe (`NFR-003`)
- **Storage layout (keeping session credentials isolated):**
  - The **Promotion Display Session** credential itself lives strictly in an `HttpOnly`, `Secure` cookie (`ADR-002`)—never in `localStorage` or `IndexedDB`.
  - **`IndexedDB` (`homebar_promo_cache`):** Stores the last known good Promotion Deck JSON, its `ETag`, `lastSuccessfulCheckInAt`, and `qrTokenRemainingAtCheckInMs`.
  - **Cache API (`homebar-promo-media-v1`):** Stores gated Hero Photo display derivative responses (`<= 600 KB` each per `NFR-002`) keyed by immutable derivative URL/version (`ADR-003`) for smooth offline rotation.
- **12-hour offline cutoff enforcement:**
  - On **cold page boot** (before rendering any cached slide), on every failed poll, and on the `5-second` watchdog tick, the client checks `elapsedSinceLastCheckIn >= 12 hours (43,200,000 ms)`.
  - Once `>= 12 hours` elapse without a successful check-in, the client **immediately clears** `homebar_promo_cache` (`IndexedDB`), deletes `homebar-promo-media-v1` (Cache API), drops all in-memory deck state, revokes active `ObjectURL`s, and renders a clean standby `"Reconnecting..."` screen with **zero Cocktail data** (`NFR-003`).
  - Background polling continues at the `120s` capped backoff: if connectivity returns with a valid session (`200 OK`), the cache repopulates and normal rotation resumes; if the session was revoked or idle-expired (`401 DISPLAY_SESSION_*`), the screen transitions directly to the unpaired Pairing Code screen (`FLW-003`).
  - Revocation (`401 DISPLAY_SESSION_*`) invokes the exact same wipe routine before rendering the pairing screen.

#### 4.5 Hero Photo Preloading & `>= 8 Hour` Memory-Leak Prevention (`NFR-003`)
- **Preloading:** While rendering slide `N`, the display client fetches slide `N+1`'s Hero Photo display variant from `homebar-promo-media-v1` (or the authenticated media route on cache miss), creates a temporary `Blob` `ObjectURL`, and awaits `img.decode()` prior to transitioning—eliminating blank frames or flash-of-unloaded-image (`NFR-003`).
- **Bounded memory & DOM hygiene:**
  - **Active `ObjectURL` ceiling (`<= 2`):** Only the currently visible slide and the preloaded next slide hold live `ObjectURL`s. After the transition completes, the retired slide's `ObjectURL` is immediately freed via `URL.revokeObjectURL(...)`.
  - **Bounded Cache API eviction:** On every `200 OK` deck update, the client diffs the new eligible Hero Photo URL set against `homebar-promo-media-v1` and deletes every entry no longer in the deck (with a hard ceiling of `100` cached entries ≈ `<= 60 MB`).
  - **Fixed 2-slot DOM buffer & chained timers:** Slides render into two recycled DOM containers (active + incoming). Both slide rotation and background polling use **chained `setTimeout`** handles (never unguarded overlapping `setInterval` timers) cleaned up via explicit cancellation and `AbortController` so timers cannot stack or freeze over `>= 8 hour` unattended sessions.
  - **Clean deck swap:** Updated decks stage into `pendingDeck` and apply at the next slide transition—except when the currently displayed Cocktail is no longer eligible (out of stock, excluded, deleted, or zero photos) or one of its displayed High-Rater Comments was hidden/deleted, in which case the display advances immediately so moderated/unavailable items vanish within `<= 60s` (`NFR-003`).

## Consequences

- **Positive:**
  - All six Wave 2 internal contracts (`CTR-002`–`CTR-007`) inherit one consistent `/api/v1/` `camelCase` wire standard, pagination envelope, error taxonomy, and idempotency model.
  - `REV-002 [D5]` is permanently closed: `401 DISPLAY_SESSION_*` (wipe + re-pair) and `403 FORBIDDEN_SCOPE` (log bug, keep rotating) cannot be conflated, enforced by server auth-before-scope evaluation order.
  - `REV-004 [D3]` and `[D4]` are resolved without Redis, message brokers, or write-heavy DB contention, staying comfortably inside `NFR-004`'s `$0–$15/month` personal hosting budget.
  - Smart-TV and tablet Promotion Mode displays stay resilient over `>= 8 hour` unattended sessions with deterministic memory bounds, zero expired QR codes, and strict 12-hour offline cache clearing (`NFR-003`).
- **Negative / Trade-offs:**
  - `last_used_at` (5-minute window) and `last_check_in_at` (15-minute window) are slightly coarse rather than per-second exact—an intentional trade-off to eliminate write amplification on SQLite/hobby Postgres.
  - Promotion Mode updates propagate in `<= 30s` nominal (`<= 60s` worst-case single dropped poll) rather than sub-second via SSE/WebSockets.
  - Gating `GET /api/v1/openapi.json` means developers and AI agents must supply a `read`+ API Token (or Co-Host cookie) before downloading the live OpenAPI spec.
  - Strict `422` rejection on Invite Link `ttlSeconds > 604800` requires callers to respect the 7-day ceiling instead of relying on silent clamping.
- **Follow-up Actions:**
  - **Wave 2 `governed_by: [ADR-004]` adoption:** Add `governed_by: [ADR-004]` to `CMP-001`, `CMP-002`, `CMP-003`, `CMP-004`, `CMP-005`, and all internal API contracts `CTR-002`, `CTR-003`, `CTR-004`, `CTR-005`, `CTR-006`, and `CTR-007`. (`CTR-001` models external Google OIDC and is governed by `ADR-002`.)
  - **Cross-ADR alignment before Wave 1 acceptance:**
    - Reconcile with **`ADR-001`** on the relational DB engine (confirming `rate_limit_buckets`, `idempotency_keys`, and conditional timestamp updates fit cleanly on SQLite/Postgres) and trusted reverse-proxy IP header configuration. If `ADR-001` chooses ephemeral serverless compute instead of a persistent container/process, move steady-state API quotas into `rate_limit_buckets` as well (the conditional `WHERE` on `last_used_at`/`last_check_in_at` is already restart-safe).
    - Reconcile with **`ADR-002`** on exact `Authorization: Bearer` API Token header syntax, Rolling QR Token exact TTL within `30–60 minutes`, and `HttpOnly` Promotion Display Session cookie flags referenced here.
    - Reconcile with **`ADR-003`** on immutable Hero Photo derivative URL/version keys (used by `homebar-promo-media-v1` Cache API diffing) and exact upload MIME/magic-byte validation rules.
  - **Remaining `REV-004 [D6]` contract follow-up:** `CTR-002` (House Code rotation) and `CTR-004` (Cocktail deletion) specify exact confirmation parameters returning `409 CONFIRMATION_REQUIRED` when omitted.
