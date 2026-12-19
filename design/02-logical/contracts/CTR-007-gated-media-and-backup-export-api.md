---
id: CTR-007
type: ctr
title: "Gated Media and Backup Export API"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CTR-007: Gated Media and Backup Export API

## Overview

`CTR-007` defines the external HTTP routes and internal in-process service contract exposed by `CMP-005` (*Gated Media and Portable Export*):

1. **External HTTP Gated Media Delivery (`GET /api/v1/media/cocktails/{photoId}/{variant}` and `GET /api/v1/media/avatars/{userId}/{avatarHash16}`):** Uniform authenticated same-origin WebP streaming with `Cache-Control: private` and auth-before-`ETag` `304` short-circuiting for browser cookies (**Guest Pass**, **Household Co-Host**, **Promotion Display Session**) and `Authorization: Bearer` **API Clients** (`read`+)—resolving the media delivery portion of **`REV-004 [D2]`** while enforcing `REV-002 [D5]` display isolation (`NFR-001`, `NFR-002`, `NFR-003`).
2. **External HTTP On-Demand Portable Backup Export (`POST /api/v1/admin/export`):** `COHOST_BROWSER`-only streaming open-format `.tar.gz` household backup containing `data.json`, `media/` derivatives, and a final-member `manifest.json` while strictly excluding all ephemeral secrets, credentials, and email addresses (`NFR-004`, `ADR-001`, `ADR-002`).
3. **In-Process Media Processing & Outbox Service Contract:** Internal TypeScript service functions consumed by `CMP-002` (`CTR-004`, the **sole HTTP & OpenAPI 3.1 owner** of `/api/v1/cocktails/{cocktailId}/photos*`) and `CMP-001` (`CTR-001`/`CTR-002`) for bounded-concurrency Cocktail Photo validation/transcoding, SSRF-safe Google avatar ingestion outside DB transactions, and transactional `media_deletion_outbox` enqueue/drain (`ADR-003`).

All JSON responses and error envelopes conform to `ADR-004` (`/api/v1/`, `camelCase`, ISO-8601 UTC `Z`, `X-Request-Id`, `X-Robots-Tag: noindex, nofollow`).

## Interface Definition

- **Protocol:** HTTPS/TLS REST (`image/webp` for gated media streams, `application/gzip` for portable backup exports, `application/json; charset=utf-8` for errors) plus in-process TypeScript service calls within `home-bar-app`.
- **Single-Owner Route Boundary:** `CMP-002` / `CTR-004` is the **sole HTTP and OpenAPI 3.1 owner** of `/api/v1/cocktails/{cocktailId}/photos*` (`POST`, `PATCH`, `PUT .../order`, `DELETE`). External HTTP routes owned by `CTR-007` are strictly the three endpoints in the matrix below.
- **Global Security Headers:** Every HTTP response carries `X-Robots-Tag: noindex, nofollow` and `X-Request-Id: <req-id>`. Every error response (`4xx`/`5xx`) returns `Content-Type: application/json; charset=utf-8` and `Cache-Control: no-store` (never an HTML login redirect on API or media routes per `NFR-001`).

### External HTTP Operations & Authorization Matrix

| Operation | Allowed Credentials | Caching & Headers | Rate Limit / Concurrency |
| :--- | :--- | :--- | :--- |
| `GET /api/v1/media/cocktails/{photoId}/{variant}` | **`Guest Pass`** \| **`COHOST_BROWSER`** \| **`API Token` (`read`+)** \| **`DISPLAY_SESSION`** *(`variant === "display"` Hero Photos of currently eligible Promotion Deck Cocktails ONLY)* | `Cache-Control: private, max-age=900, must-revalidate`, `Vary: Cookie, Authorization`, `ETag: "c-{photoId}-{variant}"`, `Content-Type: image/webp`, `Content-Disposition: inline`, `X-Content-Type-Options: nosniff` | `120 req / min` (burst `30`) per `apiTokenId` (`5m`-throttled `last_used_at`, in-process LRU) |
| `GET /api/v1/media/avatars/{userId}/{avatarHash16}` | **`Guest Pass`** / **`API Token` (`read`\|`write`)** *(authors with `>= 1` `visible` Review)* \| **`COHOST_BROWSER`** / **`API Token` (`admin`)** *(all stored avatars)* \| **`DISPLAY_SESSION`** *(eligible High-Rater Comment authors ONLY)* | `Cache-Control: private, max-age=900, must-revalidate`, `Vary: Cookie, Authorization`, `ETag: "a-{avatarHash16}"`, `Content-Type: image/webp`, `Content-Disposition: inline`, `X-Content-Type-Options: nosniff` | `120 req / min` (burst `30`) per `apiTokenId` (`5m`-throttled `last_used_at`, in-process LRU) |
| `POST /api/v1/admin/export` | **`COHOST_BROWSER` ONLY** (`hb_identity` + per-request `COHOST_ALLOWLIST` + `Origin`/`Referer` CSRF check; any `API Token` → `403 API_TOKEN_ACTION_FORBIDDEN`) | `Cache-Control: no-store`, `Content-Type: application/gzip`, `Content-Disposition: attachment; filename="home-bar-backup-<utc>.tar.gz"`, `Vary: Cookie`, `X-RateLimit-*` | `<= 2 exports / 15 min` per Co-Host `userProfileId` (**in-process** token bucket emitting `X-RateLimit-*` + `Retry-After` on `429`); **`max 1` concurrent export stream** per instance (`503` + `Retry-After: 30`) |

