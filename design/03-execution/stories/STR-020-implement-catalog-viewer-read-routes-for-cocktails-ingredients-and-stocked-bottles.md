---
id: STR-020
type: str
title: "Implement Catalog Viewer Read Routes for Cocktails, Ingredients, and Stocked Bottles"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-004]
  implements: [CMP-002, CTR-003, DOM-003, DOM-004]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-004]
  informed_by: [RFC-001]
---

# STR-020: Implement Catalog Viewer Read Routes for Cocktails, Ingredients, and Stocked Bottles

## Goal

Implement the `CTR-003` Catalog Viewer read service (`src/modules/catalog/read-service.ts`) and all five authenticated read-only `/api/v1/` Next.js Route Handlers (`GET /api/v1/cocktails`, `GET /api/v1/cocktails/{cocktailId}`, `GET /api/v1/ingredients`, `GET /api/v1/ingredients/{ingredientId}`, and `GET /api/v1/bottles`), including filter normalization, strict pagination, fail-closed non-null `aggregateRating` hydration, Co-Host/`admin`-only `totalReviewCount`, and OpenAPI 3.1 registration.

## Scope

**In Scope:**

- Query/hydration service `home-bar-app:src/modules/catalog/read-service.ts` powering both the five `CTR-003` HTTP `GET` handlers and `STR-023`'s direct RSC Server Component reads (zero internal HTTP loopback).
- `GET` Route Handlers across:
  - `home-bar-app:src/app/api/v1/cocktails/route.ts`
  - `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/route.ts`
  - `home-bar-app:src/app/api/v1/ingredients/route.ts`
  - `home-bar-app:src/app/api/v1/ingredients/[ingredientId]/route.ts`
  - `home-bar-app:src/app/api/v1/bottles/route.ts`
- Query-parameter validation and normalization (`makeableOnly`, `q`, `brand`, `bottleId`, repeatable `ingredientId`/`baseSpirit`/`flavorProfile`/`tag`/`category`, `inStock`, `includeBottles`, allowlisted `sort`, strict `limit` `1..100` / `offset >= 0`).
- `CTR-005` in-process hydration (`getAggregateRatings`, `getCocktailTotalReviewCount`) with fail-closed `503 SERVICE_UNAVAILABLE` on DB error and strict omission of `totalReviewCount` for Bar Guests and `read`/`write` API Tokens.
- `getCatalogFilterFacets()` in-process query powering `STR-023`'s filter chips.
- Registration of all five `CTR-003` routes and Zod schemas (`src/lib/openapi/registry.ts`), appended to `home-bar-app:src/lib/openapi/manifest.ts`.

**Out of Scope:**

- Core live Makeable and `REV-002 [D3]` brand-search SQL builders and `CTR-003` in-process projections (owned by `STR-019`).
- `POST`/`PUT`/`PATCH`/`DELETE` mutation handlers co-located in `cocktails/*` and `ingredients/*` route files (added by `STR-021`).
- Photo gallery routes (`/api/v1/cocktails/[cocktailId]/photos*`, owned by `STR-022`).
- React Catalog Viewer UI pages (owned by `STR-023`).

## Target Files / Modules

- `home-bar-app:src/modules/catalog/read-service.ts` — Exports `listCocktails`, `getCocktailDetail`, `listIngredients`, `getIngredientDetail`, `listBottles`, `getCatalogFilterFacets`, query parser schemas, and injectable `CTR-005` review-projection adapter.
- `home-bar-app:src/app/api/v1/cocktails/route.ts` — `GET /api/v1/cocktails` handler + OpenAPI registration.
- `home-bar-app:src/app/api/v1/cocktails/[cocktailId]/route.ts` — `GET /api/v1/cocktails/{cocktailId}` handler + OpenAPI registration.
- `home-bar-app:src/app/api/v1/ingredients/route.ts` — `GET /api/v1/ingredients` handler + OpenAPI registration.
- `home-bar-app:src/app/api/v1/ingredients/[ingredientId]/route.ts` — `GET /api/v1/ingredients/{ingredientId}` handler + OpenAPI registration.
- `home-bar-app:src/app/api/v1/bottles/route.ts` — `GET /api/v1/bottles` handler + OpenAPI registration.
- `home-bar-app:src/lib/openapi/manifest.ts` — Appends the five `CTR-003` route registrations.

