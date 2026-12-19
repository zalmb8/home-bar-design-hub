---
id: CTR-005
type: ctr
title: "Reviews and Moderation API"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CTR-005: Reviews and Moderation API

## Overview

`CTR-005` defines the HTTP/JSON interface exposed by `CMP-003` (*Reviews and Moderation*) for reading `visible` **Reviews** and **Aggregate Ratings**, authoring and self-deleting Reviews as a Google-authenticated **Bar Guest** (`ACT-002`) or **Household Co-Host** (`ACT-001`), and moderating Reviews (reading `visible`/`hidden` Reviews and retained `review_hides` tombstones, soft-hiding, un-hiding, clearing retained hides per Cocktail, hard-deleting, and executing step-1 per-guest Review/hide removal) as a Household Co-Host or `admin`-scoped **API Client** (`ACT-003`). It also specifies the in-process TypeScript read and export projections consumed by `CMP-001` (*Access, Identity, and Pairing*), `CMP-002` (*Catalog and Inventory*), `CMP-004` (*Promotion Mode Engine and Display Client*), and `CMP-005` (*Gated Media and Portable Export*) inside the single-origin monolith (`ADR-001`).

All HTTP endpoints conform strictly to `ADR-002` authentication/scope boundaries and `ADR-004` `/api/v1/` `camelCase` JSON conventions, error envelope, pagination, and rate limiting.

## Interface Definition