### Mandatory Media Auth-Before-ETag, Scope-Before-404 & Export Auth Rules (`REV-002 [D5]`, `REV-004 [D2]`)

1. **Auth Before `If-None-Match` and Before `404`:** Server-side credential verification and eligibility scoping **always** execute before checking `If-None-Match`, checking object existence (`404 NOT_FOUND`), or opening an R2 stream. A revoked Guest Pass, revoked/expired `API Token`, or revoked `Promotion Display Session` NEVER receives `304 Not Modified` or `404 NOT_FOUND`.
2. **No Credential Mixing (`ADR-002`):** If `Authorization: Bearer` is present, the route evaluates **only** the `API Token` and never falls back to cookies.
3. **Multi-Cookie Browser Precedence & Display Session Evaluation Order (`CTR-002`, `REV-002 [D5]`, Scope-Before-`404`):** Because all `CTR-007` routes are non-Promotion routes (`isPromotionRoute: false`), `CMP-001`'s `authenticateRequest` first evaluates any **valid** unlocked `COHOST_BROWSER` or **valid** active `hb_guest_pass` (`GUEST_PASS` / `BAR_GUEST_AUTH_UNLOCKED`)—clearing any expired/revoked `hb_identity` or expired/epoch-revoked `hb_guest_pass` cookies (`Max-Age=0`)—so pairing a Co-Host's or guest's browser never breaks Catalog Viewer `thumb`/`detail` photos, avatars, or `POST /api/v1/admin/export`. Whenever no valid unlocked `COHOST_BROWSER` or `hb_guest_pass` authorizes the request and `hb_display` is present—including when a stale expired/epoch-revoked `hb_guest_pass` or `hb_identity` was just cleared or `BAR_GUEST_AUTH_LOCKED` is present on `/api/v1/media/*` (so a paired household tablet survives House Code rotation per `NFR-003`)—`hb_display` is evaluated in strict **auth-before-scope** order:
   - **Step A (Session Validity FIRST):** Verify revocation and 30-day idle expiry (`now - COALESCE(last_check_in_at, created_at) > 30 days`) → fail with **`401 DISPLAY_SESSION_REVOKED | DISPLAY_SESSION_EXPIRED | DISPLAY_SESSION_INVALID`** (clears `hb_display`; Display Client **MUST wipe** cache and show Pairing Code screen).
   - **Step B (Promotion Deck Eligibility & Variant Scope SECOND — strictly before `404 NOT_FOUND`):**
     - On `GET /api/v1/media/cocktails/{photoId}/{variant}`: `hb_display` is restricted strictly to **`variant === "display"`** AND `photoId` belonging to an `is_hero = true` photo of a currently eligible Promotion Deck Cocktail (`Makeable`, not `excluded`, verified via `CTR-003` `getMediaEligibility` & `CTR-006` `isCocktailExcludedFromPromotion`). Requesting `thumb` or `detail`, any non-Hero photo, or any ineligible/unknown `photoId` returns **`403 FORBIDDEN_SCOPE`** before any `404` existence check (preventing arbitrary `photoId` probing; Display Client **MUST NOT wipe** cache).
     - On `GET /api/v1/media/avatars/{userId}/{avatarHash16}`: `hb_display` is restricted strictly to `(userId, avatarHash16)` of a user who currently authors at least one `visible`, `>= 4.0`-star, non-empty High-Rater Comment on a currently eligible Promotion Deck Cocktail (verified via `CTR-003`, `CTR-005` `getAvatarReviewVisibility`, & `CTR-006` `getExcludedCocktailIds`). Any other `userId` or avatar returns **`403 FORBIDDEN_SCOPE`** before `404 NOT_FOUND` (Display Client **MUST NOT wipe** cache).
     - On `POST /api/v1/admin/export`: active `hb_display` returns **`403 FORBIDDEN_SCOPE`** (does **not** wipe cache).
