---
id: CTR-004
type: ctr
title: "Co-Host and API Client Catalog and Inventory API"
altitude: logical
status: draft
owner: "@zalmb8"
updated: 2026-12-18
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CTR-004: Co-Host and API Client Catalog and Inventory API

## Overview

Authoritative HTTP mutation API exposed by **Catalog and Inventory** (`CMP-002`) under `/api/v1/` (`ADR-004`) enabling **Household Co-Hosts** (`ACT-001`, `FLW-001`) and scoped programmatic **API Clients** (`ACT-003`, `FLW-005`) to curate **Cocktails**, **Recipe Items**, **Cocktail Photo** galleries (coordinating binary validation, derivative processing, and outbox cleanup with `CMP-005` / `CTR-007`), **Canonical Ingredients**, **Stocked Bottles**, and binary **On-Hand Inventory** stock state.

This contract explicitly resolves **`REV-004 [D6]`** (destructive Cocktail deletion confirmation guard protecting guest Reviews) and aligns with **`REV-002 [D1]`** (Hero Photo deletion auto-promotion), **`REV-004 [D4]`** (`multipart/form-data` uploads, idempotency, OpenAPI 3.1), and **`NFR-001`** (`write` vs. `admin` scope boundaries).

## Interface Definition

- **Protocol:** HTTPS / REST JSON (`/api/v1/`, `camelCase` JSON bodies and query parameters; `multipart/form-data` for photo uploads per `ADR-003`/`ADR-004`). All responses include `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, `Cache-Control: no-store`, and `Vary: Authorization, Cookie`.
- **Operations & Required Authorization Tier:**

| Method & Endpoint | Operation | Co-Host Browser | API Token Scope | Idempotency |
| :--- | :--- | :---: | :---: | :--- |
| `POST /api/v1/cocktails` | Create Cocktail + Recipe Items | Allowed | `write`+ | Optional `Idempotency-Key` |
| `PUT /api/v1/cocktails/{cocktailId}` | Full Cocktail + Recipe Items replacement | Allowed | `write`+ | Naturally idempotent |
| `PATCH /api/v1/cocktails/{cocktailId}` | Partial Cocktail update (optional full `recipeItems` replace) | Allowed | `write`+ | Idempotent for absolute fields |
| `DELETE /api/v1/cocktails/{cocktailId}` | Hard-delete Cocktail + Photos + Reviews + Overrides (`REV-004 [D6]`) | Allowed | **`admin` ONLY** | `200` on first delete, `404` thereafter |
| `POST /api/v1/cocktails/{cocktailId}/photos` | Upload Cocktail Photo (`multipart/form-data`; invokes `CTR-007` pipeline) | Allowed | `write`+ | Optional `Idempotency-Key` |
| `PATCH /api/v1/cocktails/{cocktailId}/photos/{photoId}` | Designate Hero Photo (`isHero: true`), update `displayOrder` or `altText` | Allowed | `write`+ | Naturally idempotent |
| `PUT /api/v1/cocktails/{cocktailId}/photos/order` | Atomically reorder all photos in a Cocktail gallery | Allowed | `write`+ | Naturally idempotent |
| `DELETE /api/v1/cocktails/{cocktailId}/photos/{photoId}` | Delete Cocktail Photo (auto-promotes Hero per `REV-002 [D1]`; enqueues outbox via `CTR-007`) | Allowed | `write`+ | `200` on first delete, `404` thereafter |
| `POST /api/v1/ingredients` | Create Canonical Ingredient | Allowed | `write`+ | Optional `Idempotency-Key` |
| `PATCH /api/v1/ingredients/{ingredientId}` | Rename, recategorize, or set direct `inStock` (only when `bottleCount == 0`) | Allowed | `write`+ | Idempotent for absolute fields |
| `PUT /api/v1/ingredients/{ingredientId}/stock` | Set direct `inStock` boolean (`422` when `bottleCount > 0`) | Allowed | `write`+ | Naturally idempotent |
| `DELETE /api/v1/ingredients/{ingredientId}` | Delete unreferenced Canonical Ingredient with `0` bottles | Allowed | `write`+ | `204` on first delete, `404` thereafter |
| `POST /api/v1/ingredients/{ingredientId}/bottles` | Add Stocked Bottle under Canonical Ingredient | Allowed | `write`+ | Optional `Idempotency-Key` |
| `PATCH /api/v1/bottles/{bottleId}` | Update `brandName`, `note`, or `inStock` (`ingredientId` immutable) | Allowed | `write`+ | Idempotent for absolute fields |
| `PUT /api/v1/bottles/{bottleId}/stock` | Set Stocked Bottle `inStock` boolean (recomputes parent & Makeable) | Allowed | `write`+ | Naturally idempotent |
| `DELETE /api/v1/bottles/{bottleId}` | Delete unpinned Stocked Bottle (reverts parent to `DirectOutOfStock` if last bottle) | Allowed | `write`+ | `200` on first delete, `404` thereafter |

- **Auth & CSRF (`NFR-001`, `ADR-002`):**
  - **Co-Host Browser:** Valid `hb_identity` session verified against `COHOST_ALLOWLIST` on every request (`verified_email` only), plus exact same-origin `Origin`/`Referer` check (`ADR-002`).
  - **API Client:** `Authorization: Bearer hb_tok_...` evaluated exclusively as `ACT-003` (never falls back to cookies). `read` tokens receive `403 API_TOKEN_INSUFFICIENT_SCOPE` on all `CTR-004` routes; `write` tokens receive `403 API_TOKEN_INSUFFICIENT_SCOPE` (`requiredScope: "admin"`, `actualScope: "write"`) on `DELETE /api/v1/cocktails/{cocktailId}`.
  - **Bar Guest & Promotion Display Session:** Non-allowlisted Google users and Guest Pass callers receive `403 FORBIDDEN_COHOST_REQUIRED`; active Promotion Display Sessions receive `403 FORBIDDEN_SCOPE` (evaluated after `401 DISPLAY_SESSION_*` revocation/expiry checks per `REV-002 [D5]`).
- **Rate Limits (`ADR-004`):** API Token mutations are capped at `30 req/min` (burst `10`) per `apiTokenId`; Cocktail Photo uploads (`POST .../photos`) are capped at `10 uploads/min` per `apiTokenId` or Co-Host ID to bound in-process `sharp` CPU/RAM spikes (`NFR-002`, `ADR-003`).

### Destructive Cocktail Deletion Confirmation Guard (`REV-004 [D6]` Resolution)

`DELETE /api/v1/cocktails/{cocktailId}` permanently destroys the Cocktail, all attached Cocktail Photos, Promotion Mode overrides, and **all guest and Co-Host Reviews** (including High-Rater Comments and retained moderation hides in `DOM-005`). To guard against accidental automated invocations and mid-confirmation race conditions (`FLW-001`, `FLW-005`, `REV-004 [D6]`):

1. The endpoint accepts an explicit optional boolean query parameter **`?confirmDeleteReviews=true`** (default `false`).
2. Inside the deletion PostgreSQL transaction (holding `FOR UPDATE` on `cocktails`), the server queries the authoritative total count of `Review` rows attached to `cocktailId` (both `visible` and `hidden`, via `CMP-003` tables) and attached `CocktailPhoto` rows.
3. **Guard Check:** If `reviewCount >= 1` AND `confirmDeleteReviews !== true`, the server aborts the transaction with zero state change and returns **`409 Conflict`**:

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
         "confirmationParam": "confirmDeleteReviews=true"
       }
     }
   }
   ```