## Implementation Details

1. **Shared Auth, Headers & Rate-Limit Policy (`CTR-002`, `CTR-003`, `STR-003`, `STR-009`):**
   - Every `GET` route invokes `authenticateRequest(req, CATALOG_READ_POLICY)` first:
     ```ts
     const CATALOG_READ_POLICY = {
       allowedPrincipals: [
         "GUEST_PASS",
         "BAR_GUEST_AUTH_UNLOCKED",
         "COHOST_BROWSER",
         "API_TOKEN",
       ],
       requiredApiTokenScope: "read",
       isPromotionRoute: false,
       isCheckIn: false,
       rateLimitBucket: "api_read",
       failureMode: "api_json",
     } satisfies RoutePolicy;
     ```
   - Active sole `DISPLAY_SESSION` (`hb_display`) is evaluated auth-before-scope by `authenticateRequest` (`401 DISPLAY_SESSION_*` clearing cookie before `403 FORBIDDEN_SCOPE` preserving cookie).
   - Emit `buildApiJsonHeaders(requestId, auth.rateLimitHeaders)` (`Content-Type: application/json; charset=utf-8`, `Cache-Control: no-store`, `Vary: Authorization, Cookie`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, plus `X-RateLimit-Limit`, `X-RateLimit-Remaining`, `X-RateLimit-Reset` on `2xx` `API_TOKEN` responses) and forward `auth.setCookieHeaders` (stale-cookie clears).
   - Validation failures use `details.fields` entries shaped `{ field, code, message }`.

2. **Strict Query Parsing & Normalization (`CTR-003`, `STR-003`):**
   - Use `parsePaginationParams` (`limit` `1..100` default `50`, `offset >= 0` default `0`, strict `422 VALIDATION_ERROR` with zero clamping), `parseSearchQuery` (`q` trimmed `<= 200` chars; empty/whitespace → `null`), and `parseSortParam` from `src/lib/http/pagination.ts`.
   - Strict boolean query parser (`parseStrictBooleanParam`): accepts ONLY `"true"` or `"false"` (case-sensitive or lowercase exact match); any other non-empty string (`"1"`, `"yes"`, `"foo"`) throws `422 VALIDATION_ERROR`.
   - UUID validation:
     - **Path parameters** (`cocktailId`, `ingredientId`): malformed UUID throws **`400 BAD_REQUEST`** (`CTR-003` Error Contract).
     - **Query parameters** (`bottleId`, repeatable `ingredientId`): malformed UUID throws **`422 VALIDATION_ERROR`**; valid syntactically well-formed UUID that does not exist in PostgreSQL returns **`200 OK`** with `{ items: [], pagination: { limit, offset, total: 0, hasMore: false } }`.
   - **Repeatable facet normalization:** For `baseSpirit`, `flavorProfile`, `tag` (and `category` on `/ingredients`), read `searchParams.getAll(param)`, map each element through `.trim().toLowerCase()`, drop empty strings, and deduplicate. Unknown `category` values after normalization throw `422 VALIDATION_ERROR`. Uppercase inputs (e.g., `?baseSpirit=Gin&baseSpirit=bourbon`) normalize cleanly to `["gin", "bourbon"]`.

