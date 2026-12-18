---
id: CTR-005
type: ctr
title: "Reviews and Moderation API"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-002, ADR-004]
  informed_by: [RFC-001]
---

# CTR-005: Reviews and Moderation API

## Overview

`CTR-005` defines the HTTP/JSON interface exposed by `CMP-003` (*Reviews and Moderation*) for reading `visible` **Reviews** and **Aggregate Ratings**, authoring and self-deleting Reviews as a Google-authenticated **Bar Guest** (`ACT-002`) or **Household Co-Host** (`ACT-001`), and moderating Reviews (reading `hidden` Reviews, soft-hiding, un-hiding, hard-deleting, and fulfilling guest removal requests) as a Household Co-Host or `admin`-scoped **API Client** (`ACT-003`). It also specifies the in-process TypeScript read projections consumed by `CMP-002` (*Catalog and Inventory*) and `CMP-004` (*Promotion Mode Engine and Display Client*) inside the single-origin monolith (`ADR-001`).

All HTTP endpoints conform strictly to `ADR-002` authentication/scope boundaries and `ADR-004` `/api/v1/` `camelCase` JSON conventions, error envelope, pagination, and rate limiting.

## Interface Definition

- **Protocol:** HTTPS REST JSON (`Content-Type: application/json; charset=utf-8`) under `/api/v1/`, plus in-process TypeScript service projections within `home-bar-app`.
- **Mandatory Response Headers (`ADR-004`):** Every response includes `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, `Cache-Control: no-store`, and `Vary: Authorization, Cookie`. Successful `API Token` responses also include `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset`.
- **CSRF & Credential Isolation (`ADR-002`):** Cookie-authenticated mutations (`PUT`, `POST`, `DELETE`) enforce `SameSite=Lax` plus exact-origin `Origin` / `Referer` verification. Requests with `Authorization: Bearer <token>` are evaluated strictly as `ACT-003` (`API Client`) with zero fallback to browser cookies.
- **Auth-Before-Scope Invariant (`ADR-004`, `REV-002 [D5]`):** Any request presenting a `Promotion Display Session` (`hb_display`) validates revocation and 30-day idle expiry **first** (`401 DISPLAY_SESSION_REVOKED` / `DISPLAY_SESSION_EXPIRED` / `DISPLAY_SESSION_INVALID`) before rejecting active display sessions with `403 FORBIDDEN_SCOPE` (ensuring a client bug never wipes a healthy TV/tablet).

### HTTP Endpoint Matrix

| Operation | Method & Path | Authorized Callers | Explicitly Rejected Callers |
| :--- | :--- | :--- | :--- |
| List visible Reviews & Aggregate Rating | `GET /api/v1/cocktails/{cocktailId}/reviews` | `COHOST_BROWSER`, `GUEST_PASS`, `API_TOKEN` (`read`, `write`, `admin`) | Unauthenticated / expired or revoked Guest Pass / non-allowlisted Google user without Guest Pass (`401`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Upsert own Review (any Cocktail) | `PUT /api/v1/cocktails/{cocktailId}/reviews/me` | `COHOST_BROWSER`, `GUEST_PASS` + `hb_identity` (`BAR_GUEST_AUTH`) | Anonymous `GUEST_PASS` (`401 GOOGLE_AUTH_REQUIRED`); expired/revoked Guest Pass even with `hb_identity` (`401 GUEST_PASS_*`); **any `API_TOKEN` including `admin`** (`403 API_TOKEN_ACTION_FORBIDDEN`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Self-delete own Review (retains hide) | `DELETE /api/v1/cocktails/{cocktailId}/reviews/me` | `COHOST_BROWSER`, `GUEST_PASS` + `hb_identity` (`BAR_GUEST_AUTH`) | Anonymous `GUEST_PASS` (`401 GOOGLE_AUTH_REQUIRED`); expired/revoked Guest Pass (`401 GUEST_PASS_*`); **any `API_TOKEN` including `admin`** (`403 API_TOKEN_ACTION_FORBIDDEN`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| List Reviews for moderation (`visible` & `hidden`) | `GET /api/v1/moderation/reviews` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); `GUEST_PASS` / non-allowlisted Google user (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Soft-hide Review (creates/keeps retained hide) | `POST /api/v1/reviews/{reviewId}/hide` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host browser (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Un-hide Review (clears retained hide) | `POST /api/v1/reviews/{reviewId}/unhide` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host browser (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Hard-delete Review (clears retained hide) | `DELETE /api/v1/reviews/{reviewId}` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host targeting another user's Review (`403 FORBIDDEN_NOT_OWNER`); non-Co-Host targeting own Review via admin route (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Bulk hard-delete guest Reviews & trigger profile cleanup | `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | Missing `confirm=true` (`409 CONFIRMATION_REQUIRED`); `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host browser (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |

### In-Process Read Projections (Consumed by `CMP-002` & `CMP-004`)

| Function Signature | Consumer(s) | Purpose & Freshness |
| :--- | :--- | :--- |
| `getAggregateRatings(cocktailIds: string[]): Promise<Map<string, AggregateRating>>` | `CMP-002`, `CMP-004` | Live indexed SQL aggregation over `visibility = 'visible'` Reviews (`DOM-005`). |
| `listVisibleReviews(cocktailId: string, opts: { limit, offset, sort, viewerUserId? }): Promise<VisibleReviewsPage>` | `CMP-002` | Server-side RSC read of `visible` Reviews, live `aggregate`, and optional `viewerReview` for Cocktail detail page SSR without an internal HTTP round-trip (`NFR-002`). |
| `getEligibleHighRaterComments(cocktailIds: string[]): Promise<Map<string, HighRaterComment[]>>` | `CMP-004` | Returns `visible`, `rating >= 4.0`, non-empty trimmed comments ordered deterministically by `rating_half_stars DESC, updated_at DESC, id ASC` for Promotion Deck assembly and strong `ETag` hashing within `<= 60s` (`NFR-003`, `ADR-004`). |
| `getCocktailTotalReviewCount(cocktailId: string): Promise<number>` | `CMP-002` | Returns total (`visible` + `hidden`) Review count for the Co-Host Cocktail-deletion warning dialog (`FLW-001`, `REV-002 [G6]`). |

## Request / Event Schema

### 1. `GET /api/v1/cocktails/{cocktailId}/reviews` (Query Parameters)

| Parameter | Type | Default | Constraints |
| :--- | :--- | :--- | :--- |
| `limit` | Integer | `50` | `1–100`; values outside range or non-integers fail with `422 VALIDATION_ERROR` (never clamped, `ADR-004`). |
| `offset` | Integer | `0` | `>= 0`; negative or non-integer values fail with `422 VALIDATION_ERROR`. |
| `sort` | String | `"-updatedAt"` | Allowlist: `"-updatedAt"`, `"updatedAt"`, `"-rating"`, `"rating"`. Unknown keys fail with `422 VALIDATION_ERROR`. |

### 2. `PUT /api/v1/cocktails/{cocktailId}/reviews/me` (Request Body)

```json
{
  "rating": 4.5,
  "comment": "Crisp citrus finish and great balance with Empress 1908."
}
```

**Validation Rules (`422 VALIDATION_ERROR` with `details.fields`):**

- `rating` (required, number): Must be finite, `>= 1.0`, `<= 5.0`, and an exact `0.5` increment (`rating * 2` is an integer in `[2, 10]`). Values such as `0.5`, `3.3`, `5.5`, strings, or `null` are rejected.
- `comment` (optional, string or `null`): Trimmed of leading/trailing whitespace, Unicode NFC-normalized, and stripped of ASCII control characters (`\x00–\x08`, `\x0B–\x0C`, `\x0E–\x1F`, `\x7F`; `\n` preserved). Empty or whitespace-only values normalize to `null`. Maximum `1000` Unicode code points after trimming. Stored strictly as plain text (no HTML markup executed or rendered).
- Works identically on both **Makeable** and un-Makeable Cocktails (`conceptual-domain.md` Rule 3).
- Idempotent upsert: if the caller already has a Review on `cocktailId`, updates it in place; if a `review_hides` row exists for `(cocktailId, authorUserId)` (either on an existing hidden Review or after the author previously self-deleted a hidden Review), the saved Review starts/remains `visibility: "hidden"` (`REV-002 [B1]`, `NFR-001`).

### 3. `DELETE /api/v1/cocktails/{cocktailId}/reviews/me`

- No request body. Removes the authenticated author's Review row for `cocktailId` while strictly retaining any active `review_hides` record for `(cocktailId, authorUserId)`.

### 4. `GET /api/v1/moderation/reviews` (Query Parameters)

| Parameter | Type | Default | Constraints |
| :--- | :--- | :--- | :--- |
| `cocktailId` | UUID string | *(omitted)* | Optional filter by Cocktail ID (invalid UUID format → `422 VALIDATION_ERROR`). |
| `visibility` | Enum string | `"all"` | Allowlist: `"all"`, `"visible"`, `"hidden"`. Unknown values → `422 VALIDATION_ERROR`. |
| `authorId` | UUID string | *(omitted)* | Optional filter by `author_user_id` (`DOM-001`). |
| `limit` | Integer | `50` | `1–100` (strict `422` outside range). |
| `offset` | Integer | `0` | `>= 0` (strict `422` if negative). |
| `sort` | String | `"-updatedAt"` | Allowlist: `"-updatedAt"`, `"updatedAt"`, `"-createdAt"`, `"createdAt"`, `"-rating"`, `"rating"`. |

### 5. `POST /api/v1/reviews/{reviewId}/hide` (Request Body — Optional)

```json
{
  "reason": "Off-topic spam comment"
}
```

- `reason` (optional, string or `null`): Trimmed plain text, max `250` Unicode code points (`> 250` → `422 VALIDATION_ERROR`). Empty body (`{}` or omitted) is valid.

### 6. `POST /api/v1/reviews/{reviewId}/unhide`, `DELETE /api/v1/reviews/{reviewId}`, and `DELETE /api/v1/moderation/users/{userId}/reviews`

- `POST /api/v1/reviews/{reviewId}/unhide`: No request body. Idempotently clears the `review_hides` row and sets `visibility = "visible"`.
- `DELETE /api/v1/reviews/{reviewId}`: No request body. Permanently removes the Review and clears any `review_hides` row for `(cocktailId, authorUserId)`.
- `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true`: Requires explicit query parameter `confirm=true` (omitting or passing any other value returns `409 CONFIRMATION_REQUIRED` per `ADR-004` / `REV-004 [D6]`). Permanently removes all `reviews` and `review_hides` rows for `userId` and triggers `DOM-001` User Profile cleanup (`REV-002 [D6]`).

## Response / Ack Schema

**Zero PII Guarantee (`NFR-001`):** Every `author` object across all responses exposes **only** `userId`, `displayName`, and Home Bar-held gated `avatarUrl` (`/api/v1/media/avatars/{userId}/{avatarHash16}` or `null`). Guest or Co-Host email addresses and raw Google `googleusercontent.com` URLs never appear.

### 1. `GET /api/v1/cocktails/{cocktailId}/reviews` (`200 OK`)

Returns **only** `visibility: "visible"` Reviews in `items`. When the caller is a Google-authenticated browser user who has an existing Review on `cocktailId`, `viewerReview` returns that author's own Review content so the Review Form prefills for self-edit/self-delete (always `null` for anonymous Guest Pass and `API Token` callers; never exposes Co-Host `reason` notes or other users' hidden Reviews).

```json
{
  "cocktailId": "0194b8c2-1111-7a00-8000-000000000010",
  "aggregate": {
    "averageRating": 4.3,
    "reviewCount": 12
  },
  "viewerReview": {
    "id": "0194b8c2-2222-7a00-8000-000000000042",
    "rating": 4.5,
    "comment": "Crisp citrus finish and great balance with Empress 1908.",
    "visibility": "visible",
    "createdAt": "2026-12-18T19:10:00Z",
    "updatedAt": "2026-12-18T19:15:00Z"
  },
  "items": [
    {
      "id": "0194b8c2-2222-7a00-8000-000000000042",
      "cocktailId": "0194b8c2-1111-7a00-8000-000000000010",
      "author": {
        "userId": "0194b8c2-3333-7a00-8000-000000000007",
        "displayName": "Alex Rivera",
        "avatarUrl": "/api/v1/media/avatars/0194b8c2-3333-7a00-8000-000000000007/9f86d081884c7d65"
      },
      "rating": 4.5,
      "comment": "Crisp citrus finish and great balance with Empress 1908.",
      "createdAt": "2026-12-18T19:10:00Z",
      "updatedAt": "2026-12-18T19:15:00Z"
    }
  ],
  "pagination": {
    "limit": 50,
    "offset": 0,
    "total": 12,
    "hasMore": false
  }
}
```

*When a Cocktail has 0 `visible` Reviews, `aggregate` serializes as `{ "averageRating": null, "reviewCount": 0 }` and `items` as `[]`.*

### 2. `PUT /api/v1/cocktails/{cocktailId}/reviews/me` (`201 Created` on insert / `200 OK` on update)

```json
{
  "review": {
    "id": "0194b8c2-2222-7a00-8000-000000000042",
    "cocktailId": "0194b8c2-1111-7a00-8000-000000000010",
    "author": {
      "userId": "0194b8c2-3333-7a00-8000-000000000007",
      "displayName": "Alex Rivera",
      "avatarUrl": "/api/v1/media/avatars/0194b8c2-3333-7a00-8000-000000000007/9f86d081884c7d65"
    },
    "rating": 4.5,
    "comment": "Crisp citrus finish and great balance with Empress 1908.",
    "visibility": "visible",
    "createdAt": "2026-12-18T19:10:00Z",
    "updatedAt": "2026-12-18T19:15:00Z"
  },
  "aggregate": {
    "averageRating": 4.3,
    "reviewCount": 12
  }
}
```

### 3. `DELETE /api/v1/cocktails/{cocktailId}/reviews/me` (`200 OK`)

```json
{
  "deleted": true,
  "cocktailId": "0194b8c2-1111-7a00-8000-000000000010",
  "aggregate": {
    "averageRating": 4.2,
    "reviewCount": 11
  }
}
```

### 4. `GET /api/v1/moderation/reviews` (`200 OK`)

```json
{
  "items": [
    {
      "id": "0194b8c2-2222-7a00-8000-000000000099",
      "cocktailId": "0194b8c2-1111-7a00-8000-000000000010",
      "cocktailName": "Aviation",
      "author": {
        "userId": "0194b8c2-3333-7a00-8000-000000000088",
        "displayName": "Jordan Lee",
        "avatarUrl": null
      },
      "rating": 1.0,
      "comment": "Spam link test",
      "visibility": "hidden",
      "moderation": {
        "hiddenAt": "2026-12-18T19:30:00Z",
        "hiddenByActorType": "cohost",
        "reason": "Off-topic spam comment"
      },
      "createdAt": "2026-12-18T19:20:00Z",
      "updatedAt": "2026-12-18T19:20:00Z"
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

### 5. `POST /api/v1/reviews/{reviewId}/hide` & `POST /api/v1/reviews/{reviewId}/unhide` (`200 OK`)

Returns the updated moderation Review object (with `moderation: { hiddenAt, hiddenByActorType, reason }` on `hide` or `moderation: null` on `unhide`) plus the recomputed Cocktail `aggregate`:

```json
{
  "review": {
    "id": "0194b8c2-2222-7a00-8000-000000000099",
    "cocktailId": "0194b8c2-1111-7a00-8000-000000000010",
    "cocktailName": "Aviation",
    "author": {
      "userId": "0194b8c2-3333-7a00-8000-000000000088",
      "displayName": "Jordan Lee",
      "avatarUrl": null
    },
    "rating": 1.0,
    "comment": "Spam link test",
    "visibility": "hidden",
    "moderation": {
      "hiddenAt": "2026-12-18T19:30:00Z",
      "hiddenByActorType": "cohost",
      "reason": "Off-topic spam comment"
    },
    "createdAt": "2026-12-18T19:20:00Z",
    "updatedAt": "2026-12-18T19:20:00Z"
  },
  "aggregate": {
    "averageRating": 4.3,
    "reviewCount": 12
  }
}
```

### 6. `DELETE /api/v1/reviews/{reviewId}` (`200 OK`)

```json
{
  "deleted": true,
  "reviewId": "0194b8c2-2222-7a00-8000-000000000099",
  "cocktailId": "0194b8c2-1111-7a00-8000-000000000010",
  "clearedRetainedHide": true,
  "aggregate": {
    "averageRating": 4.3,
    "reviewCount": 12
  }
}
```

### 7. `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` (`200 OK`)

```json
{
  "userId": "0194b8c2-3333-7a00-8000-000000000088",
  "deletedReviewCount": 3,
  "clearedHideCount": 1,
  "affectedCocktailIds": [
    "0194b8c2-1111-7a00-8000-000000000010",
    "0194b8c2-1111-7a00-8000-000000000022"
  ],
  "userProfileCleanupTriggered": true
}
```

## Error & Failure Contract

All non-2xx responses use the `ADR-004` standard JSON error envelope (`{ "error": { "code", "message", "retryable", "requestId", "details" } }`). Clients must branch exclusively on `error.code` and retry **only** when `error.retryable === true`.

| Code / Condition | Meaning | Retryable |
| :--- | :--- | :--- |
| `400 BAD_REQUEST` | Malformed JSON payload or unparseable query parameter syntax. | `false` |
| `401 AUTH_REQUIRED` | No valid credential supplied on a gated Review or moderation route (`NFR-001`). | `false` |
| `401 GUEST_PASS_EXPIRED` | Guest Pass exceeded its 24-hour TTL (blocks reads and Review writes even if `hb_identity` is present). | `false` |
| `401 GUEST_PASS_REVOKED` | Guest Pass invalidated by a House Code rotation (`Access Epoch` mismatch). | `false` |
| `401 COHOST_SESSION_EXPIRED` | `hb_identity` session exceeded max/idle lifetime or was ended by `COHOST_SESSION_GENERATION` sign-out-all (`ADR-002`). | `false` |
| `401 GOOGLE_AUTH_REQUIRED` | Anonymous `GUEST_PASS` holder attempted `PUT` or `DELETE .../reviews/me` without an active Google `hb_identity` session (`NFR-001`). | `false` |
| `401 API_TOKEN_INVALID` / `API_TOKEN_EXPIRED` / `API_TOKEN_REVOKED` | Missing, malformed, unknown, expired, or revoked `Authorization: Bearer` `API Token` (`NFR-001`, `ADR-002`). | `false` |
| `401 DISPLAY_SESSION_INVALID` / `DISPLAY_SESSION_REVOKED` / `DISPLAY_SESSION_EXPIRED` | Revoked, idle-expired (`> 30 days`), or invalid `Promotion Display Session` detected prior to scope checks (`REV-002 [D5]`). | `false` |
| `403 FORBIDDEN_COHOST_REQUIRED` | Non-allowlisted Google user (or user removed from `COHOST_ALLOWLIST`) attempted a moderation endpoint (`GET /moderation/reviews`, `hide`, `unhide`, `DELETE /reviews/{id}` on own Review, or bulk guest removal). | `false` |
| `403 FORBIDDEN_NOT_OWNER` | Non-Co-Host user attempted to edit or delete another user's Review (`NFR-001`). | `false` |
| `403 FORBIDDEN_SCOPE` | Active, valid `Promotion Display Session` called any `CTR-005` endpoint (display must **not** wipe cached slides, `REV-002 [D5]`). | `false` |
| `403 API_TOKEN_INSUFFICIENT_SCOPE` | `read` or `write` `API Token` called an `admin`-only moderation endpoint (`GET /moderation/reviews`, `hide`, `unhide`, `DELETE /reviews/{id}`, or bulk guest removal). `details: { requiredScope: "admin", actualScope }`. | `false` |
| `403 API_TOKEN_ACTION_FORBIDDEN` | **Any `API Token` (including `admin`)** attempted `PUT` or `DELETE /api/v1/cocktails/{cocktailId}/reviews/me` (`ADR-002` Hard Ban 3, `RFC-001`). `details: { reason: "review_authorship_requires_google_profile" }`. | `false` |
| `404 NOT_FOUND` | Target `cocktailId`, `reviewId`, caller's active Review on `DELETE .../reviews/me`, or `userId` does not exist (never returned in place of `401`). | `false` |
| `409 CONFIRMATION_REQUIRED` | `DELETE /api/v1/moderation/users/{userId}/reviews` omitted `?confirm=true` (`ADR-004`, `REV-004 [D6]`). | `false` |
| `422 VALIDATION_ERROR` | Rating outside `1.0–5.0` or not a `0.5`-star step, comment `> 1000` chars, moderation `reason > 250` chars, invalid UUID, out-of-range `limit`/`offset`, or unknown `sort`/`visibility` value. `details: { fields: [...] }`. | `false` |
| `429 RATE_LIMITED` | Per-token or per-IP rate-limit quota exceeded (`ADR-004` Section 3.2: `120 req/min` reads, `30 req/min` mutations, `<= 20/15m` failed token attempts). Includes `Retry-After` header and `details: { retryAfterSeconds, bucket }`. | `true` |
| `500 INTERNAL_ERROR` / `503 SERVICE_UNAVAILABLE` | Unexpected server error or transient PostgreSQL unavailability; database transaction rolled back cleanly with zero partial moderation state. | `true` |

## Compatibility & Versioning

- **Path-Prefix Major Versioning (`ADR-004`):** Served under `/api/v1/` and published in the gated OpenAPI 3.1 schema at `GET /api/v1/openapi.json` (accessible only to `read`+ `API Tokens` and `COHOST_BROWSER` sessions).
- **Non-Breaking Evolution:** Adding optional request fields (e.g., future moderation metadata), additive JSON response fields, or new `sort` / filter options is backward-compatible within `v1`; clients must ignore unknown JSON fields.
- **Breaking Changes:** Removing or renaming fields, altering rating granularity (`1.0–5.0` in `0.5` steps), changing error codes, or relaxing `API Token` / `Promotion Display Session` authorization boundaries requires `/api/v2/` and an upstream design amendment.
- **Retry & Idempotency Guarantees:** `GET`, `PUT .../reviews/me`, `POST .../hide`, and `POST .../unhide` are idempotent and safe to retry on `5xx`/`429` responses. `DELETE .../reviews/me` and `DELETE /reviews/{reviewId}` return `200 OK` on first removal and `404 NOT_FOUND` on subsequent calls (`ADR-004` Section 1.7).
