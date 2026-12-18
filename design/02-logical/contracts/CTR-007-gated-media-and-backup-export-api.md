---
id: CTR-007
type: ctr
title: "Gated Media and Backup Export API"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CTR-007: Gated Media and Backup Export API

## Overview

`CTR-007` defines the `/api/v1/` HTTP endpoints exposed by `CMP-005` (*Gated Media and Portable Export*) for:

1. **Cocktail Photo Upload & Deletion (`POST` / `DELETE /api/v1/cocktails/{cocktailId}/photos*`):** Synchronous `multipart/form-data` binary upload (`<= 10 MB`, magic-byte validated, WebP derivative generation per `ADR-003` and `REV-004 [D4]`) and transactional deletion coordinating Hero Photo promotion (`DOM-003`) and `media_deletion_outbox` cleanup.
2. **Gated Media Delivery (`GET /api/v1/media/cocktails/{photoId}/{variant}` and `GET /api/v1/media/avatars/{userId}/{avatarHash16}`):** Uniform authenticated same-origin WebP streaming with `Cache-Control: private` and `ETag` / `304` short-circuiting for browser cookies (**Guest Pass**, **Household Co-Host**, **Promotion Display Session**) and `Authorization: Bearer` **API Clients** (`read`+)—resolving the media delivery portion of **`REV-004 [D2]`** while enforcing `REV-002 [D5]` display isolation.
3. **On-Demand Portable Backup Export (`POST /api/v1/admin/export`):** Streaming open-format `.tar.gz` household backup containing `manifest.json`, allowlisted `data.json`, and `media/` derivatives while strictly excluding all ephemeral secrets, credentials, and email addresses (`NFR-004`, `ADR-001`, `ADR-002`).

All JSON responses and error envelopes conform to `ADR-004` (`/api/v1/`, `camelCase`, ISO-8601 UTC `Z`, `X-Request-Id`, `X-Robots-Tag: noindex, nofollow`).

## Interface Definition

- **Protocol:** HTTPS/TLS REST (`multipart/form-data` for uploads, `application/json; charset=utf-8` for metadata/errors, `image/webp` for gated media streams, `application/gzip` for portable backup exports).
- **Global Security Headers:** Every response carries `X-Robots-Tag: noindex, nofollow` and `X-Request-Id: <req-id>`. Every error response (`4xx`/`5xx`) returns `Content-Type: application/json; charset=utf-8` and `Cache-Control: no-store` (never an HTML login redirect on API or media routes per `NFR-001`).

### Operations & Authorization Matrix

| Operation | Allowed Credentials | Caching & Headers | Rate Limit / Concurrency |
| :--- | :--- | :--- | :--- |
| `POST /api/v1/cocktails/{cocktailId}/photos` | **`COHOST_BROWSER`** (CSRF-checked) OR **`API Token` (`write` \| `admin`)** | `Cache-Control: no-store`, `Vary: Authorization, Cookie`; supports optional `Idempotency-Key` (`ADR-004`) | `10 uploads / min` per Co-Host ID or `apiTokenId`; `max 2` concurrent `sharp` transforms |
| `DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}` | **`COHOST_BROWSER`** (CSRF-checked) OR **`API Token` (`write` \| `admin`)** | `Cache-Control: no-store`, `Vary: Authorization, Cookie` | `30 req / min` (burst `10`) per `apiTokenId` |
| `GET /api/v1/media/cocktails/{photoId}/{variant}` | **`Guest Pass`** \| **`COHOST_BROWSER`** \| **`API Token` (`read`+)** \| **`DISPLAY_SESSION`** *(Hero Photos of currently eligible Promotion Deck Cocktails ONLY)* | `Cache-Control: private, max-age=900, must-revalidate`, `Vary: Cookie, Authorization`, `ETag: "c-{photoId}-{variant}"`, `Content-Type: image/webp`, `Content-Disposition: inline`, `X-Content-Type-Options: nosniff` | `120 req / min` (burst `30`) per `apiTokenId` (`5m`-throttled `last_used_at`) |
| `GET /api/v1/media/avatars/{userId}/{avatarHash16}` | **`Guest Pass`** / **`API Token` (`read`\|`write`)** *(authors with `>= 1` `visible` Review)* \| **`COHOST_BROWSER`** / **`API Token` (`admin`)** *(all stored avatars)* \| **`DISPLAY_SESSION`** *(eligible High-Rater Comment authors ONLY)* | `Cache-Control: private, max-age=900, must-revalidate`, `Vary: Cookie, Authorization`, `ETag: "a-{avatarHash16}"`, `Content-Type: image/webp`, `Content-Disposition: inline`, `X-Content-Type-Options: nosniff` | `120 req / min` (burst `30`) per `apiTokenId` (`5m`-throttled `last_used_at`) |
| `POST /api/v1/admin/export` | **`COHOST_BROWSER`** (CSRF-checked) OR **`API Token` (`admin` ONLY)** | `Cache-Control: no-store`, `Content-Type: application/gzip`, `Content-Disposition: attachment; filename="home-bar-backup-<utc>.tar.gz"`, `Vary: Authorization, Cookie` | `<= 2 exports / 15 min` per actor; **`max 1` concurrent export stream** per instance |