- **Protocol:** HTTPS REST JSON (`Content-Type: application/json; charset=utf-8`) under `/api/v1/`, plus in-process TypeScript service projections within `home-bar-app`.
- **Mandatory Response Headers (`ADR-004`):** Every response includes `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, `Cache-Control: no-store`, and `Vary: Authorization, Cookie`. Successful `API Token` responses also include `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset`.
- **CSRF & Credential Isolation (`ADR-002`):** Cookie-authenticated mutations (`PUT`, `POST`, `DELETE`) enforce `SameSite=Lax` plus exact-origin `Origin` / `Referer` verification (mismatches return `400 BAD_REQUEST` with `details: { reason: "csrf_origin_mismatch" }`, never overloading `403 FORBIDDEN_SCOPE`). Requests with `Authorization: Bearer <token>` are evaluated strictly as `ACT-003` (`API Client`) with zero fallback to browser cookies.
- **Auth-Before-Scope Invariant (`ADR-004`, `REV-002 [D5]`):** Any request presenting a `Promotion Display Session` (`hb_display`) validates revocation and 30-day idle expiry **first** (`401 DISPLAY_SESSION_REVOKED` / `DISPLAY_SESSION_EXPIRED` / `DISPLAY_SESSION_INVALID`) before rejecting active display sessions with `403 FORBIDDEN_SCOPE` (ensuring a client bug never wipes a healthy TV/tablet).
- **Auth Precedence (`hb_guest_pass` + Expired/Revoked `hb_identity`):** When a browser presents a valid `hb_guest_pass` alongside an expired (`> 7d` idle / `> 14d` max) or revoked/generation-invalidated `hb_identity` cookie:
  - `GET /api/v1/cocktails/{cocktailId}/reviews` **succeeds (`200 OK`)** with `viewerReview: null` and emits `Set-Cookie` clearing the stale `hb_identity` cookie (preserving active Guest Pass browsing per `NFR-001`).
  - `PUT /api/v1/cocktails/{cocktailId}/reviews/me` and `DELETE /api/v1/cocktails/{cocktailId}/reviews/me` return **`401 GOOGLE_AUTH_REQUIRED`** (clearing the stale `hb_identity` cookie while leaving `hb_guest_pass` intact) so the client prompts fresh Google sign-in.
  - Co-Host moderation endpoints (where `hb_guest_pass` never grants access) return `401 COHOST_SESSION_EXPIRED` when an expired/revoked `hb_identity` is presented without a valid Co-Host session, or `403 FORBIDDEN_COHOST_REQUIRED` for an active `hb_guest_pass` or non-allowlisted Google user.

### HTTP Endpoint Matrix

| Operation | Method & Path | Authorized Callers | Explicitly Rejected Callers |
| :--- | :--- | :--- | :--- |
| List visible Reviews & Aggregate Rating | `GET /api/v1/cocktails/{cocktailId}/reviews` | `COHOST_BROWSER`, `GUEST_PASS` *(including with expired/revoked `hb_identity`: returns `viewerReview: null` and clears stale `hb_identity`)*, `API_TOKEN` (`read`, `write`, `admin`) | Unauthenticated / expired or revoked Guest Pass / non-allowlisted Google user without Guest Pass (`401`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Upsert own Review (any Cocktail) | `PUT /api/v1/cocktails/{cocktailId}/reviews/me` | `COHOST_BROWSER`, `BAR_GUEST_AUTH_UNLOCKED` (`GUEST_PASS` + `hb_identity`) | Anonymous `GUEST_PASS` or valid `GUEST_PASS` with expired/revoked `hb_identity` (`401 GOOGLE_AUTH_REQUIRED`); expired/revoked Guest Pass even with `hb_identity` (`401 GUEST_PASS_*`); **any `API_TOKEN` including `admin`** (`403 API_TOKEN_ACTION_FORBIDDEN`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Self-delete own Review (retains hide) | `DELETE /api/v1/cocktails/{cocktailId}/reviews/me` | `COHOST_BROWSER`, `BAR_GUEST_AUTH_UNLOCKED` (`GUEST_PASS` + `hb_identity`) | Anonymous `GUEST_PASS` or valid `GUEST_PASS` with expired/revoked `hb_identity` (`401 GOOGLE_AUTH_REQUIRED`); expired/revoked Guest Pass (`401 GUEST_PASS_*`); **any `API_TOKEN` including `admin`** (`403 API_TOKEN_ACTION_FORBIDDEN`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| List Reviews for moderation (`visible` & `hidden`) | `GET /api/v1/moderation/reviews` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host browser (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| List active retained hides (including `DeletedWithRetainedHide` tombstones) | `GET /api/v1/moderation/hides` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host browser (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Soft-hide Review (creates/keeps retained hide) | `POST /api/v1/reviews/{reviewId}/hide` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host browser (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Un-hide Review (clears retained hide) | `POST /api/v1/reviews/{reviewId}/unhide` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host browser (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Clear retained hide per Cocktail (`DeletedWithRetainedHide -> NoReview` or `Hidden -> Visible`) | `DELETE /api/v1/moderation/hides/{hideId}` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host browser (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Hard-delete Review (clears retained hide) | `DELETE /api/v1/reviews/{reviewId}` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); **all non-Co-Host browser callers uniformly at middleware boundary before any DB lookup** (`403 FORBIDDEN_COHOST_REQUIRED`; author self-delete uses `DELETE .../reviews/me`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |
| Bulk hard-delete all Reviews & retained hides for a user (step 1 of `REV-002 [D6]`) | `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` | `COHOST_BROWSER`, `API_TOKEN` (`admin` only) | Missing `confirm=true` (`409 CONFIRMATION_REQUIRED`); `API_TOKEN` (`read` or `write`) (`403 API_TOKEN_INSUFFICIENT_SCOPE`); non-Co-Host browser (`403 FORBIDDEN_COHOST_REQUIRED`); active `DISPLAY_SESSION` (`403 FORBIDDEN_SCOPE`) |

### In-Process Read & Export Projections (Consumed by `CMP-001`, `CMP-002`, `CMP-004` & `CMP-005`)

| Function Signature | Consumer(s) | Purpose & Freshness |
| :--- | :--- | :--- |
| `getAggregateRatings(cocktailIds: string[]): Promise<Map<string, AggregateRating>>` | `CMP-002`, `CMP-004` | Live indexed SQL aggregation over `visibility = 'visible'` Reviews (`DOM-005`). Always populates `{ averageRating: null, reviewCount: 0 }` for every requested `cocktailId` with zero visible Reviews. |
| `listVisibleReviews(cocktailId: string, opts: ListVisibleReviewsOptions): Promise<VisibleReviewsPage>` | `CMP-002` | Server-side RSC read of `visible` Reviews (ordered with deterministic `id ASC` tie-breaker), live `aggregate`, and optional `viewerReview` for Cocktail detail page SSR without an internal HTTP round-trip (`NFR-002`). |
| `getCocktailTotalReviewCount(txOrDb: DbExecutor, cocktailId: string): Promise<number>` | `CMP-002` | Returns authoritative total (`visible` + `hidden`) Review count inside `CMP-002`'s `FOR UPDATE` deletion transaction for the `CTR-004` `?confirmDeleteReviews=true` guard (`FLW-001`, `REV-004 [D6]`). |
| `getUserReviewAndHideCounts(txOrDb: DbExecutor, userId: string): Promise<UserReviewAndHideCounts>` | `CMP-001` | Returns `{ remainingReviews, retainedHides }` inside `CTR-002`'s `DELETE /api/v1/users/{userId}?confirm=true` transaction to enforce `0` Reviews and `0` retained hides before `UserProfile` purge (`DOM-001` Invariant 7, `REV-002 [D6]`). |
| `getEligibleHighRaterComments(cocktailIds: string[]): Promise<Map<string, HighRaterComment[]>>` | `CMP-004` | Returns `visible`, `rating >= 4.0`, non-empty trimmed comments ordered deterministically by `rating DESC, updatedAt DESC, reviewId ASC` (populating `[]` for requested `cocktailIds` with no eligible comments) for Promotion Deck assembly and strong `ETag` hashing within `<= 60s` (`NFR-003`, `ADR-004`). |
| `getAvatarReviewVisibility(userId: string): Promise<AvatarReviewVisibility>` | `CMP-005` | Authoritative review-visibility lookup for `CTR-007`'s gated `GET /api/v1/media/avatars/{userId}/{avatarHash16}` checks (`hasVisibleReview` for `GUEST_PASS`/`API_TOKEN(read\|write)`; `eligibleHighRaterCocktailIds` for `DISPLAY_SESSION`). |
| `getReviewsExportProjection(txOrDb?: DbExecutor): Promise<ReviewsExportProjection>` | `CMP-005` | Supplies `CTR-007`'s `POST /api/v1/admin/export` builder with normalized `reviews[]` and `reviewHides[]` (preserving `hiddenByActorType` and `DeletedWithRetainedHide` tombstones, omitting `hidden_by_api_token_id` and emails), paired with `userProfiles[]` (`id`, `googleSub`, `displayName`, `avatarHash16`) from `CMP-001` (`NFR-004`, `ADR-001`). |

```ts
export interface AggregateRating {
  averageRating: number | null; // 1.0–5.0 rounded half-up to 1 decimal, or null when reviewCount === 0
  reviewCount: number;          // >= 0 count of visibility = 'visible' Reviews only
}