3. **`GET /api/v1/cocktails` (`listCocktails`):**
   - **`matchedBottles[]` with `q` + `brand`:** both filters apply to Cocktails with `AND` (intersection). `matchedBottles[]` is the union, deduplicated by bottle ID, of bottles matching `brand` (and `bottleId`, intersected when both are given) and bottles whose `brandName` matches `q`, each subject to `matchesBottle(C, B)` and the `makeableOnly` stock rule.
   - Filters (AND across dimensions; OR within repeatable dimensions):
     - `makeableOnly` (default `true`): when `true`, apply `cocktailIsMakeableSql(cocktails.id)`.
     - `brand` (trimmed `<= 120` chars, empty → `null`) and/or `bottleId`: apply `cocktailMatchesBottleFilterSql(cocktails.id, { brand, bottleId, makeableOnly })` (`STR-019` `REV-002 [D3]`).
     - `q`: apply `cocktailMatchesFreeTextSql(cocktails, q, makeableOnly)` (`STR-019`).
     - `ingredientId[]`: `EXISTS (SELECT 1 FROM recipe_items ri WHERE ri.cocktail_id = cocktails.id AND ri.ingredient_id = ANY($ingredientIds))`.
     - `baseSpirit[]`: `cocktails.base_spirit = ANY($baseSpirits)`.
     - `flavorProfile[]`: `cocktails.flavor_profiles && $flavorProfiles::text[]` (array overlap accelerated by GIN).
     - `tag[]`: `cocktails.tags && $tags::text[]` (array overlap accelerated by GIN).
   - Sorting (`sort` allowlist: `"name" | "-name" | "rating" | "-rating" | "createdAt" | "-createdAt" | "updatedAt" | "-updatedAt"`, default `"name"`):
     - Non-rating sorts execute `ORDER BY <col> <dir>, cocktails.id ASC LIMIT $limit OFFSET $offset` directly in PostgreSQL, then batch-hydrate `aggregateRating` via `CTR-005` `getAggregateRatings(pageCocktailIds)`.
     - Rating sorts (`"rating"` / `"-rating"`): respect `CMP-002` / `CMP-003` component isolation (zero direct queries to `reviews` table) by loading matching `(id, name)` rows (`< 500` household Cocktails, `NFR-004`), batch-hydrating `getAggregateRatings(allMatchingIds)`, sorting with unrated (`averageRating === null`) strictly **`NULLS LAST`**, primary `averageRating ASC|DESC`, secondary tie-break `reviewCount DESC, name ASC, id ASC`, slicing `[offset, offset + limit]`, and hydrating full card fields for the page.
   - **Fail-closed `aggregateRating` (`CMP-002` Failure Modes, `CTR-003`):** Always populate `aggregateRating` as strictly non-null `{ averageRating: number | null, reviewCount: number }` (defaulting missing map keys to `{ averageRating: null, reviewCount: 0 }`). If `getAggregateRatings` rejects due to PostgreSQL error, propagate **`503 SERVICE_UNAVAILABLE` (`retryable: true`)**—NEVER emit `aggregateRating: null`.
   - Hydrate `photoCount`, `heroPhoto` (`null` when `NoPhotos`, else `{ id, altText, variants: { thumb, detail, display } }` with relative `/api/v1/media/cocktails/{photoId}/{variant}` URLs and persisted `width`, `height`, `byteSize`, `mimeType: "image/webp"`), `isMakeable`, `missingRequiredItems`, and `matchedBottles[]` (via `STR-019` `computeMatchedBottles`).
   - Return `200 OK` via `buildPaginatedResponse(items, total, { limit, offset })`.

4. **`GET /api/v1/cocktails/{cocktailId}` (`getCocktailDetail`):**
   - Exact service signature: `getCocktailDetail(cocktailId: string, opts: { includeTotalReviewCount?: boolean }, txOrDb: DbExecutor = db): Promise<CocktailDetail | null>`. It returns `null` when the Cocktail is missing (`STR-023` SSR redirects on `null`); the HTTP route maps `null` to `404 NOT_FOUND`. Every nested read (`cocktails`, `recipe_items`, `canonical_ingredients`, `stocked_bottles`, `cocktail_photos`, `getAggregateRatings`, and `getCocktailTotalReviewCount`) MUST execute on `txOrDb` so `STR-021` can build the `201 Created` response body inside `withIdempotencyKey`'s transaction before commit.
   - The route validates `cocktailId` UUID (`400 BAD_REQUEST`) before calling it.
   - Load ordered `recipe_items` (`display_order ASC, id ASC`) joined with `canonical_ingredients` and all child `stocked_bottles` for referenced `ingredient_id`s:
     - Compute `ingredient.stockMode`, `ingredient.inStock` (`effectiveInStock`), `isSatisfied`, `isMakeable`, and `missingRequiredItems`.
     - When `pinnedBottleId !== null`: serialize `pinnedBottle: { id, brandName, inStock, note }` and **`availableBottles: []`**.
     - When `pinnedBottleId === null`: serialize `pinnedBottle: null` and `availableBottles` containing all currently `In Stock` Stocked Bottles under `ingredient.id` ordered by `brandName ASC, id ASC` (`{ id, brandName, inStock, note }`).
   - Load ordered `cocktail_photos` (`display_order ASC, created_at ASC, id ASC`) mapping relative `/api/v1/media/cocktails/{photoId}/{variant}` URLs (`[]` when `NoPhotos`).
   - Hydrate strictly non-null `aggregateRating` via `CTR-005` `getAggregateRatings([cocktailId], txOrDb)` (fail-closed `503` on DB error).
   - **Co-Host / `admin`-only `totalReviewCount` (`CTR-003`, `REV-004 [D6]`, `NFR-001`):**
     - Define `const includeTotalReviewCount = auth.principalType === "COHOST_BROWSER" || (auth.principalType === "API_TOKEN" && auth.apiTokenScope === "admin");`.
     - The route passes it as `opts.includeTotalReviewCount`. When `true`, the service queries `await getCocktailTotalReviewCount(txOrDb, cocktailId)` (fail-closed `503` on DB error) and attaches `totalReviewCount` integer to the JSON object.
     - When `false` (`GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED`, `API_TOKEN (read | write)`), **omit** `totalReviewCount` completely so hidden-Review existence is never leaked.

   **Filter facets (`read-service.ts`, in-process only, no HTTP route):** `getCatalogFilterFacets(): Promise<{ baseSpirits: string[]; flavorProfiles: string[]; tags: string[] }>` returns the distinct non-null values across all Cocktails, each sorted `ASC` (`unnest` for the two array columns). Callers authenticate first.