### Mandatory Media Auth-Before-ETag & Display Isolation Rules (`REV-002 [D5]`, `REV-004 [D2]`)

1. **Auth Before `If-None-Match`:** Server-side credential verification and eligibility scoping **always** execute before checking `If-None-Match` or opening an R2 stream. A revoked Guest Pass, revoked/expired `API Token`, or revoked `Promotion Display Session` NEVER receives `304 Not Modified`.
2. **No Credential Mixing (`ADR-002`):** If `Authorization: Bearer` is present, the route evaluates **only** the `API Token` and never falls back to cookies.
3. **Display Session Evaluation Order (`REV-002 [D5]`):** When `hb_display` is presented on a media route, the server verifies session validity/revocation/30-day idle expiry **first** (`401 DISPLAY_SESSION_REVOKED | DISPLAY_SESSION_EXPIRED | DISPLAY_SESSION_INVALID` → Display Client wipes cache), and **second** verifies narrow Promotion Mode scope:
   - On `/api/v1/media/cocktails/{photoId}/{variant}`: `photoId` MUST be `is_hero = true` for a Cocktail currently eligible in the Promotion Deck (`Makeable`, not excluded); requesting any non-Hero photo or ineligible Cocktail photo returns **`403 FORBIDDEN_SCOPE`** (does **not** wipe the display).
   - On `/api/v1/media/avatars/{userId}/{avatarHash16}`: `userId` MUST currently author at least one `visible`, `>= 4.0`-star, non-empty High-Rater Comment on a currently eligible Promotion Deck Cocktail; otherwise returns **`403 FORBIDDEN_SCOPE`** (does **not** wipe the display).
4. **Why `POST /api/v1/admin/export` Requires `admin` Scope for API Tokens:** Portable backups include both `visible` and `hidden` Reviews plus retained moderation hides (`ADR-001`), which are `admin`-only operational reads under `NFR-001` and `RFC-001`. `read` and `write` tokens receive `403 API_TOKEN_INSUFFICIENT_SCOPE`.

## Request / Event Schema

### 1. `POST /api/v1/cocktails/{cocktailId}/photos` (`REV-004 [D4]`)

`Content-Type: multipart/form-data` with optional `Idempotency-Key` header (`<= 128` ASCII characters, cached `24h` per `ADR-004`):

| Form Part | Type | Required | Validation Constraints |
| :--- | :--- | :---: | :--- |
| `file` | Binary file | Yes | Max `10,485,760` bytes (`10 MB`); magic bytes + full decode verified as JPEG, PNG, still WebP, or HEIC/HEIF; header dimensions `> 0`, max edge `<= 10,000 px`, total pixels `<= 40,000,000` (`40 MP`). |
| `isHero` | String (`"true"` \| `"false"`) | No | Optional. If omitted and the Cocktail currently has `0` photos, defaults to `true` (`conceptual-domain.md` Rule 6). If `"true"` on a Cocktail with existing photos, atomically demotes the prior Hero Photo and designates the new photo as Hero. |
| `displayOrder` | String (integer `>= 0`) | No | Optional gallery sort position; defaults to appending after the current maximum `displayOrder`. |

