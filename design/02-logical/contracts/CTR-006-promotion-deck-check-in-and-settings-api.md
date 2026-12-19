---
id: CTR-006
type: ctr
title: "Promotion Deck, Check-In, and Settings API"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CTR-006: Promotion Deck, Check-In, and Settings API

## Overview

`CTR-006` defines the `/api/v1/promotion/*` HTTP JSON interface exposed by `CMP-004` (*Promotion Mode Engine and Display Client*) for:

1. **Unattended Display Check-In & Promotion Deck Delivery (`GET /api/v1/promotion/deck`):** Conditional `ETag` / `304 Not Modified` polling exclusively for paired **Promotion Display Sessions** (`hb_display`), minting `45-minute` **Rolling QR Tokens** (`ADR-002`, `ADR-004`, `NFR-003`).
2. **Co-Host Live Deck Preview (`GET /api/v1/promotion/preview`):** Read-only preview of eligible slide order and ineligible pinned warnings exclusively for authenticated **Household Co-Host** browser sessions, with **zero** Rolling QR Tokens minted (`FLW-004`, `NFR-001`).
3. **Promotion Mode Settings Management (`GET` / `PUT /api/v1/promotion/settings`):** Reading and replacing household pin/exclude overrides and rotation defaults for **Household Co-Hosts** and authorized **API Clients** (`read`+ to read, `write`+ to update per `RFC-001` / `FLW-005`).

All endpoints adhere strictly to `ADR-004` (`/api/v1/` path versioning, `camelCase` JSON, ISO-8601 UTC `Z` timestamps, standard JSON error envelope, `X-Request-Id`, and `X-Robots-Tag: noindex, nofollow`).

## Interface Definition

- **Protocol:** HTTPS/TLS REST JSON (`application/json; charset=utf-8`), single-origin with the Home Bar monolith (`ADR-001`).
- **Global Response Headers:** `X-Robots-Tag: noindex, nofollow`, `X-Request-Id: <req-id>`. Programmatic `API Token` `2xx` and `429` responses also include `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset` (`ADR-004`).

### Operations & Authorization Matrix

| Operation | Allowed Credentials | Caching & Headers | Rate Limit Bucket (`ADR-004`) |
| :--- | :--- | :--- | :--- |
| `GET /api/v1/promotion/deck` | **`DISPLAY_SESSION` (`hb_display`) ONLY** | `Cache-Control: private, no-cache`, `Vary: Cookie`, strong `ETag`; supports `If-None-Match` → `304 Not Modified` | `10 req / min` per `displaySessionId` (in-process token bucket) |
| `GET /api/v1/promotion/preview` | **`COHOST_BROWSER` (`hb_identity` + allowlist) ONLY** | `Cache-Control: no-store`, `Vary: Cookie` | Standard Co-Host session protection |
| `GET /api/v1/promotion/settings` | **`COHOST_BROWSER`** OR **`API Token` (`read` \| `write` \| `admin`)** | `Cache-Control: no-store`, `Vary: Authorization, Cookie` | `120 req / min` (burst `30`) per `apiTokenId` for `API Clients` |
| `PUT /api/v1/promotion/settings` | **`COHOST_BROWSER`** (`Origin`/`Referer` CSRF check) OR **`API Token` (`write` \| `admin`)** | `Cache-Control: no-store`, `Vary: Authorization, Cookie` | `30 req / min` (burst `10`) per `apiTokenId` for `API Clients` |

### Auth-Before-Scope & Multi-Cookie Evaluation Order (`CTR-002`, `REV-002 [D5]`)

To permanently separate revoked/expired display wipe signals (`NFR-003`) from non-destructive client scope bugs (`REV-002 [D5]`) while allowing a Co-Host's own paired browser to keep using Preview and Settings (`ACT-001`, `FLW-003`, `CTR-002`), the server enforces this exact route-aware evaluation order on every request:

1. **If `Authorization: Bearer` header is present (`API Client` path — never falls back to cookies per `ADR-002`):**
   - Validate token format, `SHA-256` hash, `revoked_at IS NULL`, `expires_at > now`, and `deployment_gen == API_TOKEN_GENERATION` → fail with `401 API_TOKEN_INVALID | API_TOKEN_EXPIRED | API_TOKEN_REVOKED`.
   - Enforce route policy:
     - `GET /api/v1/promotion/deck` or `GET /api/v1/promotion/preview` → **`403 API_TOKEN_ACTION_FORBIDDEN`** (`details: { reason: "PROMOTION_MODE_FORBIDDEN" }`, Hard Ban 2 per `ADR-002`).
     - `PUT /api/v1/promotion/settings` with `read` token → **`403 API_TOKEN_INSUFFICIENT_SCOPE`** (`details: { requiredScope: "write", actualScope: "read" }`).