4. **Confirmed Execution:** When `reviewCount === 0` OR `confirmDeleteReviews=true`, the server executes atomically inside one transaction:
   - Enqueues all `3 * photoCount` WebP derivative keys into `media_deletion_outbox` (`CMP-005` / `CTR-007`, `ADR-003`).
   - Cascade-deletes all `Review` rows and retained per-(author, Cocktail) hide records (`DOM-005`), Promotion Mode overrides (`DOM-006`), `RecipeItem` rows, `CocktailPhoto` rows, and the `Cocktail` row.
   - Immediately after commit, triggers best-effort `MediaBlobStore.delete` via `CTR-007` and returns `200 OK` with `{ "id", "deleted": true, "deletedReviewCount", "deletedPhotoCount" }`.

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
- Every `pinnedBottleId` is validated against `stocked_bottles.ingredient_id == ingredientId` (`422 VALIDATION_ERROR` on mismatch, backed by PostgreSQL composite FK in `DOM-003`).

### Upload, Update & Reorder Cocktail Photos (`CTR-007` Coordination)

- **`POST /api/v1/cocktails/{cocktailId}/photos` (`multipart/form-data`, `ADR-003`/`ADR-004`):**
  - `file` (required binary part, `<= 10 MB`, magic-byte verified JPEG/PNG/WebP/HEIC/HEIF via `CTR-007`).
  - `isHero` (optional string `"true"` | `"false"`; forced `true` when Cocktail is currently in `NoPhotos` per `DOM-003`).
  - `displayOrder` (optional non-negative integer; defaults to appending at end of gallery).
  - `altText` (optional string, `<= 200` chars).