4. **Why `POST /api/v1/admin/export` Is Strictly `COHOST_BROWSER` Only:** Per `ADR-001` §6, `ACT-003`, and `FLW-005`, bulk household backup archive export (containing both `visible` and `hidden` Reviews, retained hides, `userProfiles[]` with `googleSub`, and all media blobs) is a **Household Co-Host** browser action (or operator CLI `scripts/backup-raw.sh`). Any **`API Token` (including `admin`)** receives **`403 API_TOKEN_ACTION_FORBIDDEN`** (`details: { reason: "ADMIN_EXPORT_REQUIRES_COHOST_BROWSER" }`).

### In-Process Media Processing & Outbox Service Contract (Consumed by `CMP-002` & `CMP-001`)

| Function Signature | Consumer(s) | Behavior, Transaction Boundary & Error Contract |
| :--- | :--- | :--- |
| `processAndUploadCocktailPhoto(cocktailId: string, photoId: string, fileStream: Readable): Promise<{ variants: CocktailPhotoVariants }>` | `CMP-002` (`CTR-004` `POST /api/v1/cocktails/{cocktailId}/photos`) | Runs **outside** the PostgreSQL transaction before `CMP-002` inserts the `DOM-003` row. Enforces `<= 10 MB` (`10,485,760` bytes → throws `PAYLOAD_TOO_LARGE` / `413`), magic-byte + full decode verification of JPEG/PNG/still WebP/HEIC/HEIF (throws `UNSUPPORTED_MEDIA_TYPE` / `415`), corrupt stream / `<= 10,000 px` edge / `<= 40,000,000` pixels (`40 MP`) decompression-bomb cap (throws `VALIDATION_ERROR` / `422`), and the per-process **`max 2` `sharp` concurrency semaphore** (queues `<= 3s`, then throws `SERVICE_UNAVAILABLE` / `503` with `Retry-After: 5`). Normalizes EXIF `Orientation`, converts to sRGB, strips 100% of EXIF/GPS/IPTC/XMP metadata, encodes WebP `thumb` (`<= 150 KB`), `detail` (`<= 300 KB`), and `display` (`<= 600 KB`), uploads all 3 keys (`cocktails/{cocktailId}/{photoId}/{variant}.webp`) to `MediaBlobStore` with immediate best-effort blob rollback on any upload failure, and returns `{ variants: { thumb, detail, display } }` (each `{ url, width, height, byteSize, mimeType: "image/webp" }`). Also provides best-effort rollback deletion if `CMP-002`'s subsequent DB commit fails. |
| `ingestGoogleAvatar(userId: string, pictureUrl: string): Promise<{ avatarHash16: string \| null }>` | `CMP-001` (`CTR-001` / `CTR-002` OIDC callback) | Runs **strictly outside** any PostgreSQL transaction so **`CMP-001` remains the sole writer of `user_profiles`**. Enforces SSRF-safe HTTPS fetch (`^lh[3-6]\.googleusercontent\.com$`, port `443`, no IP literals/private DNS, max `0–1` re-validated redirect, `<= 2s` connect, `<= 5s` total, `<= 2 MB`), magic-byte JPEG/PNG/WebP + `<= 4096×4096` cap, EXIF strip, sRGB `128×128` (`fit: cover`) WebP (`<= 25 KB`), computes `avatarHash16`, writes `avatars/{userId}/{avatarHash16}.webp` to `MediaBlobStore` (deduplicating identical hashes), and returns `{ avatarHash16 }`. Never throws to abort sign-in: returns `{ avatarHash16: null }` on fetch/decode failure so `CMP-001` retains any prior copy or falls back to `null`. |
| `enqueueMediaDeletions(tx: DbTransaction, objectKeys: string[]): Promise<void>` | `CMP-001` (avatar refresh / profile purge), `CMP-002` (photo delete / Cocktail cascade delete) | Executes **inside** the caller's ACID PostgreSQL transaction `tx`, inserting immutable object keys (`cocktails/...` or `avatars/...`) into `media_deletion_outbox` so blob deletion is durably coupled to domain commits (`ADR-003`). |
| `triggerOutboxDrain(): void` | `CMP-001`, `CMP-002` | Invoked immediately **after** transaction commit to kick off non-blocking best-effort `MediaBlobStore.delete` for newly queued outbox rows (backed by periodic retry sweep and `24h`-grace bucket orphan sweeper). |

