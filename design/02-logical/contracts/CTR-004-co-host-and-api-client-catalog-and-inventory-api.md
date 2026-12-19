---
id: CTR-004
type: ctr
title: "Co-Host and API Client Catalog and Inventory API"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CTR-004: Co-Host and API Client Catalog and Inventory API

## Overview

Authoritative HTTP mutation API exposed by **Catalog and Inventory** (`CMP-002`) under `/api/v1/` (`ADR-004`) enabling **Household Co-Hosts** (`ACT-001`, `FLW-001`) and scoped programmatic **API Clients** (`ACT-003`, `FLW-005`) to curate **Cocktails**, **Recipe Items**, **Cocktail Photo** galleries, **Canonical Ingredients**, **Stocked Bottles**, and binary **On-Hand Inventory** stock state.

**Sole HTTP & OpenAPI 3.1 Ownership of Cocktail Photo Routes:** `CMP-002` / `CTR-004` is the **sole** external HTTP and `GET /api/v1/openapi.json` owner of all `/api/v1/cocktails/{cocktailId}/photos*` routes (`POST`, `PATCH`, `PUT .../order`, `DELETE`). For binary image validation/transcoding (`sharp`, `max 2` concurrent transforms), private Cloudflare R2 upload, and `media_deletion_outbox` enqueueing/draining, `CTR-004` delegates exclusively to `CMP-005`'s in-process `CTR-007` service methods (`processAndUploadCocktailPhoto`, `enqueueMediaDeletions`, `triggerOutboxDrain`).

This contract explicitly resolves **`REV-004 [D6]`** (destructive Cocktail deletion confirmation guard with concurrent-Review race protection), aligns with **`REV-002 [D1]`** (Hero Photo deletion auto-promotion), **`REV-004 [D3]`** (`2xx` and `429` `X-RateLimit-*` headers), **`REV-004 [D4]`** (`multipart/form-data` uploads, complete OpenAPI 3.1 schemas, idempotency), and **`NFR-001`** (`write` vs. `admin` scope boundaries).

## Interface Definition