export interface ReviewAuthorSummary {
  userId: string;
  displayName: string;
  avatarUrl: string | null;     // "/api/v1/media/avatars/{userId}/{avatarHash16}" or null
}

export interface VisibleReviewItem {
  id: string;
  cocktailId: string;
  author: ReviewAuthorSummary;
  rating: number;
  comment: string | null;
  createdAt: string;            // ISO-8601 UTC Z
  updatedAt: string;            // ISO-8601 UTC Z
}

export interface ViewerReview {
  id: string;
  rating: number;
  comment: string | null;
  visibility: "visible" | "hidden";
  createdAt: string;
  updatedAt: string;
}

export interface ListVisibleReviewsOptions {
  limit: number;                // 1–100, default 50
  offset: number;               // >= 0, default 0
  sort: "-updatedAt" | "updatedAt" | "-rating" | "rating";
  viewerUserId?: string | null;
}

export interface VisibleReviewsPage {
  cocktailId: string;
  aggregate: AggregateRating;
  viewerReview: ViewerReview | null;
  items: VisibleReviewItem[];
  pagination: {
    limit: number;
    offset: number;
    total: number;
    hasMore: boolean;
  };
}

export interface UserReviewAndHideCounts {
  remainingReviews: number;     // total visible + hidden rows in reviews for userId
  retainedHides: number;        // total rows in review_hides for userId
}