## Request / Event Schema

### 1. `GET /api/v1/media/cocktails/{photoId}/{variant}`

No request body.
- `photoId`: UUIDv7 string.
- `variant`: enum `thumb` | `detail` | `display` (for `hb_display`, non-`display` variants return `403 FORBIDDEN_SCOPE`; for other authorized callers, values outside the enum return `400 BAD_REQUEST` after auth).
- Optional request header: `If-None-Match: "c-{photoId}-{variant}"`.

### 2. `GET /api/v1/media/avatars/{userId}/{avatarHash16}`

No request body.
- `userId`: UUIDv7 string.
- `avatarHash16`: exact 16 lowercase hexadecimal characters (`^[0-9a-f]{16}$`; malformed format returns `400 BAD_REQUEST` after auth, or `403 FORBIDDEN_SCOPE` for `hb_display` if not an eligible High-Rater avatar).
- Optional request header: `If-None-Match: "a-{avatarHash16}"`.

### 3. `POST /api/v1/admin/export`

Empty request body (or `{}`). Authenticated strictly via `COHOST_BROWSER` (`hb_identity` cookie + per-request `COHOST_ALLOWLIST` + `Origin`/`Referer` CSRF check per `ADR-002`).

## Response / Ack Schema

### 1. `GET /api/v1/media/cocktails/{photoId}/{variant}` & `GET /api/v1/media/avatars/{userId}/{avatarHash16}` — `200 OK` or `304 Not Modified`

```http
HTTP/1.1 200 OK
Content-Type: image/webp
Content-Length: 412900
Content-Disposition: inline
Cache-Control: private, max-age=900, must-revalidate
ETag: "c-019b31b0-9911-7e20-b123-abcdef012345-display"
Vary: Cookie, Authorization
X-Content-Type-Options: nosniff
X-Robots-Tag: noindex, nofollow
X-Request-Id: req_01JFK8A2C3D4E5F6G7H8J9K0L1
```

On matching `If-None-Match` (after auth and scope pass), returns `304 Not Modified` with empty body and identical `Cache-Control`, `ETag`, `Vary`, `X-Robots-Tag`, and `X-Request-Id` headers (zero R2 read).

### 2. `POST /api/v1/admin/export` — `200 OK` (Streaming `.tar.gz`)

```http
HTTP/1.1 200 OK
Content-Type: application/gzip
Content-Disposition: attachment; filename="home-bar-backup-2026-12-18T21-20-00Z.tar.gz"
Cache-Control: no-store
Vary: Cookie
X-RateLimit-Limit: 2
X-RateLimit-Remaining: 1
X-RateLimit-Reset: 1797629700
X-Robots-Tag: noindex, nofollow
X-Request-Id: req_01JFK8B9M1N2P3Q4R5S6T7U8V9
```

#### Single-Pass Streaming Member Order (`ADR-001` 512 MB RAM Budget)

To keep container RAM flat without buffering full archive contents before emitting checksums, entries are streamed into the `.tar.gz` archive in this exact order:

```text
home-bar-backup-2026-12-18T21-20-00Z.tar.gz
├── data.json                # 1. Streamed first; SHA-256 computed on the fly
├── media/
│   ├── cocktails/...        # 2. <cocktailId>/<photoId>/<variant>.webp (hashed on the fly)
│   └── avatars/...          # 3. <userId>/<avatarHash16>.webp (hashed on the fly)
└── manifest.json            # 4. Written FINAL with all entity counts & SHA-256 checksums
```

#### Exact `manifest.json` Schema (`home-bar-export/v1`)

