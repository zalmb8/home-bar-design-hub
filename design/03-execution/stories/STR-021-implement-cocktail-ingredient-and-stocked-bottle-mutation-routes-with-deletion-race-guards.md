---
id: STR-021
type: str
title: "Implement Cocktail, Ingredient, and Stocked Bottle Mutation Routes with Deletion Race Guards"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-004]
  implements: [CMP-002, CTR-004, DOM-003, DOM-004]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-004]
  informed_by: [RFC-001]
---

# STR-021: Implement Cocktail, Ingredient, and Stocked Bottle Mutation Routes with Deletion Race Guards

## Goal

Implement the `CTR-004` Cocktail, Canonical Ingredient, and Stocked Bottle mutation service (`src/modules/catalog/write-service.ts`) and all 12 corresponding `/api/v1/` Route Handlers, enforcing `write`+ vs. `admin`-only Cocktail deletion scopes, locked `FOR UPDATE` `expectedReviewCount` + `confirmDeleteReviews=true` deletion race protection (`REV-004 [D6]`), transactional `media_deletion_outbox` enqueueing on Cocktail cascade delete, `422` direct stock toggle rejection when `bottleCount > 0`, conservative last-bottle delete revert to `DirectOutOfStock`, and `409 REFERENCE_CONFLICT` guards.

## Scope

**In Scope:**

- Transactional mutation service `home-bar-app:src/modules/catalog/write-service.ts` implementing Cocktail create/replace/patch/guarded-delete, Canonical Ingredient create/patch/direct-stock/guarded-delete, and Stocked Bottle create/patch/stock/guarded-delete with `affectedMakeableCocktailCount` computation.
- Route Handlers (`POST`/`PUT`/`PATCH`/`DELETE`) across:
  - `home-bar-app:src/app/api/v1/cocktails/route.ts` (`POST`)
  - `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/route.ts` (`PUT`, `PATCH`, `DELETE`)
  - `home-bar-app:src/app/api/v1/ingredients/route.ts` (`POST`)
  - `home-bar-app:src/app/api/v1/ingredients/[ingredientId]/route.ts` (`PATCH`, `DELETE`)
  - `home-bar-app:src/app/api/v1/ingredients/[ingredientId]/stock/route.ts` (`PUT`)
  - `home-bar-app:src/app/api/v1/ingredients/[ingredientId]/bottles/route.ts` (`POST`)
  - `home-bar-app:src/app/api/v1/bottles/[bottleId]/route.ts` (`PATCH`, `DELETE`)
  - `home-bar-app:src/app/api/v1/bottles/[bottleId]/stock/route.ts` (`PUT`)
- `Idempotency-Key` support (`STR-009`) on all three `POST` mutation routes (`409 IDEMPOTENCY_KEY_CONFLICT` on mismatched payload).
- OpenAPI 3.1 registration of all 12 mutation operations (`src/lib/openapi/registry.ts`), appended to `home-bar-app:src/lib/openapi/manifest.ts`.

**Out of Scope:**

- Cocktail Photo gallery routes (`POST`/`PATCH`/`PUT .../order`/`DELETE /api/v1/cocktails/[cocktailId]/photos*`, owned by `STR-022`).
- `GET` read handlers (owned by `STR-020`).
- Co-Host Curation & Inventory React UIs (owned by `STR-024`).

## Target Files / Modules

- `home-bar-app:src/modules/catalog/write-service.ts` — ACID Drizzle transaction services for Cocktails, Canonical Ingredients, and Stocked Bottles + injectable `CTR-005`/`CTR-007` adapters.
- `home-bar-app:src/app/api/v1/cocktails/route.ts` — Adds `POST /api/v1/cocktails`.
- `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/route.ts` — Adds `PUT`, `PATCH`, `DELETE /api/v1/cocktails/{cocktailId}`.
- `home-bar-app:src/app/api/v1/ingredients/route.ts` — Adds `POST /api/v1/ingredients`.
- `home-bar-app:src/app/api/v1/ingredients/[ingredientId]/route.ts` — Adds `PATCH`, `DELETE /api/v1/ingredients/{ingredientId}`.
- `home-bar-app:src/app/api/v1/ingredients/[ingredientId]/stock/route.ts` — `PUT /api/v1/ingredients/{ingredientId}/stock`.
- `home-bar-app:src/app/api/v1/ingredients/[ingredientId]/bottles/route.ts` — `POST /api/v1/ingredients/{ingredientId}/bottles`.
- `home-bar-app:src/app/api/v1/bottles/[bottleId]/route.ts` — `PATCH`, `DELETE /api/v1/bottles/{bottleId}`.
- `home-bar-app:src/app/api/v1/bottles/[bottleId]/stock/route.ts` — `PUT /api/v1/bottles/{bottleId}/stock`.
- `home-bar-app:src/lib/openapi/manifest.ts` — Appends the 12 mutation registrations.