export interface HighRaterComment {
  reviewId: string;
  cocktailId: string;
  rating: number;               // >= 4.0 in 0.5-star increments
  comment: string;              // non-empty trimmed plain text
  authorDisplayName: string;
  authorAvatarUrl: string | null;
  createdAt: string;            // ISO-8601 UTC Z (for slide display)
  updatedAt: string;            // ISO-8601 UTC Z (for ADR-004 strong ETag invalidation on edits)
}

export interface AvatarReviewVisibility {
  hasVisibleReview: boolean;
  eligibleHighRaterCocktailIds: string[];
}

export interface ExportedReview {
  id: string;
  cocktailId: string;
  authorUserId: string;
  rating: number;
  comment: string | null;
  visibility: "visible" | "hidden";
  createdAt: string;
  updatedAt: string;
}

export interface ExportedReviewHide {
  id: string;
  cocktailId: string;
  authorUserId: string;
  hiddenAt: string;
  hiddenByActorType: "cohost" | "api_token";
  hiddenByUserId: string | null;
  reason: string | null;
}

export interface ReviewsExportProjection {
  reviews: ExportedReview[];
  reviewHides: ExportedReviewHide[];
}
```

## Request / Event Schema

### 1. `GET /api/v1/cocktails/{cocktailId}/reviews` (Query Parameters)

| Parameter | Type | Default | Constraints |
| :--- | :--- | :--- | :--- |
| `limit` | Integer | `50` | `1–100`; values outside range or non-integers fail with `422 VALIDATION_ERROR` (never clamped, `ADR-004`). |
| `offset` | Integer | `0` | `>= 0`; negative or non-integer values fail with `422 VALIDATION_ERROR`. |
| `sort` | String | `"-updatedAt"` | Allowlist: `"-updatedAt"`, `"updatedAt"`, `"-rating"`, `"rating"`. Every sort appends deterministic secondary tie-breaker `id ASC` so `offset` pagination never skips or duplicates rows. Unknown keys fail with `422 VALIDATION_ERROR`. |

### 2. `PUT /api/v1/cocktails/{cocktailId}/reviews/me` (Request Body)

```json
{
  "rating": 4.5,
  "comment": "Crisp citrus finish and great balance with Empress 1908."
}
```

**Validation Rules (`422 VALIDATION_ERROR` with `details.fields`):**

- `rating` (required, number): Must be finite, `>= 1.0`, `<= 5.0`, and an exact `0.5` increment (`rating * 2` is an integer in `[2, 10]`). Values such as `0.5`, `3.3`, `5.5`, strings, or `null` are rejected.
- `comment` (optional, string or `null`): Line endings `\r\n` and `\r` are normalized to `\n` **prior to** checking the `1000`-code-point cap (matching the client form's live counter); trimmed of leading/trailing whitespace, Unicode NFC-normalized, and stripped of ASCII control characters (`\x00–\x08`, `\x0B–\x0C`, `\x0E–\x1F`, `\x7F`; `\n` preserved). Empty or whitespace-only values normalize to `null`. Maximum `1000` Unicode code points after normalization and trimming. Stored strictly as plain text (no HTML markup executed or rendered).
- Works identically on both **Makeable** and un-Makeable Cocktails (`conceptual-domain.md` Rule 3).
- Idempotent upsert: if the caller already has a Review on `cocktailId`, updates it in place; if a `review_hides` row exists for `(cocktailId, authorUserId)` (either on an existing hidden Review or after the author previously self-deleted a hidden Review), the saved Review starts/remains `visibility: "hidden"` (`REV-002 [B1]`, `NFR-001`).

### 3. `DELETE /api/v1/cocktails/{cocktailId}/reviews/me`

- No request body. Removes the authenticated author's Review row for `cocktailId` while strictly retaining any active `review_hides` record for `(cocktailId, authorUserId)`.

### 4. `GET /api/v1/moderation/reviews` (Query Parameters)

| Parameter | Type | Default | Constraints |
| :--- | :--- | :--- | :--- |
| `cocktailId` | UUID string | *(omitted)* | Optional filter by Cocktail ID (invalid UUID format → `422 VALIDATION_ERROR`). |
| `visibility` | Enum string | `"all"` | Allowlist: `"all"`, `"visible"`, `"hidden"`. Unknown values → `422 VALIDATION_ERROR`. |
| `authorId` | UUID string | *(omitted)* | Optional filter by `author_user_id` (`DOM-001`; invalid UUID format → `422 VALIDATION_ERROR`). |
| `limit` | Integer | `50` | `1–100` (strict `422` outside range). |
| `offset` | Integer | `0` | `>= 0` (strict `422` if negative). |
| `sort` | String | `"-updatedAt"` | Allowlist: `"-updatedAt"`, `"updatedAt"`, `"-createdAt"`, `"createdAt"`, `"-rating"`, `"rating"`. Every sort appends deterministic secondary tie-breaker `id ASC` so `offset` pagination is stable. |

### 5. `GET /api/v1/moderation/hides` (Query Parameters)

Lists active `review_hides` records—including orphaned `DeletedWithRetainedHide` tombstones whose author self-deleted their Review—so Co-Hosts and `admin` API Clients can inspect retained hides and clear them per Cocktail or locate `authorUserId` for guest removal.

| Parameter | Type | Default | Constraints |
| :--- | :--- | :--- | :--- |
| `cocktailId` | UUID string | *(omitted)* | Optional filter by Cocktail ID (invalid UUID format → `422 VALIDATION_ERROR`). |
| `authorUserId` | UUID string | *(omitted)* | Optional filter by `author_user_id` (`DOM-001`; invalid UUID format → `422 VALIDATION_ERROR`). |
| `orphanedOnly` | Boolean | `false` | Optional boolean (`"true"` \| `"false"`). When `true`, returns only `DeletedWithRetainedHide` tombstones (`hasActiveReview === false`). Non-boolean → `422 VALIDATION_ERROR`. |
| `limit` | Integer | `50` | `1–100` (strict `422` outside range). |
| `offset` | Integer | `0` | `>= 0` (strict `422` if negative). |
| `sort` | String | `"-hiddenAt"` | Allowlist: `"-hiddenAt"`, `"hiddenAt"`. Appends deterministic secondary tie-breaker `id ASC`. |

### 6. `POST /api/v1/reviews/{reviewId}/hide` (Request Body — Optional)

```json
{
  "reason": "Off-topic spam comment"
}
```

- `reason` (optional, string or `null`): Line endings `\r\n` and `\r` are normalized to `\n`, trimmed of leading/trailing whitespace, Unicode NFC-normalized, and stripped of ASCII control characters (`\x00–\x08`, `\x0B–\x0C`, `\x0E–\x1F`, `\x7F`; `\n` preserved, consistently with `comment`). Empty or whitespace-only strings normalize to `null` prior to persisting against `DOM-005`'s `CHECK (reason IS NULL OR char_length(reason) BETWEEN 1 AND 250)`. Maximum `250` Unicode code points after normalization (`> 250` → `422 VALIDATION_ERROR`).
- **Re-hide Semantics (already-`Hidden` Review):** Omitting `reason` (`{}` or empty body) **preserves** the existing stored `reason`; explicitly passing `{ "reason": null }` or `{ "reason": "" }` (or whitespace-only) **clears** `reason` to `null`; passing a non-empty normalized string **replaces** `reason`.

### 7. `POST /api/v1/reviews/{reviewId}/unhide`, `DELETE /api/v1/moderation/hides/{hideId}`, `DELETE /api/v1/reviews/{reviewId}`, and `DELETE /api/v1/moderation/users/{userId}/reviews`

- `POST /api/v1/reviews/{reviewId}/unhide`: No request body. Idempotently clears the `review_hides` row and sets `visibility = "visible"`.
- `DELETE /api/v1/moderation/hides/{hideId}`: No request body. Permanently removes the `review_hides` record identified by `{hideId}` inside a transaction locking `(cocktail_id, author_user_id)`: transitions `DeletedWithRetainedHide -> NoReview` when no active Review exists (so the user may submit a fresh `visible` Review on that Cocktail later), or `Hidden -> Visible` when an active Review exists (equivalent to `unhide()`).
- `DELETE /api/v1/reviews/{reviewId}`: No request body. Permanently removes the Review and clears any `review_hides` row for `(cocktailId, authorUserId)`.
- `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true`: Requires explicit query parameter `confirm=true` (omitting or passing any other value returns `409 CONFIRMATION_REQUIRED` per `ADR-004` / `REV-004 [D6]`). Scoped strictly to permanently removing all `reviews` and `review_hides` rows for `userId` (never deletes `user_profiles`). Idempotent for any existing `userId` (returns `200 OK` with `deletedReviews: 0, deletedHides: 0` when none remain); returns `404 NOT_FOUND` only when `userId` does not exist. **Step 2 of guest data removal (`REV-002 [D6]`):** when the response reports `profilePurgeEligible === true`, the Co-Host UI or `admin` API Client invokes `CTR-002`'s `DELETE /api/v1/users/{userId}?confirm=true`, which verifies `0` Reviews and `0` retained hides via `CTR-005`'s `getUserReviewAndHideCounts(txOrDb, userId)` (and PostgreSQL `ON DELETE RESTRICT`).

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

*Notes:* On `visibility: "visible"` items, `moderation` explicitly serializes as `null`. On `visibility: "hidden"` items, `moderation` is non-null with `hiddenByActorType` enumerated as `"cohost" | "api_token"` and `reason` as `string | null`.

### 5. `GET /api/v1/moderation/hides` (`200 OK`)

Returns active `review_hides` entries (including orphaned `DeletedWithRetainedHide` tombstones where `hasActiveReview: false` and `reviewId: null`):

```json
{
  "items": [
    {
      "id": "0194b8c2-4444-7a00-8000-000000000105",
      "cocktailId": "0194b8c2-1111-7a00-8000-000000000010",
      "cocktailName": "Aviation",
      "authorUserId": "0194b8c2-3333-7a00-8000-000000000088",
      "authorDisplayName": "Jordan Lee",
      "hasActiveReview": false,
      "reviewId": null,
      "hiddenAt": "2026-12-18T19:30:00Z",
      "hiddenByActorType": "cohost",
      "reason": "Off-topic spam comment"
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

*`hiddenByActorType` is enumerated as `"cohost" | "api_token"`; `reviewId` is a UUIDv7 string when `hasActiveReview === true` and `null` for `DeletedWithRetainedHide` tombstones.*

### 6. `POST /api/v1/reviews/{reviewId}/hide` & `POST /api/v1/reviews/{reviewId}/unhide` (`200 OK`)

Returns the updated moderation Review object (with `moderation: { hiddenAt, hiddenByActorType, reason }` where `hiddenByActorType` is `"cohost" | "api_token"` on `hide`, or `moderation: null` on `unhide`) plus the recomputed Cocktail `aggregate`:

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

### 7. `DELETE /api/v1/moderation/hides/{hideId}` (`200 OK`)

```json
{
  "clearedHideId": "0194b8c2-4444-7a00-8000-000000000105",
  "cocktailId": "0194b8c2-1111-7a00-8000-000000000010",
  "authorUserId": "0194b8c2-3333-7a00-8000-000000000088",
  "restoredReviewVisibility": false
}
```

*When clearing a `DeletedWithRetainedHide` tombstone (`DeletedWithRetainedHide -> NoReview`), `restoredReviewVisibility` is `false`. When an active `Hidden` Review exists for `(cocktailId, authorUserId)`, it transitions `Hidden -> Visible` and `restoredReviewVisibility` is `true`.*

### 8. `DELETE /api/v1/reviews/{reviewId}` (`200 OK`)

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

### 9. `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` (`200 OK`)

```json
{
  "userId": "0194b8c2-3333-7a00-8000-000000000088",
  "deletedReviews": 3,
  "deletedHides": 1,
  "profilePurgeEligible": true
}
```

*Notes:* `profilePurgeEligible` is computed as `!isAllowlistedCoHost(userId)` via `CTR-002` (`false` when `userId` is currently an allowlisted Household Co-Host). Calling this endpoint on an existing `userId` with `0` Reviews and `0` retained hides is idempotent and returns `200 OK` with `deletedReviews: 0, deletedHides: 0`. When `profilePurgeEligible === true`, step 2 of guest data removal (`REV-002 [D6]`) calls `CTR-002` `DELETE /api/v1/users/{userId}?confirm=true`.

## Error & Failure Contract

All non-2xx responses use the `ADR-004` standard JSON error envelope (`{ "error": { "code", "message", "retryable", "requestId", "details" } }`). Clients must branch exclusively on `error.code` and retry **only** when `error.retryable === true`.

| Code / Condition | Meaning | Retryable |
| :--- | :--- | :--- |
| `400 BAD_REQUEST` | Malformed JSON payload, malformed UUID path parameter (`cocktailId`, `reviewId`, `hideId`, `userId`), unparseable query parameter syntax (malformed query-parameter UUIDs return `422 VALIDATION_ERROR`), or cookie-authenticated mutation (`PUT`, `POST`, `DELETE`) failing `Origin`/`Referer` CSRF verification (`details: { reason: "csrf_origin_mismatch" }`; never overloads `403 FORBIDDEN_SCOPE`, `ADR-002`). | `false` |
| `401 AUTH_REQUIRED` | No valid credential supplied on a gated Review or moderation route (`NFR-001`). | `false` |
| `401 GUEST_PASS_EXPIRED` | Guest Pass exceeded its 24-hour TTL (blocks reads and Review writes even if `hb_identity` is present). | `false` |
| `401 GUEST_PASS_REVOKED` | Guest Pass invalidated by a House Code rotation (`Access Epoch` mismatch). | `false` |
| `401 COHOST_SESSION_EXPIRED` | `hb_identity` session exceeded max/idle lifetime or was ended by `COHOST_SESSION_GENERATION` sign-out-all on a moderation route or without a valid `hb_guest_pass` (`ADR-002`). | `false` |
| `401 GOOGLE_AUTH_REQUIRED` | Anonymous `GUEST_PASS` holder—or a valid `GUEST_PASS` holder whose `hb_identity` cookie is expired/revoked—attempted `PUT` or `DELETE .../reviews/me` without an active Google `hb_identity` session (`NFR-001`; clears stale `hb_identity` while preserving `hb_guest_pass`). | `false` |
| `401 API_TOKEN_INVALID` / `API_TOKEN_EXPIRED` / `API_TOKEN_REVOKED` | Missing, malformed, unknown, expired, or revoked `Authorization: Bearer` `API Token` (`NFR-001`, `ADR-002`). | `false` |
| `401 DISPLAY_SESSION_INVALID` / `DISPLAY_SESSION_REVOKED` / `DISPLAY_SESSION_EXPIRED` | Revoked, idle-expired (`> 30 days`), or invalid `Promotion Display Session` detected prior to scope checks (`REV-002 [D5]`). | `false` |
| `403 FORBIDDEN_COHOST_REQUIRED` | Non-allowlisted Google user (or user removed from `COHOST_ALLOWLIST`) or `GUEST_PASS`-only browser caller attempted any moderation endpoint (`GET /moderation/reviews`, `GET /moderation/hides`, `hide`, `unhide`, `DELETE /moderation/hides/{hideId}`, `DELETE /reviews/{reviewId}`, or bulk guest removal). Enforced uniformly at middleware before any DB lookup (eliminating hidden-review existence oracles; author self-delete uses `DELETE .../reviews/me`). | `false` |
| `403 FORBIDDEN_SCOPE` | Active, valid `Promotion Display Session` called any `CTR-005` endpoint (display must **not** wipe cached slides, `REV-002 [D5]`). | `false` |
| `403 API_TOKEN_INSUFFICIENT_SCOPE` | `read` or `write` `API Token` called an `admin`-only moderation endpoint (`GET /moderation/reviews`, `GET /moderation/hides`, `hide`, `unhide`, `DELETE /moderation/hides/{hideId}`, `DELETE /reviews/{reviewId}`, or bulk guest removal). `details: { requiredScope: "admin", actualScope }`. | `false` |
| `403 API_TOKEN_ACTION_FORBIDDEN` | **Any `API Token` (including `admin`)** attempted `PUT` or `DELETE /api/v1/cocktails/{cocktailId}/reviews/me` (`ADR-002` Hard Ban 3, `RFC-001`). `details: { reason: "review_authorship_requires_google_profile" }`. | `false` |
| `404 NOT_FOUND` | Target `cocktailId`, `reviewId`, `hideId`, caller's active Review on `DELETE .../reviews/me`, or nonexistent `userId` does not exist (never returned in place of `401`/`403`, and never returned for an existing `userId` with `0` Reviews and `0` hides on bulk delete). | `false` |
| `409 CONFIRMATION_REQUIRED` | `DELETE /api/v1/moderation/users/{userId}/reviews` omitted `?confirm=true` (`ADR-004`, `REV-004 [D6]`). | `false` |
| `415 UNSUPPORTED_MEDIA_TYPE` | Non-JSON `Content-Type` header on JSON mutation routes (`PUT /api/v1/cocktails/{cocktailId}/reviews/me`, or `POST /api/v1/reviews/{reviewId}/hide` when a request body is provided). | `false` |
| `422 VALIDATION_ERROR` | Rating outside `1.0–5.0` or not a `0.5`-star step, comment `> 1000` code points (after `\r\n`/`\r` → `\n` normalization), moderation `reason > 250` code points, invalid query-parameter UUID (`cocktailId`, `authorId`, `authorUserId`), non-boolean `orphanedOnly`, out-of-range `limit`/`offset`, or unknown `sort`/`visibility` value. `details: { fields: [...] }`. | `false` |
| `429 RATE_LIMITED` | Per-token or per-IP rate-limit quota exceeded (`ADR-004` Section 3.2: `120 req/min` reads, `30 req/min` mutations, `<= 20/15m` failed token attempts). Includes `Retry-After` header and `details: { retryAfterSeconds, bucket }`. | `true` |
| `500 INTERNAL_ERROR` / `503 SERVICE_UNAVAILABLE` / `504 GATEWAY_TIMEOUT` | Unexpected server error, transient PostgreSQL unavailability, or downstream/query timeout; database transaction rolled back cleanly with zero partial moderation state. | `true` |

## Compatibility & Versioning

- **Path-Prefix Major Versioning (`ADR-004`):** Served under `/api/v1/` and published in the gated OpenAPI 3.1 schema at `GET /api/v1/openapi.json` (accessible only to `read`+ `API Tokens` and `COHOST_BROWSER` sessions).
- **Non-Breaking Evolution:** Adding optional request fields (e.g., future moderation metadata), additive JSON response fields, or new `sort` / filter options is backward-compatible within `v1`; clients must ignore unknown JSON fields.
- **Breaking Changes:** Removing or renaming fields, altering rating granularity (`1.0–5.0` in `0.5` steps), changing error codes, or relaxing `API Token` / `Promotion Display Session` authorization boundaries requires `/api/v2/` and an upstream design amendment.
- **Retry & Idempotency Guarantees:** `GET`, `PUT .../reviews/me`, `POST .../hide`, `POST .../unhide`, and `DELETE /api/v1/moderation/users/{userId}/reviews?confirm=true` (for an existing `userId`, returning `200 OK` with `deletedReviews: 0, deletedHides: 0` on subsequent retries) are idempotent and safe to retry on `5xx`/`429` responses. `DELETE .../reviews/me`, `DELETE /api/v1/reviews/{reviewId}`, and `DELETE /api/v1/moderation/hides/{hideId}` return `200 OK` on first removal and `404 NOT_FOUND` on subsequent calls (`ADR-004` Section 1.7).