### 2. `DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}`

No request body. Path parameters `cocktailId` and `photoId` are UUIDv7 strings.

### 3. `GET /api/v1/media/cocktails/{photoId}/{variant}`

No request body.
- `photoId`: UUIDv7 string.
- `variant`: enum `thumb` | `detail` | `display` (any other value returns `400 BAD_REQUEST` after auth).
- Optional request header: `If-None-Match: "c-{photoId}-{variant}"`.

### 4. `GET /api/v1/media/avatars/{userId}/{avatarHash16}`

No request body.
- `userId`: UUIDv7 string.
- `avatarHash16`: exact 16 lowercase hexadecimal characters (`^[0-9a-f]{16}$`; malformed format returns `400 BAD_REQUEST` after auth).
- Optional request header: `If-None-Match: "a-{avatarHash16}"`.

### 5. `POST /api/v1/admin/export`

Empty request body (or `{}`). Authenticated via `COHOST_BROWSER` (with `Origin`/`Referer` CSRF check per `ADR-002`) or `Authorization: Bearer <admin-token>`.

## Response / Ack Schema

### 1. `POST /api/v1/cocktails/{cocktailId}/photos` — `201 Created`

```json
{
  "photoId": "019b31b0-9911-7e20-b123-abcdef012345",
  "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
  "isHero": true,
  "displayOrder": 0,
  "variants": {
    "thumb": {
      "url": "/api/v1/media/cocktails/019b31b0-9911-7e20-b123-abcdef012345/thumb",
      "width": 640,
      "height": 427,
      "byteSize": 68420,
      "mimeType": "image/webp"
    },
    "detail": {
      "url": "/api/v1/media/cocktails/019b31b0-9911-7e20-b123-abcdef012345/detail",
      "width": 1200,
      "height": 800,
      "byteSize": 182310,
      "mimeType": "image/webp"
    },
    "display": {
      "url": "/api/v1/media/cocktails/019b31b0-9911-7e20-b123-abcdef012345/display",
      "width": 2048,
      "height": 1365,
      "byteSize": 412900,
      "mimeType": "image/webp"
    }
  },
  "createdAt": "2026-12-18T21:10:00Z"
}
```

### 2. `DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}` — `200 OK`

```json
{
  "deletedPhotoId": "019b31b0-9911-7e20-b123-abcdef012345",
  "cocktailId": "019b31a4-7b20-7c10-9c42-1a2b3c4d5e6f",
  "newHeroPhotoId": "019b31b4-2200-7d10-a011-112233445566",
  "remainingPhotoCount": 2
}
```

*Note:* When the deleted photo was the Cocktail's last photo, `newHeroPhotoId` is `null` and `remainingPhotoCount` is `0`; the Cocktail remains browsable in the Catalog Viewer with a placeholder and drops from Promotion Mode on the next `30s` check-in (`conceptual-domain.md` Rules 6 & 8). All 3 derivative keys are enqueued in `media_deletion_outbox` atomically inside the delete transaction (`ADR-003`).

### 3. `GET /api/v1/media/cocktails/{photoId}/{variant}` & `GET /api/v1/media/avatars/{userId}/{avatarHash16}` — `200 OK` or `304 Not Modified`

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

On matching `If-None-Match` (after auth passes), returns `304 Not Modified` with empty body and identical `Cache-Control`, `ETag`, `Vary`, `X-Robots-Tag`, and `X-Request-Id` headers (zero R2 read).

### 4. `POST /api/v1/admin/export` — `200 OK` (Streaming `.tar.gz`)