- **Protocol:** HTTPS / REST JSON (`/api/v1/`, `camelCase` JSON bodies and query parameters; `multipart/form-data` for photo uploads per `ADR-003`/`ADR-004`). All responses include `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, `Cache-Control: no-store`, and `Vary: Authorization, Cookie`. All `2xx` programmatic `API Token` responses also include `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset` (`ADR-004` Section 3.2).
- **Operations & Required Authorization Tier:**

| Method & Endpoint | Operation | Co-Host Browser | API Token Scope | Idempotency |
| :--- | :--- | :---: | :---: | :--- |
| `POST /api/v1/cocktails` | Create Cocktail + Recipe Items | Allowed | `write`+ | Optional `Idempotency-Key` |
| `PUT /api/v1/cocktails/{cocktailId}` | Full Cocktail + Recipe Items replacement | Allowed | `write`+ | Naturally idempotent |
| `PATCH /api/v1/cocktails/{cocktailId}` | Partial Cocktail update (optional full `recipeItems` replace) | Allowed | `write`+ | Idempotent for absolute fields |
| `DELETE /api/v1/cocktails/{cocktailId}` | Hard-delete Cocktail + Photos + Reviews + Overrides (`REV-004 [D6]`) | Allowed | **`admin` ONLY** | `200` on first delete, `404` thereafter |
| `POST /api/v1/cocktails/{cocktailId}/photos` | Upload Cocktail Photo (`multipart/form-data`; invokes `CTR-007` `processAndUploadCocktailPhoto`) | Allowed | `write`+ | Optional `Idempotency-Key` |
| `PATCH /api/v1/cocktails/{cocktailId}/photos/{photoId}` | Designate Hero Photo (`isHero: true`) or update `altText` (reordering uses `PUT .../order`) | Allowed | `write`+ | Naturally idempotent |
| `PUT /api/v1/cocktails/{cocktailId}/photos/order` | Atomically reorder all photos in a Cocktail gallery | Allowed | `write`+ | Naturally idempotent |
| `DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}` | Delete Cocktail Photo (auto-promotes Hero per `REV-002 [D1]`; invokes `CTR-007` `enqueueMediaDeletions` & `triggerOutboxDrain`) | Allowed | `write`+ | `200` on first delete, `404` thereafter |
| `POST /api/v1/ingredients` | Create Canonical Ingredient | Allowed | `write`+ | Optional `Idempotency-Key` |
| `PATCH /api/v1/ingredients/{ingredientId}` | Rename, recategorize, or set direct `inStock` (`inStock` only when `bottleCount == 0`) | Allowed | `write`+ | Idempotent for absolute fields |
| `PUT /api/v1/ingredients/{ingredientId}/stock` | Set direct `inStock` boolean (`422` when `bottleCount > 0`) | Allowed | `write`+ | Naturally idempotent |
| `DELETE /api/v1/ingredients/{ingredientId}` | Delete unreferenced Canonical Ingredient with `0` bottles | Allowed | `write`+ | `200` on first delete, `404` thereafter |
| `POST /api/v1/ingredients/{ingredientId}/bottles` | Add Stocked Bottle under Canonical Ingredient | Allowed | `write`+ | Optional `Idempotency-Key` |
| `PATCH /api/v1/bottles/{bottleId}` | Update `brandName`, `note`, or `inStock` (`ingredientId` immutable) | Allowed | `write`+ | Idempotent for absolute fields |
| `PUT /api/v1/bottles/{bottleId}/stock` | Set Stocked Bottle `inStock` boolean (recomputes parent & Makeable) | Allowed | `write`+ | Naturally idempotent |
| `DELETE /api/v1/bottles/{bottleId}` | Delete unpinned Stocked Bottle (reverts parent to `DirectOutOfStock` if last bottle) | Allowed | `write`+ | `200` on first delete, `404` thereafter |

- **Auth & CSRF (`NFR-001`, `ADR-002`, `ADR-004`):**
  - **Co-Host Browser:** Valid `hb_identity` session verified against `COHOST_ALLOWLIST` on every request (`verified_email` only), plus exact same-origin `Origin`/`Referer` verification via `CTR-002` auth middleware (failed CSRF origin checks return `400 BAD_REQUEST` with `details: { reason: "csrf_origin_mismatch" }`, never overloading `403 FORBIDDEN_SCOPE`).
  - **API Client:** `Authorization: Bearer hb_tok_...` evaluated exclusively as `ACT-003` (never falls back to cookies). `read` tokens receive `403 API_TOKEN_INSUFFICIENT_SCOPE` on all `CTR-004` routes; `write` tokens receive `403 API_TOKEN_INSUFFICIENT_SCOPE` (`requiredScope: "admin"`, `actualScope: "write"`) on `DELETE /api/v1/cocktails/{cocktailId}`.
  - **Bar Guest & Promotion Display Session:** Non-allowlisted Google users and Guest Pass callers receive `403 FORBIDDEN_COHOST_REQUIRED`; active, valid Promotion Display Sessions receive `403 FORBIDDEN_SCOPE` (evaluated strictly *after* `401 DISPLAY_SESSION_*` revocation/expiry checks per `REV-002 [D5]`).
- **Rate Limits & Concurrency (`ADR-004`, `ADR-003`):** API Token mutations are capped at `30 req/min` (burst `10`) per `apiTokenId`; Cocktail Photo uploads (`POST .../photos`) are capped at `10 uploads/min` per `apiTokenId` or Co-Host ID and share `CMP-005`'s `max 2` concurrent `sharp` transform semaphore (`503 SERVICE_UNAVAILABLE` with `Retry-After: 5` on saturation). Every `2xx` programmatic `API Token` response emits `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset`; every `429 RATE_LIMITED` response additionally emits `Retry-After` and `X-RateLimit-Remaining: 0`.

### Destructive Cocktail Deletion Confirmation Guard (`REV-004 [D6]` Resolution)

`DELETE /api/v1/cocktails/{cocktailId}` permanently destroys the Cocktail, all attached Cocktail Photos, Promotion Mode overrides, and **all guest and Co-Host Reviews** (including High-Rater Comments and retained moderation hides in `DOM-005`). To guard against both accidental automated invocations and mid-dialog concurrent-Review race conditions (`FLW-001`, `FLW-005`, `REV-004 [D6]`):

1. **Query Parameters:**
   - `confirmDeleteReviews`: optional boolean (`"true"` | `"false"`, default `false`). Non-boolean values fail with **`422 VALIDATION_ERROR`**.
   - `expectedReviewCount`: optional non-negative integer (`>= 0`). Negative or non-integer values fail with **`422 VALIDATION_ERROR`**.
2. **Locked Authoritative Count:** Inside the deletion PostgreSQL transaction (holding `SELECT id FROM cocktails WHERE id = $1 FOR UPDATE`), the server queries the authoritative total Review count (`visible` + `hidden`) via `CTR-005`'s `getCocktailTotalReviewCount(tx, cocktailId)` and the attached `CocktailPhoto` count (`photoCount`).
3. **Guard Evaluation:**
   - **Optimistic Count Mismatch (Concurrent-Review Race Protection):** If `expectedReviewCount` is supplied AND `totalReviewCount !== expectedReviewCount`, the server aborts the transaction with zero state change and returns **`409 Conflict`** (`CONFIRMATION_REQUIRED`) carrying the updated `details.reviewCount = totalReviewCount` and `details.photoCount`. The Co-Host UI always obtains `totalReviewCount` (from `GET /api/v1/cocktails/{cocktailId}`'s Co-Host-only `totalReviewCount` field, `CTR-005` SSR lookup, or a dry-run `409`) and sends `?expectedReviewCount=<n>` (paired with `&confirmDeleteReviews=true` whenever `n >= 1`), deterministically catching any Review submitted while the confirmation dialog was open (`0 → 1` or `N → N + 1`).
   - **Missing Explicit Confirmation:** Else if `totalReviewCount >= 1` AND `confirmDeleteReviews !== true`, the server aborts the transaction with zero state change and returns **`409 Conflict`**:

     ```json
     {
       "error": {
         "code": "CONFIRMATION_REQUIRED",
         "message": "Cocktail has 4 existing review(s) that will be permanently deleted. Re-submit with ?confirmDeleteReviews=true to confirm.",
         "retryable": false,
         "requestId": "req_01JFK8A1B2C3D4E5F6G7H8J9K0",
         "details": {
           "reviewCount": 4,
           "photoCount": 2,
           "confirmationParam": "confirmDeleteReviews=true",
           "expectedReviewCountParam": "expectedReviewCount"
         }
       }
     }
     ```

   - **Confirmed Execution:** Otherwise—when `totalReviewCount === 0` (and `expectedReviewCount` is omitted or `0`), OR when `totalReviewCount >= 1` with `confirmDeleteReviews === true` (and `expectedReviewCount` is either omitted, meaning an `admin` API Client explicitly opts into confirming deletion of all current Reviews, or equals `totalReviewCount`)—the server executes atomically inside one transaction:
     - Calls `CTR-007`'s `enqueueMediaDeletions(tx, keys)` to enqueue all `3 * photoCount` WebP derivative keys into `media_deletion_outbox` (`ADR-003`).
     - Cascade-deletes all `Review` rows and retained per-(author, Cocktail) hide records (`DOM-005`), Promotion Mode overrides (`DOM-006`), `RecipeItem` rows, `CocktailPhoto` rows, and the `Cocktail` row.
     - Immediately after commit, calls `CTR-007`'s `triggerOutboxDrain()` for best-effort `MediaBlobStore.delete` and returns `200 OK` with `{ "id", "deleted": true, "deletedReviewCount": totalReviewCount, "deletedPhotoCount": photoCount }`.

## Request / Event Schema

### Create / Replace Cocktail (`POST /api/v1/cocktails`, `PUT /api/v1/cocktails/{cocktailId}`)

```json
{
  "name": "Empress French 75",
  "description": "Indigo botanical gin, bright lemon, and dry sparkling wine.",
  "preparationSteps": [
    "Shake gin, lemon juice, and simple syrup with ice for 12 seconds.",
    "Double strain into a chilled coupe and top with dry sparkling wine."
  ],
  "preparationNotes": "Float the Empress gin last for a layered color presentation.",
  "attribution": "Adapted from Classic French 75",
  "baseSpirit": "gin",
  "flavorProfiles": ["citrus", "floral", "bubbly"],
  "tags": ["celebration", "shaken"],
  "recipeItems": [
    {
      "ingredientId": "01941e00-0001-7000-8000-000000000001",
      "pinnedBottleId": "01941e10-0005-7000-8000-000000000005",
      "quantity": 1.5,
      "unit": "oz",
      "preparationNote": null,
      "isRequired": true,
      "displayOrder": 0
    },
    {
      "ingredientId": "01941e00-0002-7000-8000-000000000002",
      "pinnedBottleId": null,
      "quantity": 0.75,
      "unit": "oz",
      "preparationNote": "freshly squeezed",
      "isRequired": true,
      "displayOrder": 1
    }
  ]
}
```

- `PATCH /api/v1/cocktails/{cocktailId}` accepts any subset of the fields above; when `recipeItems` is provided in `PATCH`, it atomically replaces the Cocktail's full `recipeItems` list (minimum `1` item).
- **`RecipeItem.quantity` Nullability & Unmeasured Units (`DOM-003`):** `quantity` is typed as `number | null` (positive finite decimal `> 0`, `NUMERIC(8,3)` when present). `quantity: null` is permitted **strictly** when `unit` (trimmed, case-insensitive) belongs to the unmeasured-unit allowlist: **`"top"`, `"rinse"`, `"to taste"`, or `"garnish"`**. Supplying `quantity: null` with any other unit, or `quantity <= 0`, fails with `422 VALIDATION_ERROR`.
- **Body Foreign-Key & Bottle-Match Validation:** Every `recipeItems[].ingredientId` and non-null `recipeItems[].pinnedBottleId` MUST reference an existing row (`422 VALIDATION_ERROR` with `details.fields` if any UUID does not exist, consistent with `CTR-006`), and every non-null `pinnedBottleId` MUST satisfy `stocked_bottles.ingredient_id === ingredientId` (`422 VALIDATION_ERROR`, backed by PostgreSQL composite FK in `DOM-003`).

### Upload, Update & Reorder Cocktail Photos (Sole HTTP Owner; Delegates Processing to `CTR-007`)

- **`POST /api/v1/cocktails/{cocktailId}/photos` (`multipart/form-data`, `ADR-003`/`ADR-004`):**
  - `file` (required binary part, `<= 10 MB`, magic-byte + full-decode verified JPEG/PNG/still WebP/HEIC/HEIF, max edge `<= 10,000 px`, `<= 40 MP`, processed via `CTR-007` `processAndUploadCocktailPhoto`).
  - `isHero` (optional string `"true"` | `"false"`; **forced `isHero = true` whenever the Cocktail is currently in `NoPhotos` regardless of caller input** per `DOM-003` Invariant 4).
  - `displayOrder` (optional non-negative integer; if omitted, appends at `MAX(displayOrder) + 1` or `0` if first; if an explicit `displayOrder` collides with an existing photo on `cocktailId`, existing photos with `display_order >= requested` are atomically shifted upward by `+1` inside the `cocktails FOR UPDATE` deferred-constraint transaction—zero `23505` errors).
  - `altText` (optional string, trimmed, `<= 200` chars; empty/whitespace-only normalizes to `null`).
  - Rejects with `422 VALIDATION_ERROR` if the Cocktail already holds `20` photos (`DOM-003` Invariant 8), and returns `503 SERVICE_UNAVAILABLE` with **`Retry-After: 5`** if `CMP-005`'s `max 2` `sharp` transform semaphore saturates.
- **`PATCH /api/v1/cocktails/{cocktailId}/photos/{photoId}` (`application/json`):**
  - `{ "isHero"?: true, "altText"?: string | null }` (at least one field required; `isHero: false` on the current Hero Photo is rejected with `422 VALIDATION_ERROR` per `DOM-003`). Single-photo `displayOrder` mutation is **not** accepted on `PATCH` (`422 VALIDATION_ERROR`); all gallery reordering MUST use `PUT /api/v1/cocktails/{cocktailId}/photos/order`.
- **`PUT /api/v1/cocktails/{cocktailId}/photos/order` (`application/json`):**
  - `{ "photoIds": ["<uuid-1>", "<uuid-2>", "<uuid-3>"] }` — must be an exact permutation of every photo ID on `cocktailId`.

### Canonical Ingredient & Stocked Bottle Mutations

- **`POST /api/v1/ingredients`:** `{ "name": "Vodka", "category": "spirit", "inStock"?: false }` (`name` trimmed `1–100` chars, `category` from `DOM-004` enum, `inStock` optional boolean defaulting to `false`).
- **`PATCH /api/v1/ingredients/{ingredientId}`:** `{ "name"?: "Vodka", "category"?: "spirit", "inStock"?: true }` (at least one field required; empty body `{}` → `422 VALIDATION_ERROR`). **`name` and `category` edits succeed even when `bottleCount > 0`, whereas supplying `inStock` when `bottleCount > 0` fails with `422 VALIDATION_ERROR`** (`DOM-004` Invariant 1).
- **`PUT /api/v1/ingredients/{ingredientId}/stock`:** `{ "inStock": true }` (rejected with `422 VALIDATION_ERROR` if `bottleCount > 0`).
- **`POST /api/v1/ingredients/{ingredientId}/bottles`:** `{ "brandName": "Grey Goose", "inStock"?: true, "note"?: "wheat-based" | null }` (`brandName` trimmed `1–120` chars, `inStock` optional boolean defaulting to `true`, `note` optional `<= 200` chars where empty/whitespace-only normalizes to `null`).
- **`PATCH /api/v1/bottles/{bottleId}`:** `{ "brandName"?: "...", "inStock"?: false, "note"?: "..." | null }` (at least one field required; `ingredientId` is immutable and supplying it fails with `422 VALIDATION_ERROR`).
- **`PUT /api/v1/bottles/{bottleId}/stock`:** `{ "inStock": false }`.

## Response / Ack Schema

- **`POST /api/v1/cocktails` (`201 Created`):** Returns the full Cocktail resource matching `CTR-003`'s `GET /api/v1/cocktails/{cocktailId}` schema (including computed `isMakeable` and `missingRequiredItems`).
- **`PUT` / `PATCH /api/v1/cocktails/{cocktailId}` (`200 OK`):** Returns the updated full Cocktail resource.
- **`DELETE /api/v1/cocktails/{cocktailId}` (`200 OK`):** `{ "id": "...", "deleted": true, "deletedReviewCount": 4, "deletedPhotoCount": 2 }`.
- **`POST /api/v1/cocktails/{cocktailId}/photos` (`201 Created`) & `PATCH /api/v1/cocktails/{cocktailId}/photos/{photoId}` (`200 OK`):** Returns the `CocktailPhoto` object matching `CTR-003`:

```json
{
  "id": "01941f2b-1234-7a00-9abc-001122334455",
  "isHero": true,
  "displayOrder": 0,
  "altText": "Negroni served over a large ice cube with orange peel",
  "variants": {
    "thumb": {
      "url": "/api/v1/media/cocktails/01941f2b-1234-7a00-9abc-001122334455/thumb",
      "width": 480,
      "height": 640,
      "byteSize": 68420,
      "mimeType": "image/webp"
    },
    "detail": {
      "url": "/api/v1/media/cocktails/01941f2b-1234-7a00-9abc-001122334455/detail",
      "width": 900,
      "height": 1200,
      "byteSize": 182310,
      "mimeType": "image/webp"
    },
    "display": {
      "url": "/api/v1/media/cocktails/01941f2b-1234-7a00-9abc-001122334455/display",
      "width": 1536,
      "height": 2048,
      "byteSize": 412900,
      "mimeType": "image/webp"
    }
  },
  "createdAt": "2026-12-10T18:31:00Z"
}
```

- **`PUT /api/v1/cocktails/{cocktailId}/photos/order` (`200 OK`):** `{ "cocktailId": "...", "photos": [ ... ] }`.
- **`DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}` (`200 OK`):**

```json
{
  "deletedPhotoId": "01941f2b-1234-7a00-9abc-001122334455",
  "promotedHeroPhotoId": "01941f2b-5678-7a00-9abc-001122334466",
  "remainingPhotoCount": 1
}
```

*(When deleting a non-Hero photo, `promotedHeroPhotoId` is `null`; when deleting the last photo, `promotedHeroPhotoId` is `null` and `remainingPhotoCount` is `0`.)*

- **`POST /api/v1/ingredients` (`201 Created`):** Returns the created Canonical Ingredient resource matching `CTR-003`'s `GET /api/v1/ingredients/{ingredientId}` schema (`{ id, name, category, stockMode: "direct", directInStock, inStock, bottleCount: 0, inStockBottleCount: 0, referencingCocktailCount: 0, bottles: [], createdAt, updatedAt }`).
- **`PATCH /api/v1/ingredients/{ingredientId}` (`200 OK`):** Returns the updated Canonical Ingredient resource matching `CTR-003` plus `"affectedMakeableCocktailCount": <integer>` (`0` if only `name` or `category` changed).
- **`PUT /api/v1/ingredients/{ingredientId}/stock` (`200 OK`):** Returns the updated Canonical Ingredient resource (matching `CTR-003`) plus `"affectedMakeableCocktailCount": 6`.
- **`DELETE /api/v1/ingredients/{ingredientId}` (`200 OK`):** `{ "deletedIngredientId": "...", "deleted": true }`.
- **`POST /api/v1/ingredients/{ingredientId}/bottles` (`201 Created`):** Returns `{ "bottle": { id, ingredientId, brandName, inStock, note, pinnedCocktailCount, createdAt, updatedAt }, "ingredient": { id, name, stockMode: "bottle_derived", inStock, bottleCount, inStockBottleCount }, "affectedMakeableCocktailCount": <integer> }`.
- **`PATCH /api/v1/bottles/{bottleId}` (`200 OK`):** Returns `{ "bottle": { id, ingredientId, brandName, inStock, note, pinnedCocktailCount, createdAt, updatedAt }, "ingredient": { id, name, stockMode: "bottle_derived", inStock, bottleCount, inStockBottleCount }, "affectedMakeableCocktailCount": <integer> }`.
- **`PUT /api/v1/bottles/{bottleId}/stock` (`200 OK`):** Returns `{ "bottle": { id, ingredientId, brandName, inStock, note, pinnedCocktailCount, createdAt, updatedAt }, "ingredient": { id, name, stockMode: "bottle_derived", inStock, bottleCount, inStockBottleCount }, "affectedMakeableCocktailCount": 3 }`.
- **`DELETE /api/v1/bottles/{bottleId}` (`200 OK`):** Returns `{ "deletedBottleId": "...", "ingredient": { id, name, stockMode, inStock, bottleCount, inStockBottleCount }, "revertedToDirectOutOfStock": true }`.

## Error & Failure Contract

All non-2xx responses use the standard `ADR-004` JSON error envelope `{ "error": { "code", "message", "retryable", "requestId", "details" } }`.

| Code / Condition | Meaning | Retryable |
| :--- | :--- | :---: |
| `400 BAD_REQUEST` | Malformed JSON body, missing `multipart/form-data` `file` part, invalid UUID path parameter, or cookie-authenticated request failing exact same-origin `Origin`/`Referer` CSRF verification (`ADR-002`, `CTR-002` middleware; `details: { reason: "csrf_origin_mismatch" }`). | `false` |
| `401 AUTH_REQUIRED` / `COHOST_SESSION_EXPIRED` / `API_TOKEN_INVALID` / `API_TOKEN_EXPIRED` / `API_TOKEN_REVOKED` / `DISPLAY_SESSION_*` | Missing, expired, or revoked credential (`ADR-002`, `ADR-004`). | `false` |
| `403 FORBIDDEN_COHOST_REQUIRED` | Bar Guest (Guest Pass only, or non-allowlisted / removed Google user) attempted a catalog or inventory mutation (`NFR-001`). | `false` |
| `403 FORBIDDEN_SCOPE` | Active, valid Promotion Display Session called a curation endpoint (`REV-002 [D5]`, `ADR-004` Section 2.2; display must **not** wipe cache). | `false` |
| `403 API_TOKEN_INSUFFICIENT_SCOPE` | `read` API Token called any `CTR-004` route, or `write` API Token called `DELETE /api/v1/cocktails/{cocktailId}` (`details: { requiredScope, actualScope }`). | `false` |
| `404 NOT_FOUND` | Target `cocktailId`, `photoId`, `ingredientId`, or `bottleId` does not exist. | `false` |
| `409 CONFIRMATION_REQUIRED` | `DELETE /api/v1/cocktails/{cocktailId}` on a Cocktail with `totalReviewCount >= 1` omitted `?confirmDeleteReviews=true`, OR supplied `?expectedReviewCount=<n>` did not match authoritative `totalReviewCount` (`REV-004 [D6]`; `details: { reviewCount, photoCount, confirmationParam, expectedReviewCountParam }`). | `false` |
| `409 REFERENCE_CONFLICT` | Attempted to delete a Canonical Ingredient referenced by existing Cocktails or still owning Stocked Bottles, or a Stocked Bottle pinned by existing Cocktails (`details: { referencingCocktails: [{ id, name }], stockedBottleCount? }`). | `false` |
| `409 DUPLICATE_RESOURCE` | Case-insensitive duplicate Cocktail `name`, Canonical Ingredient `name`, or Stocked Bottle `brandName` under the same ingredient. | `false` |
| `409 IDEMPOTENCY_KEY_CONFLICT` | Reused `Idempotency-Key` header on a `POST` route with a different request payload (`ADR-004`). | `false` |
| `413 PAYLOAD_TOO_LARGE` | Uploaded photo exceeds `10 MB` cap (`NFR-002`, `ADR-003`). | `false` |
| `415 UNSUPPORTED_MEDIA_TYPE` | Non-JSON body on JSON routes, non-multipart body on photo upload, or disallowed image MIME/magic bytes (e.g., SVG, animated GIF/WebP, PDF) (`ADR-003`). | `false` |
| `422 VALIDATION_ERROR` | Schema or domain rule violation: empty `recipeItems` or `preparationSteps`, `quantity: null` with a measured unit (outside `"top"`, `"rinse"`, `"to taste"`, `"garnish"`), nonexistent `ingredientId`/`pinnedBottleId` UUID in `recipeItems[]`, `pinnedBottleId` belonging to a different Canonical Ingredient, direct stock toggle (`PUT .../stock` or `PATCH` `inStock`) while `bottleCount > 0`, `isHero: false` on current Hero Photo, `displayOrder` supplied on `PATCH .../photos/{photoId}`, photo count `>= 20`, non-permutation photo reorder list, non-boolean `confirmDeleteReviews` or invalid `expectedReviewCount`, or corrupt/decompression-bomb image (`> 10,000 px` edge or `> 40 MP`). `details.fields` lists offending fields. | `false` |
| `429 RATE_LIMITED` | Mutation (`30 req/min`, burst `10`) or photo upload (`10/min`) quota exceeded; includes `Retry-After` and `X-RateLimit-*` headers (`ADR-004`). | `true` |
| `500 INTERNAL_ERROR` / `503 SERVICE_UNAVAILABLE` / `504 GATEWAY_TIMEOUT` | Transient PostgreSQL or Cloudflare R2 (`CTR-007`) failure, or `CMP-005`'s `max 2` `sharp` transform semaphore saturated on `POST .../photos` (`503 SERVICE_UNAVAILABLE` with **`Retry-After: 5`**); no partial writes or dangling DB photo pointers remain. | `true` |

## Compatibility & Versioning

- **Major Versioning (`ADR-004`):** Served under `/api/v1/`. Adding optional request fields or additive response properties is non-breaking within `v1`. Tightening required fields, renaming `confirmDeleteReviews`, or changing `write`/`admin` scope requirements requires `/api/v2/`.
- **OpenAPI 3.1 Publication (`REV-004 [D4]`):** Generated from shared Zod route schemas and published in the gated `GET /api/v1/openapi.json` spec (`ADR-001`, `ADR-004`).
- **Idempotency & Safe Retries (`ADR-004`):** Clients may safely retry `retryable: true` (`429`, `500`, `503`, `504`) responses on `PUT`/`PATCH` routes natively and on `POST` routes by attaching a stable `Idempotency-Key` (`<= 128` ASCII chars, cached `24 hours`). Clients MUST NOT blindly retry `retryable: false` responses.