```json
{
  "schemaVersion": "home-bar-export/v1",
  "exportedAt": "2026-12-18T21:20:00Z",
  "counts": {
    "userProfiles": 12,
    "canonicalIngredients": 48,
    "stockedBottles": 34,
    "cocktails": 42,
    "recipeItems": 186,
    "cocktailPhotos": 68,
    "reviews": 95,
    "reviewHides": 2,
    "promotionCocktailOverrides": 6,
    "mediaFiles": 216
  },
  "checksums": {
    "data.json": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    "media/cocktails/019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f/019b31b0-9911-7e20-b123-abcdef012345/thumb.webp": "a1b2c3...",
    "media/avatars/019b3001-0000-7000-8000-000000000002/a1b2c3d4e5f60718.webp": "d4e5f6..."
  }
}
```

#### Exact `data.json` Schema (Field-for-Field Aligned with `DOM-001` & `DOM-003`–`DOM-006`)

```json
{
  "userProfiles": [
    {
      "id": "019b3001-0000-7000-8000-000000000002",
      "googleSub": "108294018294018294018",
      "displayName": "Alex Rivera",
      "avatarHash16": "a1b2c3d4e5f60718",
      "createdAt": "2026-11-01T18:00:00Z",
      "updatedAt": "2026-12-18T19:00:00Z"
    }
  ],
  "canonicalIngredients": [
    {
      "id": "01941e00-0001-7000-8000-000000000001",
      "name": "Gin",
      "category": "spirit",
      "directInStock": false,
      "createdAt": "2026-11-01T18:05:00Z",
      "updatedAt": "2026-12-10T20:00:00Z"
    }
  ],
  "stockedBottles": [
    {
      "id": "01941e10-0001-7000-8000-000000000001",
      "ingredientId": "01941e00-0001-7000-8000-000000000001",
      "brandName": "Monkey 47",
      "inStock": true,
      "note": "botanical, floral",
      "createdAt": "2026-11-01T18:06:00Z",
      "updatedAt": "2026-12-10T20:00:00Z"
    }
  ],
  "cocktails": [
    {
      "id": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
      "name": "Negroni",
      "description": "Equal-parts bitter Italian aperitivo stirred over a large rock.",
      "preparationSteps": [
        "Combine all liquid ingredients in a mixing glass filled with ice.",
        "Stir 25-30 seconds until well chilled and strain over a large cube."
      ],
      "preparationNotes": "Express an orange peel over the top.",
      "attribution": "Classic",
      "baseSpirit": "gin",
      "flavorProfiles": ["bitter", "herbal"],
      "tags": ["classic", "stirred"],
      "createdAt": "2026-11-02T19:00:00Z",
      "updatedAt": "2026-12-16T21:15:00Z"
    }
  ],
  "recipeItems": [
    {
      "id": "01941f2a-9001-7000-8000-000000000001",
      "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
      "ingredientId": "01941e00-0001-7000-8000-000000000001",
      "pinnedBottleId": null,
      "quantity": 1,
      "unit": "oz",
      "preparationNote": null,
      "isRequired": true,
      "displayOrder": 0
    }
  ],
  "cocktailPhotos": [
    {
      "id": "019b31b0-9911-7e20-b123-abcdef012345",
      "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
      "isHero": true,
      "displayOrder": 0,
      "altText": "Negroni served over a large ice cube with orange peel",
      "mimeType": "image/webp",
      "variants": {
        "thumb": {
          "path": "media/cocktails/019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f/019b31b0-9911-7e20-b123-abcdef012345/thumb.webp",
          "width": 640,
          "height": 427,
          "byteSize": 68420
        },
        "detail": {
          "path": "media/cocktails/019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f/019b31b0-9911-7e20-b123-abcdef012345/detail.webp",
          "width": 1200,
          "height": 800,
          "byteSize": 182310
        },
        "display": {
          "path": "media/cocktails/019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f/019b31b0-9911-7e20-b123-abcdef012345/display.webp",
          "width": 2048,
          "height": 1365,
          "byteSize": 412900
        }
      },
      "createdAt": "2026-12-10T18:31:00Z"
    }
  ],
  "reviews": [
    {
      "id": "019b31c2-3310-7f01-9a12-112233445566",
      "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
      "authorUserId": "019b3001-0000-7000-8000-000000000002",
      "rating": 5.0,
      "comment": "Balanced and ice cold—best Negroni on the block!",
      "visibility": "visible",
      "createdAt": "2026-12-15T02:14:00Z",
      "updatedAt": "2026-12-16T18:05:00Z"
    }
  ],
  "reviewHides": [
    {
      "id": "019b31c9-0001-7f01-9a12-112233445599",
      "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
      "authorUserId": "019b3001-0000-7000-8000-000000000088",
      "hiddenAt": "2026-12-18T19:30:00Z",
      "hiddenByActorType": "cohost",
      "hiddenByUserId": "019b3001-0000-7000-8000-000000000002",
      "reason": "Off-topic spam comment"
    }
  ],
  "promotionModeSettings": {
    "slideDurationSeconds": 15,
    "rotateCommentsWithinSlide": true,
    "commentRotationSeconds": 5,
    "updatedAt": "2026-12-18T21:14:30Z"
  },
  "promotionCocktailOverrides": [
    {
      "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
      "overrideType": "pinned",
      "pinOrder": 0,
      "updatedAt": "2026-12-18T21:14:30Z"
    }
  ]
}
```