- **`PATCH /api/v1/cocktails/{cocktailId}/photos/{photoId}` (`application/json`):**
  - `{ "isHero": true, "displayOrder": 0, "altText": "..." }` (all fields optional; `isHero: false` on the current Hero Photo is rejected with `422 VALIDATION_ERROR` per `DOM-003`).
- **`PUT /api/v1/cocktails/{cocktailId}/photos/order` (`application/json`):**
  - `{ "photoIds": ["<uuid-1>", "<uuid-2>", "<uuid-3>"] }` — must be an exact permutation of every photo ID on `cocktailId`.

### Canonical Ingredient & Stocked Bottle Mutations

- **`POST /api/v1/ingredients`:** `{ "name": "Vodka", "category": "spirit", "inStock": false }` (`inStock` optional, defaults to `false`).
- **`PUT /api/v1/ingredients/{ingredientId}/stock`:** `{ "inStock": true }` (rejected with `422 VALIDATION_ERROR` if `bottleCount > 0`).
- **`POST /api/v1/ingredients/{ingredientId}/bottles`:** `{ "brandName": "Grey Goose", "inStock": true, "note": "wheat-based" }`.
- **`PATCH /api/v1/bottles/{bottleId}`:** `{ "brandName": "...", "inStock": false, "note": "..." }` (`ingredientId` cannot be changed).
- **`PUT /api/v1/bottles/{bottleId}/stock`:** `{ "inStock": false }`.

## Response / Ack Schema

- **`POST /api/v1/cocktails` (`201 Created`):** Returns the full Cocktail resource matching `CTR-003`'s `GET /api/v1/cocktails/{cocktailId}` schema (including computed `isMakeable` and `missingRequiredItems`).
- **`PUT` / `PATCH /api/v1/cocktails/{cocktailId}` (`200 OK`):** Returns the updated full Cocktail resource.
- **`DELETE /api/v1/cocktails/{cocktailId}` (`200 OK`):** `{ "id": "...", "deleted": true, "deletedReviewCount": 4, "deletedPhotoCount": 2 }`.
- **`POST /api/v1/cocktails/{cocktailId}/photos` (`201 Created`) & `PATCH` (`200 OK`):** Returns the `CocktailPhoto` object (`id`, `isHero`, `displayOrder`, `altText`, `variants.{thumb,detail,display}`, `createdAt`).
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

- **`PUT /api/v1/ingredients/{ingredientId}/stock` (`200 OK`):** Returns the updated Canonical Ingredient resource (matching `CTR-003`) plus `"affectedMakeableCocktailCount": 6`.
- **`PUT /api/v1/bottles/{bottleId}/stock` (`200 OK`):** Returns `{ "bottle": { ... }, "ingredient": { "id", "name", "stockMode", "inStock", "bottleCount", "inStockBottleCount" }, "affectedMakeableCocktailCount": 3 }`.
- **`DELETE /api/v1/bottles/{bottleId}` (`200 OK`):** Returns `{ "deletedBottleId": "...", "ingredient": { "id", "name", "stockMode": "direct", "inStock": false, "bottleCount": 0, "inStockBottleCount": 0 }, "revertedToDirectOutOfStock": true }`.
- **`DELETE /api/v1/ingredients/{ingredientId}` (`204 No Content`):** Empty body.

## Error & Failure Contract

All non-2xx responses use the standard `ADR-004` JSON error envelope `{ "error": { "code", "message", "retryable", "requestId", "details" } }`.