## Implementation Details

1. **Authorization, CSRF, Content-Type, Rate Limiting & Idempotency (`CTR-004`, `STR-003`, `STR-009`):**
   - Route policy for all 11 non-delete-cocktail mutations:
     ```ts
     const CATALOG_WRITE_POLICY = {
       allowedPrincipals: ["COHOST_BROWSER", "API_TOKEN"],
       requiredApiTokenScope: "write",
       isCoHostOnly: true,
       isPromotionRoute: false,
       isCheckIn: false,
       rateLimitBucket: "api_mutation",
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
   - Route policy for `DELETE /api/v1/cocktails/{cocktailId}`: identical except **`requiredApiTokenScope: "admin"`** (`write` token → `403 API_TOKEN_INSUFFICIENT_SCOPE` with `details: { requiredScope: "admin", actualScope: "write" }`).
   - Cookie CSRF failures return `400 BAD_REQUEST` (`details: { reason: "csrf_origin_mismatch" }`; never `403 FORBIDDEN_SCOPE`).
   - Non-JSON `Content-Type` on `POST`/`PUT`/`PATCH` routes returns `415 UNSUPPORTED_MEDIA_TYPE`; malformed JSON body returns `400 BAD_REQUEST`; malformed UUID path parameter returns `400 BAD_REQUEST`.
   - Wrap `POST /api/v1/cocktails`, `POST /api/v1/ingredients`, and `POST /api/v1/ingredients/{ingredientId}/bottles` with `STR-009` `withIdempotencyKey({ actorKey, idempotencyKey, method, path, requestFingerprint, execute })` when `Idempotency-Key` is supplied, passing the SHA-256 of the raw request body as `requestFingerprint` (`24h` replay cache; `409 IDEMPOTENCY_KEY_CONFLICT` on mismatched payload/path/method).
   - Emit `buildApiJsonHeaders(requestId, auth.rateLimitHeaders)` on every `2xx` response (`X-RateLimit-*` on `API_TOKEN` calls) and forward `auth.setCookieHeaders`.
   - Every `422` uses `details.fields` entries shaped `{ field, code, message }`.

2. **Cocktail Create, Replace & Partial Update (`POST`, `PUT`, `PATCH /api/v1/cocktails[/{cocktailId}]`, `DOM-003`):**
   - **Field validation & normalization (`422 VALIDATION_ERROR` with `details.fields` on failure):**
     - `name`: trimmed `1..120` chars.
     - `description`: optional string or `null`; trimmed, empty/whitespace → `null`, `<= 500` chars.
     - `preparationSteps`: array of `1..30` trimmed non-empty strings (`1..500` chars each).
     - `preparationNotes`: optional string or `null`; trimmed, empty/whitespace → `null`, `<= 1000` chars.
     - `attribution`: optional string or `null`; trimmed, empty/whitespace → `null`, `<= 200` chars.
     - `baseSpirit`: optional string or `null`; `trim().toLowerCase()`, empty → `null`, `<= 50` chars.
     - `flavorProfiles`: `0..10` strings, each `trim().toLowerCase()` (`1..40` chars), deduplicated preserving order (default `[]`).
     - `tags`: `0..15` strings, each `trim().toLowerCase()` (`1..40` chars), deduplicated preserving order (default `[]`).
     - `recipeItems`: minimum `1` item (required on `POST`/`PUT`; optional on `PATCH`, and when provided on `PATCH` atomically replaces the full list):
       - `ingredientId`: UUIDv7; `pinnedBottleId`: UUIDv7 or `null` (default `null`).
       - `unit`: trimmed `1..32` chars.
       - `quantity`: finite number with `0.001 <= quantity <= 9999.999` (`NUMERIC(8,3)`; values outside this range, including ones that would round to `0` or overflow, are `422 VALIDATION_ERROR` before any database write), OR `null` **strictly** when `unit.trim().toLowerCase()` ∈ `{"top", "rinse", "to taste", "garnish"}` (`422 VALIDATION_ERROR` otherwise).
       - `preparationNote`: optional string or `null`; trimmed, empty/whitespace → `null`, `<= 150` chars.
       - `isRequired`: boolean (default `true`); `displayOrder`: non-negative integer (`>= 0`).
     - `PATCH` rejects empty `{}` with `422 VALIDATION_ERROR`.
   - **Transaction & FK Validation:**
     - Inside one ACID transaction (acquiring `cocktails FOR UPDATE` on `PUT`/`PATCH`, returning `404 NOT_FOUND` if missing):
       1. Batch-verify every referenced `ingredientId` exists in `canonical_ingredients` and every non-null `pinnedBottleId` exists in `stocked_bottles` AND satisfies `bottle.ingredient_id === item.ingredientId` — any missing UUID or cross-ingredient pin throws **`422 VALIDATION_ERROR`** with exact `details.fields` `field` values (e.g., `recipeItems[0].pinnedBottleId`), backed by PostgreSQL's composite FK.
          - **FK race:** an ingredient or bottle deleted between this check and the insert raises SQLSTATE `23503`. Map by constraint name: `recipe_items_ingredient_id_fkey` or `recipe_items_pinned_bottle_fk` → `422 VALIDATION_ERROR` (never `500`).
       2. Insert or update `cocktails` (mapping PostgreSQL SQLSTATE `23505` on `cocktails_name_lower_uniq` to **`409 DUPLICATE_RESOURCE`**).
       3. On `POST`, `PUT`, or `PATCH` with `recipeItems`: delete prior `recipe_items` (on update) and insert all new `recipe_items` with fresh UUIDv7 IDs.
     - Inside the same transaction, build the full Cocktail detail response body via `STR-020` `getCocktailDetail(cocktailId, { includeTotalReviewCount }, tx)` so `withIdempotencyKey` can persist the full cached response prior to commit; send the response after commit (`201 Created` for `POST`, `200 OK` for `PUT`/`PATCH`, including `totalReviewCount` for `COHOST_BROWSER` and `API_TOKEN (admin)`).

3. **Guarded Destructive Cocktail Deletion (`DELETE /api/v1/cocktails/{cocktailId}`, `REV-004 [D6]`):**
   - Parse query params strictly:
     - `confirmDeleteReviews`: optional `"true" | "false"` (default `false`; invalid → `422 VALIDATION_ERROR`).
     - `expectedReviewCount`: optional base-10 non-negative integer (`>= 0`; negative/float/alpha → `422 VALIDATION_ERROR`).
   - Execute inside one PostgreSQL transaction:
     1. Lock target Cocktail: `SELECT id FROM cocktails WHERE id = $1 FOR UPDATE`. If zero rows → `404 NOT_FOUND`.
     2. Query authoritative total (`visible` + `hidden`) Review count via `CTR-005` `const totalReviewCount = await getCocktailTotalReviewCount(tx, cocktailId)` (fail-closed `503 SERVICE_UNAVAILABLE` on DB error).
     3. Query attached photos: `const photos = await tx.select({ id: cocktailPhotos.id }).from(cocktailPhotos).where(eq(cocktailPhotos.cocktailId, cocktailId))`; `photoCount = photos.length`.
     4. **Optimistic concurrent-Review race check:** If `expectedReviewCount !== undefined && totalReviewCount !== expectedReviewCount`, abort transaction with **`409 CONFIRMATION_REQUIRED`** and `details: { reviewCount: totalReviewCount, photoCount, confirmationParam: "confirmDeleteReviews=true", expectedReviewCountParam: "expectedReviewCount" }`.
     5. **Explicit confirmation check:** Else if `totalReviewCount >= 1 && !confirmDeleteReviews`, abort transaction with **`409 CONFIRMATION_REQUIRED`** and identical `details`.
     6. **Atomic deletion + outbox enqueue:**
        - Build all `3 * photoCount` object keys via `buildCocktailPhotoKeys(cocktailId, photo.id)` (`STR-013`) and call `await enqueueMediaDeletions(tx, allKeys)` (`STR-015`).
        - Execute `DELETE FROM cocktails WHERE id = $1` (atomically cascading `recipe_items`, `cocktail_photos`, `reviews`, `review_hides`, and `promotion_cocktail_overrides`).
   - Immediately after commit, invoke `triggerOutboxDrain()` (`STR-015`, non-blocking best-effort).
   - Return `200 OK` `{ id: cocktailId, deleted: true, deletedReviewCount: totalReviewCount, deletedPhotoCount: photoCount }`.

4. **Canonical Ingredient Mutations (`POST`, `PATCH`, `PUT .../stock`, `DELETE`, `DOM-004`):**
   - Helper `computeAffectedMakeableCount(tx, ingredientId, mutateFn)`: snapshots `isMakeable` boolean for every distinct Cocktail referencing `ingredientId` inside the locked transaction before and after `mutateFn`, returning the exact count of Cocktails whose `isMakeable` flipped (`true -> false` or `false -> true`).
   - **`POST /api/v1/ingredients` (`201 Created`):** Validates `{ name (1..100 trimmed), category (DOM-004 enum), inStock?: false }`. Maps duplicate name (`23505`) → `409 DUPLICATE_RESOURCE`. Returns full `CTR-003` ingredient resource (`stockMode: "direct"`, `bottleCount: 0`, `bottles: []`).
   - **`PATCH /api/v1/ingredients/{ingredientId}` (`200 OK`):** Rejects empty `{}` (`422`). Locks `canonical_ingredients FOR UPDATE` (`404` if missing). Checks child `bottleCount`: if `body.inStock !== undefined && bottleCount > 0` → **`422 VALIDATION_ERROR`** (`DOM-004` Invariant 1); **`name` and `category` edits succeed even when `bottleCount > 0`**. Maps duplicate name → `409 DUPLICATE_RESOURCE`. Returns updated ingredient resource + `affectedMakeableCocktailCount` (`0` if `inStock` unchanged).
   - **`PUT /api/v1/ingredients/{ingredientId}/stock` (`200 OK`):** Validates `{ inStock: boolean }`. Locks `canonical_ingredients FOR UPDATE` (`404` if missing). If `bottleCount > 0` → **`422 VALIDATION_ERROR`**. Updates `direct_in_stock` + `updated_at`, returns updated ingredient resource + `affectedMakeableCocktailCount`.
   - **`DELETE /api/v1/ingredients/{ingredientId}` (`200 OK`):** Locks `canonical_ingredients FOR UPDATE` (`404` if missing). Queries distinct referencing Cocktails (`SELECT DISTINCT c.id, c.name FROM recipe_items ri JOIN cocktails c ON c.id = ri.cocktail_id WHERE ri.ingredient_id = $1 ORDER BY c.name ASC, c.id ASC`) and `stockedBottleCount = COUNT(stocked_bottles WHERE ingredient_id = $1)`. If `referencingCocktails.length > 0 || stockedBottleCount > 0` → **`409 REFERENCE_CONFLICT`** with `details: { referencingCocktails, stockedBottleCount }`. Otherwise deletes and returns `200 OK` `{ deletedIngredientId: ingredientId, deleted: true }`.

5. **Stocked Bottle Mutations & Conservative Last-Bottle Revert (`POST`, `PATCH`, `PUT .../stock`, `DELETE`, `DOM-004`):**
   - **`POST /api/v1/ingredients/{ingredientId}/bottles` (`201 Created`):** Validates `{ brandName (1..120 trimmed), inStock?: true, note?: string | null (<= 200 trimmed, empty -> null) }`. Inside tx, locks parent `canonical_ingredients FOR UPDATE` (`404` if missing). Counts `priorBottleCount`; inserts bottle (mapping `23505` → `409 DUPLICATE_RESOURCE`); if `priorBottleCount === 0`, atomically sets `canonical_ingredients.direct_in_stock = false` (`DOM-004` `addFirstBottle`); bumps parent `updated_at`. Computes `affectedMakeableCocktailCount`. Returns `201 Created` `{ bottle, ingredient: { id, name, stockMode: "bottle_derived", inStock, bottleCount, inStockBottleCount }, affectedMakeableCocktailCount }`.
   - **`PATCH /api/v1/bottles/{bottleId}` (`200 OK`):** Strict Zod `.strict()` schema `{ brandName?, note?, inStock? }` (rejects empty `{}` and rejects any `ingredientId` field with **`422 VALIDATION_ERROR`** per `DOM-004` Invariant 3). Inside tx, locates bottle (`404` if missing), locks parent `canonical_ingredients FOR UPDATE`, re-reads bottle under lock, updates bottle (mapping `23505` → `409 DUPLICATE_RESOURCE`) and parent `updated_at`, computes `affectedMakeableCocktailCount`, and returns `200 OK` `{ bottle, ingredient, affectedMakeableCocktailCount }`.
   - **`PUT /api/v1/bottles/{bottleId}/stock` (`200 OK`):** Validates `{ inStock: boolean }`. Inside tx, locks parent `canonical_ingredients FOR UPDATE`, updates `stocked_bottles.in_stock` + `updated_at` and parent `updated_at`, computes `affectedMakeableCocktailCount`, returns `200 OK` `{ bottle, ingredient, affectedMakeableCocktailCount }`.
   - **`DELETE /api/v1/bottles/{bottleId}` (`200 OK`):** Inside one PostgreSQL transaction:
     1. Look up bottle's `ingredient_id` (`404 NOT_FOUND` if missing), then acquire **`SELECT id FROM canonical_ingredients WHERE id = $ingredientId FOR UPDATE`** and verify bottle still exists (`404` if concurrently deleted).
     2. Query pinning Cocktails (`SELECT DISTINCT c.id, c.name FROM recipe_items ri JOIN cocktails c ON c.id = ri.cocktail_id WHERE ri.pinned_bottle_id = $bottleId ORDER BY c.name ASC, c.id ASC`). If non-empty → abort with **`409 REFERENCE_CONFLICT`** (`details: { referencingCocktails }`).
     3. Delete bottle row. Count remaining `stocked_bottles` for `ingredientId` and `inStockBottleCount`.
     4. **Conservative last-bottle revert (`DOM-004` Invariant 2):** If `remainingBottleCount === 0`, atomically execute `UPDATE canonical_ingredients SET direct_in_stock = false, updated_at = $now WHERE id = $ingredientId` and set `revertedToDirectOutOfStock = true`; otherwise update parent `updated_at = $now` and set `revertedToDirectOutOfStock = false`.
     5. Return `200 OK` `{ deletedBottleId: bottleId, ingredient: { id, name, stockMode, inStock, bottleCount: remainingBottleCount, inStockBottleCount }, revertedToDirectOutOfStock }`.

6. **OpenAPI 3.1 Registration (`src/lib/openapi/registry.ts` + `manifest.ts`):**
   - Register all 12 mutation routes with full Zod request/response schemas, `Idempotency-Key` header parameter on `POST` routes, `write` vs. `admin` scope documentation, and complete error status matrix (`400`, `401`, `403`, `404`, `409`, `415`, `422`, `429`, `503`).

## Acceptance Criteria

- [ ] `POST`/`PUT`/`PATCH` Cocktails enforce minimum `1` `recipeItems` and `preparationSteps`, `quantity: null` strictly for `"top" | "rinse" | "to taste" | "garnish"`, nonexistent `ingredientId`/`pinnedBottleId` `422`, cross-ingredient pin `422`, and case-insensitive duplicate name `409 DUPLICATE_RESOURCE`.
- [ ] `DELETE /api/v1/cocktails/{cocktailId}` rejects `write` API Tokens with `403 API_TOKEN_INSUFFICIENT_SCOPE` (`requiredScope: "admin"`), allows `COHOST_BROWSER` and `admin` API Tokens, catches mid-dialog Reviews via `expectedReviewCount` (`0 -> 1` or `N -> N + 1`) and missing `confirmDeleteReviews=true` inside `cocktails FOR UPDATE` with `409 CONFIRMATION_REQUIRED` (`details.reviewCount` updated), enqueues all `3 * photoCount` keys via `enqueueMediaDeletions(tx, ...)`, and calls `triggerOutboxDrain()` post-commit.
- [ ] `PUT /api/v1/ingredients/{ingredientId}/stock` and `PATCH` with `inStock` return `422 VALIDATION_ERROR` while `bottleCount > 0`, while `PATCH` `name`/`category` succeeds when `bottleCount > 0`.
- [ ] `DELETE /api/v1/bottles/{bottleId}` acquires `canonical_ingredients FOR UPDATE`, rejects pinned bottles with `409 REFERENCE_CONFLICT` (`referencingCocktails`), and atomically reverts the parent ingredient to `DirectOutOfStock` (`direct_in_stock = false`, `revertedToDirectOutOfStock: true`) when the last bottle is deleted—even under concurrent last-bottle deletions.
- [ ] `DELETE /api/v1/ingredients/{ingredientId}` returns `409 REFERENCE_CONFLICT` listing `referencingCocktails` and `stockedBottleCount` whenever referenced by any Cocktail or owning any bottle.
- [ ] `PATCH /api/v1/bottles/{bottleId}` rejects `ingredientId` mutation with `422 VALIDATION_ERROR`, and `POST` routes honor `Idempotency-Key` (`24h` replay / `409 IDEMPOTENCY_KEY_CONFLICT`).

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `write` `API_TOKEN` calls `DELETE /api/v1/cocktails/{cocktailId}` | `403 API_TOKEN_INSUFFICIENT_SCOPE` (`details: { requiredScope: "admin", actualScope: "write" }`). |
| Bar Guest (`GUEST_PASS`) calls any `CTR-004` mutation; sole active `hb_display` calls any mutation | Guest → `403 FORBIDDEN_COHOST_REQUIRED`; active `hb_display` → `403 FORBIDDEN_SCOPE` (after `401 DISPLAY_SESSION_*`). |
| Co-Host dialog saw `totalReviewCount = 0`, submits `DELETE ...?expectedReviewCount=0`, and a guest submits a Review 10ms earlier | Inside `cocktails FOR UPDATE`, `totalReviewCount === 1 !== 0` → aborts with `409 CONFIRMATION_REQUIRED` (`details.reviewCount: 1`); zero Cocktail/Review/Photo deletion occurs. |
| `admin` `API_TOKEN` calls `DELETE ...?confirmDeleteReviews=true` (omitting `expectedReviewCount`) on a Cocktail with 3 Reviews | Explicitly confirmed: enqueues photo keys, cascades Reviews/hides/overrides/photos/Cocktail, returns `200 OK` `{ deleted: true, deletedReviewCount: 3, deletedPhotoCount }`. |
| Two concurrent `DELETE /api/v1/bottles/{id}` requests delete the last two bottles of `Vodka` simultaneously | `canonical_ingredients FOR UPDATE` serializes both transactions: first returns `revertedToDirectOutOfStock: false` (`bottleCount: 1`), second returns `revertedToDirectOutOfStock: true` (`bottleCount: 0`, `direct_in_stock: false`, `stockMode: "direct"`, `inStock: false`). |
| `PATCH /api/v1/cocktails/{id}` omits `recipeItems` and updates only `description` | Updates `description` and `updated_at`, leaving existing `recipe_items` and `cocktail_photos` untouched. |
| `POST /api/v1/cocktails` with `quantity: null, unit: "oz"` or `recipeItems: []` | `422 VALIDATION_ERROR` with `details.fields`. |
| `quantity` of `0.0004` or `10000` | `422 VALIDATION_ERROR`; no database error. |
| Referenced ingredient or pinned bottle deleted between the pre-check and the `recipe_items` insert | `23503` mapped by constraint name to `422 VALIDATION_ERROR`; transaction rolls back. |
| Cookie `POST`/`PUT`/`PATCH`/`DELETE` with mismatched `Origin` | `400 BAD_REQUEST` (`details: { reason: "csrf_origin_mismatch" }`; never `403 FORBIDDEN_SCOPE`). |
| `updated_at` has an insert default only *(routed from `STR-018` review `DI-N1`)* | Explicitly bump `cocktails.updated_at` on `PUT`/`PATCH` including recipe-only edits (`DOM-003`), and bump `canonical_ingredients.updated_at` on ingredient `PATCH`. |
| Non-space whitespace in ingredient/bottle names *(routed from `STR-019` review `DI-N3`)* | Trim all Unicode whitespace (`.trim()`) on ingredient and bottle names before validation and persistence so tab/newline-only names cannot pass PostgreSQL `btrim()` and collapse to empty `keyIngredients[]` entries. |
| Bounded JSON body reading & `Idempotency-Key` raw fingerprint *(routed from Wave 0B PR #77 review `RES-N2`, `DI-N1`)* | Always finish reading and validating the JSON request body (using `src/lib/http/json.ts`) strictly BEFORE acquiring any DB lock or transaction (`RES-N2`), and expose/capture the raw UTF-8 body bytes for `withIdempotencyKey`'s SHA-256 `requestFingerprint` (`DI-N1`). |
| Upper bound on `recipeItems` per Cocktail *(routed from `STR-020` PR #82 review `RES-N3`)* | Validate a reasonable upper bound on `recipeItems` array length (e.g., `<= 50`) so a single Cocktail write cannot create unbounded rows loaded by `read-service.ts`. |

## Verification

- Story prerequisites: `STR-003`, `STR-009`, `STR-013` (`buildCocktailPhotoKeys`), `STR-015`, `STR-019`, `STR-020` (strictly before this story: shared route files and `getCocktailDetail`), `STR-026`.
- Verified by `VER-004` (`home-bar-app:tests/catalog/write-routes.integration.test.ts`, Cases `T16`–`T21`) executed via `npm run test:integration -- tests/catalog/write-routes.integration.test.ts` in `home-bar-app`.