2. **On `GET /api/v1/promotion/deck` (`isPromotionRoute: true` — evaluates `hb_display` exclusively):**
   - **If `hb_display` cookie is present:**
     - **Step A (Session Validity FIRST):** Look up `SHA-256(hb_display)` in `promotion_display_sessions`.
       - Unknown / malformed → **`401 DISPLAY_SESSION_INVALID`** (clears `hb_display`, client **MUST wipe**).
       - `revoked_at IS NOT NULL` → **`401 DISPLAY_SESSION_REVOKED`** (clears `hb_display`, client **MUST wipe**).
       - `now - COALESCE(last_check_in_at, created_at) > 30 days` → **`401 DISPLAY_SESSION_EXPIRED`** (clears `hb_display`, client **MUST wipe**).
     - **Step B (Authorized Check-In):** Performs throttled `last_check_in_at` update (at most once every `15 minutes` via conditional `WHERE id = :id AND (last_check_in_at IS NULL OR last_check_in_at < :nowMinus15m)` per `ADR-004`).
   - **Else (`hb_display` cookie absent):**
     - Valid `hb_guest_pass` or `hb_identity` (Bar Guest or Co-Host without `hb_display`) → **`403 PROMOTION_DISPLAY_REQUIRED`** (zero Cocktail data, zero Rolling QR Tokens minted; Display Client **MUST wipe** any stale local cache and render the unpaired Pairing Code screen).
     - No valid credential → **`401 DISPLAY_SESSION_INVALID`**.