| Code / Condition | Meaning | Retryable |
| :--- | :--- | :---: |
| `400 BAD_REQUEST` | Malformed JSON body, missing `multipart/form-data` `file` part, or invalid UUID path parameter. | `false` |
| `401 AUTH_REQUIRED` / `COHOST_SESSION_EXPIRED` / `API_TOKEN_INVALID` / `API_TOKEN_EXPIRED` / `API_TOKEN_REVOKED` / `DISPLAY_SESSION_*` | Missing, expired, or revoked credential (`ADR-002`, `ADR-004`). | `false` |
| `403 FORBIDDEN_COHOST_REQUIRED` | Bar Guest (Guest Pass only, or non-allowlisted / removed Google user) attempted a catalog or inventory mutation (`NFR-001`). | `false` |
| `403 FORBIDDEN_SCOPE` | Active Promotion Display Session called a curation endpoint (`REV-002 [D5]`, must not wipe display), or cookie-authenticated request failed `Origin`/`Referer` CSRF check (`ADR-002`). | `false` |
| `403 API_TOKEN_INSUFFICIENT_SCOPE` | `read` API Token called any `CTR-004` route, or `write` API Token called `DELETE /api/v1/cocktails/{cocktailId}` (`details: { requiredScope, actualScope }`). | `false` |
| `404 NOT_FOUND` | Target `cocktailId`, `photoId`, `ingredientId`, or `bottleId` does not exist. | `false` |
| `409 CONFIRMATION_REQUIRED` | `DELETE /api/v1/cocktails/{cocktailId}` on a Cocktail with `reviewCount >= 1` omitted `?confirmDeleteReviews=true` (`REV-004 [D6]`; `details: { reviewCount, photoCount, confirmationParam }`). | `false` |
| `409 REFERENCE_CONFLICT` | Attempted to delete a Canonical Ingredient referenced by existing Cocktails or still owning Stocked Bottles, or a Stocked Bottle pinned by existing Cocktails (`details: { referencingCocktails: [{ id, name }], stockedBottleCount? }`). | `false` |
| `409 DUPLICATE_RESOURCE` | Case-insensitive duplicate Cocktail `name`, Canonical Ingredient `name`, or Stocked Bottle `brandName` under the same ingredient. | `false` |
| `409 IDEMPOTENCY_KEY_CONFLICT` | Reused `Idempotency-Key` header on a `POST` route with a different request payload (`ADR-004`). | `false` |
| `413 PAYLOAD_TOO_LARGE` | Uploaded photo exceeds `10 MB` cap (`NFR-002`, `ADR-003`). | `false` |
| `415 UNSUPPORTED_MEDIA_TYPE` | Non-JSON body on JSON routes, non-multipart body on photo upload, or disallowed image MIME/magic bytes (e.g., SVG, animated GIF/WebP, PDF) (`ADR-003`). | `false` |
| `422 VALIDATION_ERROR` | Schema or domain rule violation: empty `recipeItems` or `preparationSteps`, `pinnedBottleId` belonging to a different Canonical Ingredient, direct stock toggle while `bottleCount > 0`, `isHero: false` on current Hero Photo, photo count `>= 20`, non-permutation photo reorder list, corrupt/decompression-bomb image (`> 10,000 px` edge or `> 40 MP`). `details.fields` lists offending fields. | `false` |
| `429 RATE_LIMITED` | Mutation (`30 req/min`, burst `10`) or photo upload (`10/min`) quota exceeded; includes `Retry-After` and `X-RateLimit-*` headers (`ADR-004`). | `true` |
| `500 INTERNAL_ERROR` / `503 SERVICE_UNAVAILABLE` / `504 GATEWAY_TIMEOUT` | Transient PostgreSQL or Cloudflare R2 (`CTR-007`) failure; no partial writes or dangling DB photo pointers remain. | `true` |

## Compatibility & Versioning

- **Major Versioning (`ADR-004`):** Served under `/api/v1/`. Adding optional request fields or additive response properties is non-breaking within `v1`. Tightening required fields, renaming `confirmDeleteReviews`, or changing `write`/`admin` scope requirements requires `/api/v2/`.
- **OpenAPI 3.1 Publication (`REV-004 [D4]`):** Generated from shared Zod route schemas and published in the gated `GET /api/v1/openapi.json` spec (`ADR-001`, `ADR-004`).
- **Idempotency & Safe Retries (`ADR-004`):** Clients may safely retry `retryable: true` (`429`, `500`, `503`, `504`) responses on `PUT`/`PATCH` routes natively and on `POST` routes by attaching a stable `Idempotency-Key` (`<= 128` ASCII chars, cached `24 hours`). Clients MUST NOT blindly retry `retryable: false` responses.