*Export Fidelity & Restore Binding Notes (`NFR-001`, `NFR-004`, `ADR-001`):*
- **`userProfiles[]` (`DOM-001`):** Preserves `googleSub` (satisfying `DOM-001`'s `NOT NULL UNIQUE` constraint) so returning Google users after restore automatically match their restored `UserProfile` row and **cannot bypass restored `reviewHides[]` soft-hide tombstones** (`NFR-001`, `ADR-001` §6), while strictly omitting `verifiedEmail` (`0` email addresses). Whenever `avatarHash16` is non-null, its binary WebP file is bundled at `media/avatars/{id}/{avatarHash16}.webp`.
- **`reviewHides[]` (`DOM-005`):** Includes both active hidden-Review tombstones and `DeletedWithRetainedHide` tombstones; strictly excludes `hiddenByApiTokenId` (referencing ephemeral `api_tokens`).
- **Secondary Operator CLI Escape Hatch (`scripts/backup-raw.sh`):** Runs `pg_dump --table=...` **only** for pure non-PII domain tables (`cocktails`, `recipe_items`, `cocktail_photos`, `canonical_ingredients`, `stocked_bottles`, `reviews`, `review_hides`, `promotion_mode_settings`, `promotion_cocktail_overrides`) AND exports `user_profiles` via a column-filtered SQL projection `COPY (SELECT id, google_sub, display_name, avatar_hash16, created_at, updated_at FROM user_profiles) TO STDOUT`—**omitting `verified_email`** so all foreign keys remain valid with **zero email leakage**—alongside an S3/R2 `media/` sync.
- **Strictly Excluded (`0` Occurrences in Both Export Paths):**
  - `guest_access_policy` (**House Code** hashes, ciphertexts, nonces, and **Access Epoch** signing state).
  - `user_profiles.verified_email` (**0 guest or Co-Host email addresses**) and all Google OAuth access/refresh/ID tokens.
  - `user_sessions` (active Co-Host / Google identity session tokens) and **Guest Pass** cookies/secrets.
  - `display_pairing_codes` and `promotion_display_sessions` (active display credentials/hashes and **Rolling QR Tokens**).
  - `api_tokens` (raw **API Token** secrets, prefixes, `SHA-256` hashes, and `review_hides.hidden_by_api_token_id`).
  - `rate_limit_buckets`, `idempotency_keys`, `media_deletion_outbox`, and all deployment environment variables.

## Error & Failure Contract

All non-2xx HTTP responses return `ADR-004`'s standard JSON error envelope (`{ "error": { "code", "message", "retryable", "requestId", "details" } }`) with `Cache-Control: no-store` and `X-Robots-Tag: noindex, nofollow`.

| HTTP Status | `error.code` | Meaning & Scope | Retryable |
| :---: | :--- | :--- | :---: |
| `400` | `BAD_REQUEST` | Malformed `variant` enum (`thumb`\|`detail`\|`display`) or malformed `avatarHash16` / UUID path parameter (evaluated after auth; `hb_display` scope violations return `403 FORBIDDEN_SCOPE` first), or cookie-authenticated `POST /api/v1/admin/export` failing `Origin`/`Referer` CSRF verification (`details: { reason: "csrf_origin_mismatch" }`; never overloads `403 FORBIDDEN_SCOPE`). | `false` |
| `401` | `AUTH_REQUIRED` / `GUEST_PASS_EXPIRED` / `GUEST_PASS_REVOKED` / `COHOST_SESSION_EXPIRED` | Missing, expired, or epoch-revoked browser credential on gated media or export route (`NFR-001`; never redirects to HTML). | `false` |
| `401` | `DISPLAY_SESSION_REVOKED` / `DISPLAY_SESSION_EXPIRED` / `DISPLAY_SESSION_INVALID` | Revoked, 30-day idle-expired, or invalid `hb_display` on any `CTR-007` route (`REV-002 [D5]`). **Display Client MUST immediately wipe cache and show pairing screen.** | `false` |
| `401` | `API_TOKEN_INVALID` / `API_TOKEN_EXPIRED` / `API_TOKEN_REVOKED` | Missing, malformed, expired, or revoked `Authorization: Bearer` token on gated media or export route. | `false` |
| `403` | `FORBIDDEN_SCOPE` | Valid, active `hb_display` requested `thumb`/`detail`, a non-Hero photo, an ineligible/unknown Cocktail photo, a non-High-Rater/unknown avatar (evaluated **before** `404 NOT_FOUND`), or `POST /api/v1/admin/export` (`REV-002 [D5]`). **Display Client MUST NOT wipe cache.** | `false` |
| `403` | `FORBIDDEN_COHOST_REQUIRED` | Non-allowlisted Google user or Bar Guest attempted `POST /api/v1/admin/export`. | `false` |
| `403` | `API_TOKEN_ACTION_FORBIDDEN` | Any **`API Token` (including `admin`)** attempted `POST /api/v1/admin/export` (`ADR-001` §6, `ACT-003`, `FLW-005`). `details: { reason: "ADMIN_EXPORT_REQUIRES_COHOST_BROWSER" }`. | `false` |
| `404` | `NOT_FOUND` | Target `photoId` or `(userId, avatarHash16)` does not exist for an authorized non-display caller (or avatar belongs to a user with zero `visible` Reviews when queried by a Guest Pass or `read`/`write` `API Token`). Never returned before auth or before `hb_display` scope checks. | `false` |
| `429` | `RATE_LIMITED` | Exceeded `120 reads/min` per `apiTokenId` on gated media, or `<= 2 exports / 15 min` per Co-Host (in-process token bucket) on `POST /api/v1/admin/export`. Includes `Retry-After` and `X-RateLimit-*` headers. | `true` |
| `500` / `503` / `504` | `INTERNAL_ERROR` / `SERVICE_UNAVAILABLE` / `GATEWAY_TIMEOUT` | Concurrent export already running (`max 1`, returns `Retry-After: 30`), or transient R2/PostgreSQL unavailability. *(In-process `processAndUploadCocktailPhoto` also throws `413 PAYLOAD_TOO_LARGE`, `415 UNSUPPORTED_MEDIA_TYPE`, `422 VALIDATION_ERROR`, and `503 SERVICE_UNAVAILABLE` + `Retry-After: 5` on `max 2` `sharp` semaphore saturation, surfaced via `CTR-004`.)* | `true` |

## Compatibility & Versioning

- **API Versioning (`/api/v1/`):** Removing variants (`thumb`, `detail`, `display`), altering immutable `ETag` semantics, or breaking the `401` vs. `403` display boundary requires `/api/v2/` (`ADR-004`).
- **Export Archive Schema Versioning (`manifest.json`):** `manifest.json` declares `"schemaVersion": "home-bar-export/v1"` and is always written as the final `.tar.gz` member. Additive fields in `data.json` remain backwards-compatible within `v1`; structural breaking changes bump `schemaVersion` to `"home-bar-export/v2"` while preserving import compatibility for `v1` archives (`NFR-004`).
- **OpenAPI 3.1 Publication:** `CTR-007`'s three external HTTP routes (`GET /api/v1/media/cocktails/{photoId}/{variant}`, `GET /api/v1/media/avatars/{userId}/{avatarHash16}`, and `POST /api/v1/admin/export`), binary `image/webp` and `application/gzip` responses, credential requirements, and error envelopes are published in the gated `GET /api/v1/openapi.json` specification (`ADR-004`); `/api/v1/cocktails/{cocktailId}/photos*` routes are published exclusively by `CTR-004`.