3. **On non-Promotion routes (`GET /api/v1/promotion/preview`, `GET`/`PUT /api/v1/promotion/settings`, `isPromotionRoute: false`):**
   - First evaluate any **valid** unlocked `COHOST_BROWSER` or **valid** active `hb_guest_pass` (`GUEST_PASS` / `BAR_GUEST_AUTH_UNLOCKED`), clearing any expired/revoked `hb_identity` or expired/epoch-revoked `hb_guest_pass` cookie (`Max-Age=0`):
     - Valid `COHOST_BROWSER` → **Authorized** (so pairing a Co-Host's own browser never breaks Preview or Settings; `PUT /api/v1/promotion/settings` enforces `Origin`/`Referer` CSRF returning `400 BAD_REQUEST` with `details: { reason: "csrf_origin_mismatch" }` on mismatch).
     - Valid `hb_guest_pass` or valid non-allowlisted `hb_identity` (without `COHOST_BROWSER`) → **`403 FORBIDDEN_COHOST_REQUIRED`**.
   - Else if `hb_display` cookie is present (no valid unlocked `COHOST_BROWSER` or `hb_guest_pass` authorizes the request):
     - **Step A (Session Validity FIRST):** Evaluate `hb_display` against revocation and `now - COALESCE(last_check_in_at, created_at) > 30 days` → **`401 DISPLAY_SESSION_INVALID | DISPLAY_SESSION_REVOKED | DISPLAY_SESSION_EXPIRED`** (clears `hb_display`; client **MUST wipe**).
     - **Step B (Endpoint Scope SECOND):** Active `hb_display` → **`403 FORBIDDEN_SCOPE`** (cookie preserved; client **MUST NOT wipe** cached slides or unpair).
   - Else (no valid browser credential and no `hb_display`): **`401 COHOST_SESSION_EXPIRED`** (when a stale `hb_identity` was cleared) or **`401 AUTH_REQUIRED`**.

### In-Process Read & Export Projections (Consumed by `CMP-005`)

Inside the single-origin `home-bar-app` monolith (`ADR-001`), `CMP-005` (*Gated Media and Portable Export*) reads Promotion Mode eligibility and export data exclusively through typed in-process TypeScript projections exposed under `CTR-006` rather than querying `CMP-004`'s tables directly:

| Function Signature | Consumer(s) | Purpose & Deterministic Semantics |
| :--- | :--- | :--- |
| `isCocktailExcludedFromPromotion(cocktailId: string): Promise<boolean>` | `CMP-005` | Authoritative single-Cocktail exclusion check for `CTR-007` `GET /api/v1/media/cocktails/{photoId}/{variant}` when scoping active `DISPLAY_SESSION` (`hb_display`) requests (`REV-002 [D5]`). Returns `true` iff `promotion_cocktail_overrides` contains `(cocktail_id = cocktailId, override_type = 'excluded')`. |
| `getExcludedCocktailIds(): Promise<Set<string>>` | `CMP-005` | Returns the set of all `cocktailId`s currently marked `override_type = 'excluded'` for `CTR-007` `GET /api/v1/media/avatars/{userId}/{avatarHash16}` `DISPLAY_SESSION` High-Rater eligibility verification. |
| `getPromotionExportProjection(txOrDb?: DbExecutor): Promise<PromotionExportProjection>` | `CMP-005` | Supplies `CTR-007` `POST /api/v1/admin/export` (`data.json`) with the singleton `promotionModeSettings` and all `promotionCocktailOverrides[]` rows (ordered deterministically by `overrideType ASC, pinOrder ASC NULLS LAST, cocktailId ASC`), matching `DOM-006` and `CTR-007` verbatim with zero secrets (`NFR-004`). |

```ts
export interface ExportedPromotionModeSettings {
  slideDurationSeconds: number;
  rotateCommentsWithinSlide: boolean;
  commentRotationSeconds: number;
  updatedAt: string; // ISO-8601 UTC Z
}

export interface ExportedPromotionCocktailOverride {
  cocktailId: string;
  overrideType: "pinned" | "excluded";
  pinOrder: number | null; // 0..N-1 for pinned, null for excluded
  updatedAt: string;       // ISO-8601 UTC Z
}

export interface PromotionExportProjection {
  promotionModeSettings: ExportedPromotionModeSettings;
  promotionCocktailOverrides: ExportedPromotionCocktailOverride[];
}
```

## Request / Event Schema

### 1. `GET /api/v1/promotion/deck`

No request body or query parameters. Optional conditional header:

```http
GET /api/v1/promotion/deck HTTP/1.1
Cookie: hb_display=<opaque-256-bit-session-token>
If-None-Match: "deck-9f4c2a1b8e7d6c5a"
```

### 2. `GET /api/v1/promotion/preview`

No request body or query parameters. Authenticated via `hb_identity` cookie (allowlisted Co-Host).

### 3. `GET /api/v1/promotion/settings`

No request body or query parameters. Authenticated via `hb_identity` cookie (Co-Host) or `Authorization: Bearer <token>` (`read`+).

### 4. `PUT /api/v1/promotion/settings`

Replaces rotation defaults and the full pin/exclude override sets atomically (`DOM-006`).

```json
{
  "rotationSettings": {
    "slideDurationSeconds": 15,
    "rotateCommentsWithinSlide": true,
    "commentRotationSeconds": 5
  },
  "pinnedCocktailIds": [
    "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
    "019b31a5-1102-7a80-8b11-9f8e7d6c5b4a"
  ],
  "excludedCocktailIds": [
    "019b31a6-4410-7d90-a201-5566778899aa"
  ]
}
```

**Validation Rules (`422 VALIDATION_ERROR` with `details.fields`):**
- `rotationSettings.slideDurationSeconds`: required integer in `[5, 60]` (no clamping).
- `rotationSettings.rotateCommentsWithinSlide`: required boolean.
- `rotationSettings.commentRotationSeconds`: required integer in `[3, 20]` (no clamping).
- `pinnedCocktailIds`: required array of `<= 500` unique UUIDv7 strings referencing existing Cocktails (array position defines `pinOrder: 0..N-1`; exceeding `500` items fails fast at Zod validation with `422 VALIDATION_ERROR`).
- `excludedCocktailIds`: required array of `<= 500` unique UUIDv7 strings referencing existing Cocktails (exceeding `500` items fails fast at Zod validation with `422 VALIDATION_ERROR`).
- **Mutual exclusion (`REV-002 [D2]`):** `pinnedCocktailIds ∩ excludedCocktailIds` MUST be empty; any overlapping `cocktailId` fails the entire request with `422 VALIDATION_ERROR`.
- **Concurrency semantics:** Default behavior is atomic **last-write-wins** (the `PUT` replaces rotation defaults and override rows inside one PostgreSQL transaction). Callers MAY optionally supply an optimistic concurrency token via the `If-Match: "<updatedAt>"` header or optional request body field `expectedUpdatedAt` (ISO-8601 UTC string); if supplied and it does not match the current `promotion_mode_settings.updated_at`, the server aborts with **`409 CONFLICT`** (`details: { currentUpdatedAt }`, an endpoint-specific `v1` code alongside `ADR-004` §2.3's baseline `409` codes).
- Pinning a Cocktail that is currently un-Makeable or has 0 photos is **valid** (`200 OK`); the response surfaces it under `ineligiblePinnedCocktails` so the caller receives immediate eligibility feedback (`FLW-004`).

## Response / Ack Schema

### 1. `GET /api/v1/promotion/deck` — `200 OK` (or `304 Not Modified`)

On unchanged `ETag`, returns **`304 Not Modified`** with empty body and headers `ETag`, `Cache-Control: private, no-cache`, `Vary: Cookie`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`. Both `200` and `304` count as a successful **Check-In**.

On `200 OK`:

```json
{
  "deckVersion": "deck-9f4c2a1b8e7d6c5a",
  "serverTime": "2026-12-18T21:15:00Z",
  "qrTokenExpiresAt": "2026-12-18T22:00:00Z",
  "rotationSettings": {
    "slideDurationSeconds": 15,
    "rotateCommentsWithinSlide": true,
    "commentRotationSeconds": 5
  },
  "standbyQrUrl": "https://bar.example.com/enter/qr?t=qr1.eyJ2IjoxLCJlcCI6NCwiZHNpZCI6IjAxOWIzMi4uLiIsImNpZCI6bnVsbH0.sig",
  "slides": [
    {
      "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
      "name": "Negroni",
      "description": "Equal-parts bitter Italian aperitivo stirred over a large rock.",
      "isPinned": true,
      "tags": ["gin", "bitter", "stirred"],
      "keyIngredients": ["Gin", "Campari", "Sweet Vermouth"],
      "heroPhoto": {
        "photoId": "019b31b0-9911-7e20-b123-abcdef012345",
        "displayUrl": "/api/v1/media/cocktails/019b31b0-9911-7e20-b123-abcdef012345/display",
        "width": 2048,
        "height": 1365
      },
      "aggregateRating": {
        "averageRating": 4.7,
        "reviewCount": 6
      },
      "highRaterComments": [
        {
          "reviewId": "019b31c2-3310-7f01-9a12-112233445566",
          "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
          "rating": 5.0,
          "comment": "Balanced and ice cold—best Negroni on the block!",
          "authorDisplayName": "Alex Rivera",
          "authorAvatarUrl": "/api/v1/media/avatars/019b3001-0000-7000-8000-000000000002/a1b2c3d4e5f60718",
          "createdAt": "2026-12-15T02:14:00Z",
          "updatedAt": "2026-12-16T18:05:00Z"
        }
      ],
      "qrUrl": "https://bar.example.com/enter/qr?t=qr1.eyJ2IjoxLCJlcCI6NCwiZHNpZCI6IjAxOWIzMi4uLiIsImNpZCI6IjAxOWIzMWE0Li4uIn0.sig"
    }
  ]
}
```

*Notes:*
- **Rolling QR URL & Deterministic `1350s` Bucket Anchor:** `standbyQrUrl` and `slides[].qrUrl` are sourced directly from `CTR-002` `mintRollingQrTokensForDeck` `redeemUrl` using query parameter **`?t=<token>`** (`/enter/qr?t=<token>`). Token lifetimes anchor deterministically to `bucketId = Math.floor(unixSeconds / 1350)`, `iat = bucketId * 1350`, `exp = iat + 2700`, and `(accessEpoch, bucketId)` is hashed into `ETag` (`deckVersion`) alongside slide order, Hero Photo IDs, aggregate ratings, High-Rater Comments (including `updatedAt`), and `rotationSettings`. Remaining TTL stays within `[22.5m, 45m]` (`[1350s, 2700s]`), unchanged `30s` check-ins cleanly return `304 Not Modified`, and `accessEpoch` increments rotate tokens immediately (`ADR-002`, `ADR-004`).
- **`keyIngredients[]` Derivation:** Projected deterministically from Required `RecipeItem`s only (`isRequired === true`), ordered by `displayOrder ASC`, displaying `StockedBottle.brandName` when `pinnedBottleId !== null` else `CanonicalIngredient.name`, deduplicated preserving first occurrence, and capped at the top `6` entries.
- **`highRaterComments[]` Alignment:** Matches `CTR-005`/`DOM-005` (`{ reviewId, cocktailId, rating, comment, authorDisplayName, authorAvatarUrl, createdAt, updatedAt }`), sorted by `rating DESC, updatedAt DESC, reviewId ASC`, with `updatedAt` hashed into `ETag` so edited Reviews propagate on the next check-in. When a reviewer has no stored avatar copy, `authorAvatarUrl` is `null` (client renders a deterministic initials badge).
- When `aggregateRating.reviewCount === 0`, `averageRating` is `null` (client renders `"Be the first to rate!"`).
- When `slides` is `[]`, the display renders the standby welcome screen using `standbyQrUrl`.

### 2. `GET /api/v1/promotion/preview` — `200 OK`

Shares the identical deterministic slide ordering and core slide attributes (`cocktailId`, `name`, `description`, `isPinned`, `tags`, `keyIngredients`, `aggregateRating`, `highRaterComments[]`) as `GET /api/v1/promotion/deck`, with preview-specific envelope and media fields: replaces `deckVersion` / `serverTime` with `generatedAt`, `eligibleCount`, and `excludedCount`; adds `heroPhoto.thumbUrl` alongside `displayUrl` for Co-Host thumbnail previews; mints **zero Rolling QR Tokens** (`qrTokenExpiresAt: null`, `standbyQrUrl: null`, every slide's `qrUrl: null`); and appends `ineligiblePinnedCocktails` for Co-Host visibility (`FLW-004`):

```json
{
  "generatedAt": "2026-12-18T21:15:00Z",
  "qrTokenExpiresAt": null,
  "standbyQrUrl": null,
  "rotationSettings": {
    "slideDurationSeconds": 15,
    "rotateCommentsWithinSlide": true,
    "commentRotationSeconds": 5
  },
  "eligibleCount": 1,
  "excludedCount": 1,
  "slides": [
    {
      "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
      "name": "Negroni",
      "description": "Equal-parts bitter Italian aperitivo stirred over a large rock.",
      "isPinned": true,
      "tags": ["gin", "bitter", "stirred"],
      "keyIngredients": ["Gin", "Campari", "Sweet Vermouth"],
      "heroPhoto": {
        "photoId": "019b31b0-9911-7e20-b123-abcdef012345",
        "displayUrl": "/api/v1/media/cocktails/019b31b0-9911-7e20-b123-abcdef012345/display",
        "thumbUrl": "/api/v1/media/cocktails/019b31b0-9911-7e20-b123-abcdef012345/thumb",
        "width": 2048,
        "height": 1365
      },
      "aggregateRating": {
        "averageRating": 4.7,
        "reviewCount": 6
      },
      "highRaterComments": [],
      "qrUrl": null
    }
  ],
  "ineligiblePinnedCocktails": [
    {
      "cocktailId": "019b31a5-1102-7a80-8b11-9f8e7d6c5b4a",
      "name": "Last Word",
      "pinOrder": 1,
      "reasons": ["NOT_MAKEABLE", "NO_HERO_PHOTO"]
    }
  ]
}
```

### 3. `GET` / `PUT /api/v1/promotion/settings` — `200 OK`

```json
{
  "rotationSettings": {
    "slideDurationSeconds": 15,
    "rotateCommentsWithinSlide": true,
    "commentRotationSeconds": 5
  },
  "pinnedCocktailIds": [
    "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
    "019b31a5-1102-7a80-8b11-9f8e7d6c5b4a"
  ],
  "excludedCocktailIds": [
    "019b31a6-4410-7d90-a201-5566778899aa"
  ],
  "ineligiblePinnedCocktails": [
    {
      "cocktailId": "019b31a5-1102-7a80-8b11-9f8e7d6c5b4a",
      "name": "Last Word",
      "pinOrder": 1,
      "reasons": ["NOT_MAKEABLE"]
    }
  ],
  "updatedAt": "2026-12-18T21:14:30Z"
}
```

## Error & Failure Contract

All error responses use the standard `ADR-004` JSON error envelope (`{ "error": { "code", "message", "retryable", "requestId", "details" } }`) with `Cache-Control: no-store` and `X-Robots-Tag: noindex, nofollow`.

| HTTP Status | `error.code` | Meaning & Client Action | Retryable |
| :---: | :--- | :--- | :---: |
| `400` | `BAD_REQUEST` | Malformed JSON body on `PUT /api/v1/promotion/settings`, or cookie-authenticated `PUT /api/v1/promotion/settings` failing `Origin`/`Referer` CSRF verification (`details: { reason: "csrf_origin_mismatch" }`; never overloads `403 FORBIDDEN_SCOPE`). | `false` |
| `401` | `DISPLAY_SESSION_REVOKED` | `hb_display` was revoked individually or via revoke-all (`REV-002 [D5]`). **Display Client MUST immediately wipe cache and show Pairing Code screen.** | `false` |
| `401` | `DISPLAY_SESSION_EXPIRED` | `hb_display` exceeded `30 days` without a check-in (`REV-002 [D5]`). **Display Client MUST immediately wipe cache and show Pairing Code screen.** | `false` |
| `401` | `DISPLAY_SESSION_INVALID` | Missing, malformed, or unrecognized `hb_display` on `GET /api/v1/promotion/deck` (`REV-002 [D5]`). **Display Client MUST immediately wipe stale local cache and show Pairing Code screen.** | `false` |
| `401` | `AUTH_REQUIRED` / `COHOST_SESSION_EXPIRED` | Missing or expired browser session on `preview` or `settings`. | `false` |
| `401` | `API_TOKEN_INVALID` / `API_TOKEN_EXPIRED` / `API_TOKEN_REVOKED` | Missing, malformed, expired, or revoked `Authorization: Bearer` token. | `false` |
| `403` | `FORBIDDEN_SCOPE` | Valid, active `hb_display` called `preview`, `settings`, or any non-Promotion endpoint (`REV-002 [D5]`). **Display Client MUST NOT wipe cache or unpair.** | `false` |
| `403` | `PROMOTION_DISPLAY_REQUIRED` | Browser holding `Guest Pass` or `Co-Host` session (without `hb_display`) called `GET /api/v1/promotion/deck` (`NFR-001`). **Display Client MUST immediately wipe any stale local cache and render the unpaired Pairing Code screen.** | `false` |
| `403` | `API_TOKEN_ACTION_FORBIDDEN` | Any `API Token` (including `admin`) called `GET /api/v1/promotion/deck` or `GET /api/v1/promotion/preview` (`NFR-001`, Hard Ban 2). `details: { reason: "PROMOTION_MODE_FORBIDDEN" }`. | `false` |
| `403` | `API_TOKEN_INSUFFICIENT_SCOPE` | `read`-scoped `API Token` called `PUT /api/v1/promotion/settings`. `details: { requiredScope: "write", actualScope: "read" }`. | `false` |
| `403` | `FORBIDDEN_COHOST_REQUIRED` | Non-allowlisted Google user or Bar Guest called `preview` or `settings`. | `false` |
| `409` | `CONFLICT` | Endpoint-specific `v1` optimistic-concurrency code (alongside `ADR-004` §2.3's baseline `409` codes): optional `If-Match` / `expectedUpdatedAt` token on `PUT /api/v1/promotion/settings` did not match current `updatedAt`. `details: { currentUpdatedAt }`. | `false` |
| `422` | `VALIDATION_ERROR` | `rotationSettings` out of bounds (`slideDurationSeconds` outside `[5, 60]` or `commentRotationSeconds` outside `[3, 20]`), `pinnedCocktailIds` or `excludedCocktailIds` exceeding `500` items, unknown `cocktailId`, duplicate IDs, or a `cocktailId` present in both `pinnedCocktailIds` and `excludedCocktailIds` (`REV-002 [D2]`). `details: { fields: [...] }`. | `false` |
| `429` | `RATE_LIMITED` | Exceeded `10 req/min` per `displaySessionId` on `deck`, or per-token quota on `settings`. Includes `Retry-After` and `details: { retryAfterSeconds, bucket }`. Display backs off silently without wiping. | `true` |
| `500` / `503` / `504` | `INTERNAL_ERROR` / `SERVICE_UNAVAILABLE` / `GATEWAY_TIMEOUT` | Transient backend or PostgreSQL failure. Display keeps rotating cached slides and backs off `15s → 30s → 60s → 120s` (`NFR-003`). | `true` |

## Compatibility & Versioning

- **Path Major Versioning (`/api/v1/`):** Non-breaking additive changes within `v1` (new optional response fields on slides, new settings fields with defaults) are permitted; clients MUST ignore unknown JSON fields (`ADR-004`). Removing fields, changing enum codes (`DISPLAY_SESSION_*`, `FORBIDDEN_SCOPE`), or altering mutual-exclusion semantics requires `/api/v2/`.
- **OpenAPI 3.1 Publication:** All `CTR-006` routes, schemas, security requirements, and error envelopes are published in the gated `GET /api/v1/openapi.json` document generated from shared Zod schemas (`ADR-004`).
- **Idempotency:** `GET` endpoints are safe and idempotent (aside from throttled `15m` `last_check_in_at` / `5m` `last_used_at` updates); `PUT /api/v1/promotion/settings` is idempotent for identical payloads.