5. **`GET /api/v1/ingredients`, `GET /api/v1/ingredients/{ingredientId}`, and `GET /api/v1/bottles`:**
   - **`GET /api/v1/ingredients`:** Filter by `q` (`canonical_ingredients.name` OR `EXISTS` child `stocked_bottles.brand_name`), normalized repeatable `category`, and optional `inStock` (`ingredientEffectiveInStockSql`). Sort by allowlist `["name", "-name", "category", "-updatedAt"]` (default `"name"`, tie-break `id ASC`). Return `{ id, name, category, stockMode, directInStock, inStock, bottleCount, inStockBottleCount, referencingCocktailCount, bottles, createdAt, updatedAt }`:
     - When `includeBottles === false` (default): **`bottles: null`** (never `[]`).
     - When `includeBottles === true`: **`bottles: StockedBottleSummary[]`** ordered by `brandName ASC, id ASC` (`[]` when `bottleCount === 0`), where each summary is `{ id, brandName, inStock, note, pinnedCocktailCount, createdAt, updatedAt }`.
   - **`GET /api/v1/ingredients/{ingredientId}`:** Validate UUID (`400`), `404` if missing, always populate `bottles: StockedBottleSummary[]` (`[]` when `bottleCount === 0`).
   - **`GET /api/v1/bottles`:** Filter by `q` (`brand_name` OR `note`), optional `ingredientId` (malformed → `422`; nonexistent → `200` empty), and optional `inStock`. Sort by allowlist `["brandName", "-brandName", "-updatedAt"]` (default `"brandName"`, tie-break `id ASC`). Return `{ id, ingredientId, ingredientName, ingredientCategory, brandName, inStock, note, pinnedCocktailCount, createdAt, updatedAt }`.

6. **OpenAPI 3.1 Registration (`src/lib/openapi/registry.ts` + `manifest.ts`):**
   - Register Zod request query/path schemas, `200 OK` response schemas (documenting nullable `bottles` on `/ingredients` and optional `totalReviewCount` on `/cocktails/{cocktailId}`), and error envelopes (`400`, `401`, `403`, `404`, `422`, `429`, `503`) for all five `CTR-003` routes.

## Acceptance Criteria