```http
HTTP/1.1 200 OK
Content-Type: application/gzip
Content-Disposition: attachment; filename="home-bar-backup-2026-12-18T21-20-00Z.tar.gz"
Cache-Control: no-store
Vary: Authorization, Cookie
X-Robots-Tag: noindex, nofollow
X-Request-Id: req_01JFK8B9M1N2P3Q4R5S6T7U8V9
```

**Archive Layout & Schema (`home-bar-export/v1` per `ADR-001` & `NFR-004`):**

```text
home-bar-backup-2026-12-18T21-20-00Z.tar.gz
├── manifest.json          # { schemaVersion: "home-bar-export/v1", exportedAt, counts, checksums: { path: sha256Hex } }
├── data.json              # Allowlisted UTF-8 JSON projection (never SELECT *)
└── media/
    ├── cocktails/         # <cocktailId>/<photoId>/<variant>.webp (thumb, detail, display)
    └── avatars/           # <userId>/<avatarHash16>.webp
```

- **Included in `data.json` (allowlisted explicit projection):**
  - `cocktails[]` (IDs, names, descriptions, steps/notes, attribution, tags, timestamps) and `cocktailPhotos[]` (IDs, `cocktailId`, `isHero`, `displayOrder`, variant dimensions/sizes, relative `media/cocktails/...` paths).
  - `canonicalIngredients[]` (IDs, names, categories, direct `inStock` flag), `stockedBottles[]` (IDs, `canonicalIngredientId`, brand names, `inStock`, notes), and `recipeItems[]` (`cocktailId`, `canonicalIngredientId`, `pinnedBottleId`, quantity, unit, prep notes, required flag).
  - `promotionModeSettings` (`slideDurationSeconds`, `rotateCommentsWithinSlide`, `commentRotationSeconds`, `updatedAt`) and `promotionCocktailOverrides[]` (`cocktailId`, `overrideType`, `pinOrder`, `updatedAt`).
  - `userProfiles[]` (opaque `userId`, `displayName`, relative `media/avatars/...` path or `null` — **zero email fields**), `reviews[]` (`reviewId`, `cocktailId`, `userId`, `rating`, `comment`, `visibility` including both `visible` and `hidden`, timestamps), and `retainedModerationHides[]` (`userId`, `cocktailId`, `hiddenAt`).
- **Strictly Excluded (`0` Occurrences in Archive):**
  - `guest_access_policy` (**House Code** hashes, ciphertexts, nonces, and **Access Epoch** signing state).
  - `user_profiles.verified_email` (**0 guest or Co-Host email addresses**) and all Google OAuth access/refresh/ID tokens.
  - `user_sessions` (active Co-Host / Google identity session tokens) and **Guest Pass** cookies/secrets.
  - `display_pairing_codes` and `promotion_display_sessions` (active display credentials/hashes and **Rolling QR Tokens**).
  - `api_tokens` (raw **API Token** secrets, prefixes, `SHA-256` hashes, and credential records).
  - `rate_limit_buckets`, `idempotency_keys`, `media_deletion_outbox`, and all deployment environment variables.

## Error & Failure Contract

All non-2xx responses return `ADR-004`'s standard JSON error envelope (`{ "error": { "code", "message", "retryable", "requestId", "details" } }`) with `Cache-Control: no-store` and `X-Robots-Tag: noindex, nofollow`.

| HTTP Status | `error.code` | Meaning & Scope | Retryable |
| :---: | :--- | :--- | :---: |
| `400` | `BAD_REQUEST` | Missing multipart boundary/`file` part, malformed `variant` enum (`thumb`\|`detail`\|`display`), or malformed `avatarHash16` / UUID path parameter. | `false` |
| `401` | `AUTH_REQUIRED` / `GUEST_PASS_EXPIRED` / `GUEST_PASS_REVOKED` / `COHOST_SESSION_EXPIRED` | Missing, expired, or epoch-revoked browser credential on gated media, photo mutation, or export route (`NFR-001`; never redirects to HTML). | `false` |
| `401` | `DISPLAY_SESSION_REVOKED` / `DISPLAY_SESSION_EXPIRED` / `DISPLAY_SESSION_INVALID` | Revoked, 30-day idle-expired, or invalid `hb_display` on a gated media route (`REV-002 [D5]`). **Display Client MUST immediately wipe cache and show pairing screen.** | `false` |
| `401` | `API_TOKEN_INVALID` / `API_TOKEN_EXPIRED` / `API_TOKEN_REVOKED` | Missing, malformed, expired, or revoked `Authorization: Bearer` token. | `false` |
| `403` | `FORBIDDEN_SCOPE` | Valid, active `hb_display` requested a non-Hero photo, a photo of an ineligible Cocktail, a non-High-Rater avatar, or a photo upload/delete/export endpoint (`REV-002 [D5]`). **Display Client MUST NOT wipe cache.** | `false` |
| `403` | `FORBIDDEN_COHOST_REQUIRED` | Non-allowlisted Google user or Bar Guest attempted photo upload, photo delete, or backup export. | `false` |
| `403` | `API_TOKEN_INSUFFICIENT_SCOPE` | `read` `API Token` attempted photo upload/delete (`write` required), or `read`/`write` `API Token` attempted `POST /api/v1/admin/export` (`admin` required). `details: { requiredScope, actualScope }`. | `false` |
| `404` | `NOT_FOUND` | Target `cocktailId`, `photoId`, or `(userId, avatarHash16)` does not exist (or avatar belongs to a user with zero `visible` Reviews when queried by a Guest Pass or `read`/`write` `API Token`). Never returned before auth. | `false` |
| `409` | `IDEMPOTENCY_KEY_CONFLICT` | Reused `Idempotency-Key` on `POST /api/v1/cocktails/{cocktailId}/photos` with a different upload payload/metadata. | `false` |
| `413` | `PAYLOAD_TOO_LARGE` | Uploaded `file` exceeds the `10 MB` (`10,485,760` bytes) cap (`NFR-002`). | `false` |
| `415` | `UNSUPPORTED_MEDIA_TYPE` | Missing `multipart/form-data` on upload, or magic bytes do not match JPEG, PNG, still WebP, or HEIC/HEIF (e.g., SVG, GIF, PDF, BMP). | `false` |
| `422` | `VALIDATION_ERROR` | Corrupt/unreadable image payload, image exceeds `10,000 px` edge or `40 MP` pixel cap, or invalid `isHero` / `displayOrder` multipart field. `details: { fields: [...] }`. | `false` |
| `429` | `RATE_LIMITED` | Exceeded `10 uploads/min`, `120 reads/min`, `30 mutations/min`, or `2 exports/15 min`. Includes `Retry-After` and `X-RateLimit-*` headers. | `true` |
| `500` / `503` / `504` | `INTERNAL_ERROR` / `SERVICE_UNAVAILABLE` / `GATEWAY_TIMEOUT` | Transform semaphore saturated (`max 2`, returns `Retry-After: 5`), concurrent export already running (`max 1`, returns `Retry-After: 30`), or transient R2/PostgreSQL unavailability. | `true` |

## Compatibility & Versioning

- **API Versioning (`/api/v1/`):** Additive optional multipart fields or JSON response properties on upload/delete metadata are non-breaking within `v1` (clients MUST ignore unknown JSON fields). Removing variants (`thumb`, `detail`, `display`), altering immutable `ETag` semantics, or breaking the `401` vs. `403` display boundary requires `/api/v2/` (`ADR-004`).
- **Export Archive Schema Versioning (`manifest.json`):** `manifest.json` declares `"schemaVersion": "home-bar-export/v1"`. Additive fields in `data.json` remain backwards-compatible within `v1`; structural breaking changes bump `schemaVersion` to `"home-bar-export/v2"` while preserving import compatibility for `v1` archives (`NFR-004`).
- **OpenAPI 3.1 Publication:** All `CTR-007` routes, multipart upload definitions, binary `image/webp` and `application/gzip` responses, scope requirements, and error codes are published in the gated `GET /api/v1/openapi.json` specification (`ADR-004`).