- [ ] `GET /api/v1/cocktails` defaults to `makeableOnly=true`, normalizes `baseSpirit`/`flavorProfile`/`tag` via `trim().toLowerCase()`, enforces `REV-002 [D3]` brand-search and `matchedBottles[]` semantics, places unrated Cocktails `NULLS LAST` on `rating`/`-rating` sorts, and rejects invalid `limit`/`offset`/`sort`/`makeableOnly` with `422 VALIDATION_ERROR`.
- [ ] `GET /api/v1/cocktails/{cocktailId}` returns `availableBottles: []` when `pinnedBottle !== null`, returns all `In Stock` bottles ordered by `brandName ASC` when `pinnedBottle === null`, emits only relative `/api/v1/media/cocktails/{photoId}/{variant}` paths, and returns strictly non-null `aggregateRating` (failing closed `503` on DB error).
- [ ] `GET /api/v1/cocktails/{cocktailId}` includes `totalReviewCount` (`visible + hidden`) strictly for `COHOST_BROWSER` and `API_TOKEN (admin)`, and omits the key completely for `GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED`, and `API_TOKEN (read | write)`.
- [ ] `GET /api/v1/ingredients` serializes `bottles: null` when `includeBottles=false` (even when `bottleCount > 0`) and `bottles: StockedBottleSummary[]` ordered `brandName ASC, id ASC` when `includeBottles=true`; `GET /api/v1/ingredients/{ingredientId}` always serializes `bottles` as an array.
- [ ] `GET /api/v1/bottles` filters by `q` (`brandName` or `note`), `ingredientId`, and `inStock`, returning `200 OK` empty list for valid nonexistent `ingredientId` and `422 VALIDATION_ERROR` for malformed UUIDs.
- [ ] All five routes enforce `CTR-002` auth (`read`+ `API_TOKEN`, `COHOST_BROWSER`, `GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED`), reject active sole `DISPLAY_SESSION` with `403 FORBIDDEN_SCOPE` (after `401 DISPLAY_SESSION_*`), emit `X-RateLimit-*` on `2xx` `API_TOKEN` responses, and appear in `GET /api/v1/openapi.json`.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Unauthenticated caller requests `GET /api/v1/cocktails/{nonexistentId}` | Auth runs first → `401 AUTH_REQUIRED` (never `404` existence leak). |
| Active sole `hb_display` calls `GET /api/v1/cocktails` | Auth-before-scope → `403 FORBIDDEN_SCOPE` (cookie preserved); revoked/expired `hb_display` → `401 DISPLAY_SESSION_REVOKED \| DISPLAY_SESSION_EXPIRED` (cookie cleared). |
| Caller passes `?limit=101`, `?limit=0`, `?offset=-1`, `?makeableOnly=yes`, or `?sort=unknown` | `422 VALIDATION_ERROR` with `details.fields` (never silently clamped). |
| Caller passes `?baseSpirit=Gin&baseSpirit=%20&baseSpirit=BOURBON` | Normalizes cleanly to `["gin", "bourbon"]` and returns `200 OK`. |
| Caller passes malformed UUID in `/api/v1/cocktails/not-a-uuid` vs. `?bottleId=not-a-uuid` | Path parameter → `400 BAD_REQUEST`; query parameter → `422 VALIDATION_ERROR`. |
| Caller passes valid nonexistent `?bottleId=<uuid>` or `?ingredientId=<uuid>` | `200 OK` with `{ items: [], pagination: { limit, offset, total: 0, hasMore: false } }`. |
| `CTR-005` `getAggregateRatings` throws a PostgreSQL timeout/connection error | Fail closed with `503 SERVICE_UNAVAILABLE` (`retryable: true`); never emit `aggregateRating: null`. |
| Cocktail has `0` photos and `0` visible Reviews | Returns `heroPhoto: null`, `photoCount: 0`, `photos: []`, `aggregateRating: { averageRating: null, reviewCount: 0 }`. |
| Search query `?q=a%00b` contains U+0000 NUL byte *(routed from `STR-003` review `DI-N1`)* | Reject NUL bytes (`\0`) in `q` with `422 VALIDATION_ERROR` (either in `parseSearchQuery` or query validation) before binding to PostgreSQL `text` so it never triggers a `500`. |
| NUL bytes / over-length `brand`/`q` or malformed `bottleId` before SQL builders *(routed from `STR-019` review `SEC-N1`, `COR-N1`)* | Reject NUL bytes (`\0`) and enforce `200`/`120` char bounds on `q`/`brand` plus UUID validation on `bottleId` with `422 VALIDATION_ERROR` before calling `makeable.ts` SQL builders; never log raw Drizzle errors containing query parameters. |

## Verification

- Story prerequisites: `STR-003`, `STR-009`, `STR-019`, `STR-026` (the default `CTR-005` adapter imports `src/modules/reviews/projections.ts`).
- Verified by `VER-004` (`home-bar-app:tests/catalog/read-routes.integration.test.ts`, Cases `T12`–`T15`) executed via `npm run test:integration -- tests/catalog/read-routes.integration.test.ts` in `home-bar-app`.
