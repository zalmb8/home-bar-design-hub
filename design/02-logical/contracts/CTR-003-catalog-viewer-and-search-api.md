---
id: CTR-003
type: ctr
title: "Catalog Viewer and Search API"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [SYS-001]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-002, ADR-003, ADR-004]
  informed_by: [RFC-001]
---

# CTR-003: Catalog Viewer and Search API

## Overview

Read-only HTTP JSON API exposed by **Catalog and Inventory** (`CMP-002`) under `/api/v1/` (`ADR-004`) serving the mobile-first **Catalog Viewer** (`FLW-002`), **Household Co-Host** inventory/curation views (`FLW-001`), programmatic **API Clients** (`ACT-003`, `FLW-005`), and internal read/export projections consumed in-process by **Access, Identity, and Pairing** (`CMP-001`), **Reviews and Moderation** (`CMP-003`), **Promotion Mode Engine** (`CMP-004`), and **Gated Media and Portable Export** (`CMP-005`).

This contract explicitly resolves **`REV-002 [D3]`** (deterministic brand-name search matching across **Makeable** vs. **"Show All Cocktails"** views) and applies **`REV-004 [D4]`** pagination, filtering, sorting, `camelCase` JSON, and OpenAPI 3.1 conventions (`ADR-004`).

## Interface Definition

- **Protocol:** HTTPS / REST JSON (`/api/v1/`, `Content-Type: application/json; charset=utf-8`, `camelCase` keys and query parameters, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, `Cache-Control: no-store`, `Vary: Authorization, Cookie`).
- **Operations:**
  - `GET /api/v1/cocktails` — List, search, and filter Cocktails (defaults to currently **Makeable** Cocktails).
  - `GET /api/v1/cocktails/{cocktailId}` — Fetch full Cocktail detail including Recipe Items, currently available `In Stock` Stocked Bottles and notes, ordered Photo Gallery derivative URLs/dimensions, `isMakeable`, `missingRequiredItems`, and **Aggregate Rating** (sourced from `CMP-003` / `CTR-005`).
  - `GET /api/v1/ingredients` — List and search Canonical Ingredients with derived stock state and bottle counts.
  - `GET /api/v1/ingredients/{ingredientId}` — Fetch a single Canonical Ingredient with all child Stocked Bottles and referencing Cocktail count.
  - `GET /api/v1/bottles` — List and filter Stocked Bottles across On-Hand Inventory.
- **Auth (`NFR-001`, `ADR-002`, `ADR-004`):**
  - **Allowed:** Active 24-hour **Guest Pass** (`hb_guest_pass` matching current `Access Epoch`), authenticated **Household Co-Host** browser session (`hb_identity` verified against `COHOST_ALLOWLIST` on every request), or valid **API Token** (`Authorization: Bearer hb_tok_...` with `read`, `write`, or `admin` scope; `last_used_at` write-throttled to `<= 1` write per `5 minutes` per `ADR-004`).
  - **Rejected:** Unauthenticated callers and non-allowlisted Google users without an active Guest Pass receive `401 AUTH_REQUIRED` (or specific `401` expiry/revocation code). Active **Promotion Display Sessions** (`hb_display`) receive `403 FORBIDDEN_SCOPE` (evaluated *after* display session validity/revocation checks so revoked/expired displays still receive `401 DISPLAY_SESSION_*` per `REV-002 [D5]` / `ADR-004`).
- **Rate Limits (`ADR-004`):** Authenticated API Token reads are bounded at `120 req/min` (burst `30`) per `apiTokenId`, returning `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset` headers on `2xx` and `Retry-After` on `429`.

### In-Process Read & Export Projections (Consumed by `CMP-001`, `CMP-003`, `CMP-004`, `CMP-005`)

Inside the single-origin `home-bar-app` monolith (`ADR-001`), sibling components read Catalog and Inventory data through typed in-process TypeScript service projections exposed under `CTR-003` rather than querying `CMP-002`'s tables directly or making HTTP loopback calls:

| Function Signature | Consumer(s) | Purpose & Deterministic Semantics |
| :--- | :--- | :--- |
| `cocktailExists(cocktailId: string): Promise<boolean>` | `CMP-001` | Verifies whether a Rolling QR deep-link target `cocktailId` still exists during `GET /enter/qr` redemption (`FLW-002`, `CTR-002`). |
| `getCocktailSummary(cocktailId: string): Promise<CocktailSummary \| null>` | `CMP-003` | Validates Cocktail existence on Review writes and hydrates `cocktailName` on moderation views (`CTR-005`); returns `{ id: string, name: string } \| null`. |
| `listMakeableCocktailsWithHeroAndKeyIngredients(opts?: { includeCocktailIds?: string[] }): Promise<PromotionCandidateCocktail[]>` | `CMP-004` | Unpaginated (`< 500` household Cocktails, `NFR-004`) live query for `CTR-006` Promotion Deck and Preview assembly (`NFR-003`). Returns every currently Makeable Cocktail with a Hero Photo (plus any requested `includeCocktailIds` so `CMP-004` can surface pinned-but-ineligible `NOT_MAKEABLE` / `NO_HERO_PHOTO` reasons), with `{ cocktailId, name, description, tags, isMakeable, heroPhoto: { photoId, displayUrl, thumbUrl, width, height } \| null, keyIngredients: string[] }`. **`keyIngredients[]` derivation:** Required `RecipeItem`s only (`isRequired === true`), ordered by `RecipeItem.displayOrder ASC`, displaying `StockedBottle.brandName` when `pinnedBottleId !== null` else `CanonicalIngredient.name`, deduplicated while preserving first occurrence, and capped at the top `6` entries (`CMP-004`, `CTR-006`, `DOM-006`). |
| `getMediaEligibility(photoId: string): Promise<CocktailPhotoMediaEligibility \| null>` | `CMP-005` | Evaluates Cocktail Photo existence and live eligibility for `CTR-007` gated media delivery (`GET /api/v1/media/cocktails/{photoId}/{variant}`), returning `{ photoId, cocktailId, isHero, isMakeable, variants: { thumb, detail, display } } \| null` (each variant carries its R2 key, `width`, `height`, `byteSize`, `mimeType`). |
| `getCatalogExportProjection(): Promise<CatalogExportProjection>` | `CMP-005` | Supplies allowlisted, schema-aligned collections for `CTR-007` `POST /api/v1/admin/export` `data.json`: `{ cocktails, recipeItems, cocktailPhotos, canonicalIngredients, stockedBottles }`, matching `DOM-003` and `DOM-004` attributes verbatim, ordered deterministically (`id ASC`, with `recipeItems` and `cocktailPhotos` ordered by `cocktailId ASC, displayOrder ASC, id ASC`), with zero secrets or emails (`NFR-004`). |

### Brand-Name Search Matching Semantics (`REV-002 [D3]` Resolution)

When searching `GET /api/v1/cocktails` via `brand`, `bottleId`, or a free-text `q` term that matches one or more **Stocked Bottles** `B` belonging to **Canonical Ingredient** `I` (`B.ingredientId === I.id`):

1. **Per-`RecipeItem` Structural Match Predicate (`matchesBottle(C, B)`):** Supporting Cocktails with multiple `RecipeItem`s referencing the same `CanonicalIngredient` (e.g., split base or garnish float per `DOM-003`), `B` matches Cocktail `C` **if and only if**:

   ```text
   matchesBottle(C, B) :=
     EXISTS r IN C.recipeItems:
       r.pinnedBottleId === B.id
       OR (r.ingredientId === B.ingredientId AND r.pinnedBottleId === null)
   ```

   - **Per-item cross-bottle exclusion:** Any `RecipeItem` `r` pinning a *different* bottle (`r.pinnedBottleId !== null && r.pinnedBottleId !== B.id`) does **not** satisfy `matchesBottle(C, B)`. If every `RecipeItem` on `C` referencing `B.ingredientId` pins a different bottle, `B` MUST **NOT** match `C`.
2. **Makeable View (`makeableOnly=true`, default):**
   - `C` MUST satisfy `isMakeable(C) === true`, **AND**
   - **At least one** query-matching Stocked Bottle `B` MUST satisfy `matchesBottle(C, B) === true` **AND** `B.inStock === true`.
   - Under `makeableOnly=true`, `matchedBottles[]` is filtered to those `In Stock` query-matching bottles (`matchesBottle(C, B) && B.inStock === true`). A substring query matching multiple Stocked Bottles under the same ingredient—e.g., `"Beefeater London Dry"` (`inStock: true`) and `"Beefeater 24"` (`inStock: false`) for `?brand=Beefeater`—**still matches** `C` via the `In Stock` bottle (never requiring *every* query-matching bottle to be `In Stock`).
   - Searching for a brand whose matching bottles are **all** `Out of Stock` in Makeable view returns **zero** matches for that brand—even if `C` is currently Makeable via a different `In Stock` bottle of the same Canonical Ingredient—so guests are never shown Cocktails falsely implying an unavailable bottle can be poured tonight.
3. **"Show All Cocktails" View (`makeableOnly=false`):**
   - Requires **at least one** query-matching Stocked Bottle `B` satisfying `matchesBottle(C, B)` **regardless** of whether `B.inStock` is `true`/`false` or `isMakeable(C)` is `true`/`false`.
   - Each returned item explicitly surfaces `isMakeable`, `missingRequiredItems`, and `matchedBottles[]` (containing all query-matching bottles satisfying `matchesBottle(C, B)` with each bottle's `inStock` boolean) so the Catalog Viewer and API Clients distinguish available vs. out-of-stock bottles unambiguously.
4. **Combined Free-Text `q` Semantics:** When `q` is supplied, Cocktail `C` matches if `q` (case-insensitive substring / `pg_trgm` match) hits `C.name`, `C.description`, `C.attribution`, `C.baseSpirit`, any element of `C.flavorProfiles` or `C.tags`, any referenced `CanonicalIngredient.name`, **OR** at least one `StockedBottle.brandName` satisfying Rules 1–3 above.

#### Deterministic Brand-Search Truth Table (`REV-002 [D3]`)

Assume `CanonicalIngredient` = `Vodka` has two Stocked Bottles: **`Grey Goose` (`inStock: true`)** and **`Tito's` (`inStock: false`)**; `CanonicalIngredient` = `Gin` has two Stocked Bottles sharing a substring: **`Beefeater London Dry` (`inStock: true`)** and **`Beefeater 24` (`inStock: false`)**; and all other required ingredients are `In Stock`.

| Cocktail | Relevant Recipe Item(s) | `isMakeable` | `brand=Grey Goose` (`makeableOnly=true`) | `brand=Grey Goose` (`makeableOnly=false`) | `brand=Tito's` (`makeableOnly=true`) | `brand=Tito's` (`makeableOnly=false`) |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| **Vodka Martini** | Generic `Vodka` (`pinnedBottleId: null`) | `true` | **Match** (`matchedBottles`: `[Grey Goose]`) | **Match** (`matchedBottles`: `[Grey Goose]`) | **No match** (`Tito's` is `Out of Stock`) | **Match** (`matchedBottles`: `[Tito's (inStock: false)]`) |
| **Goose Gimlet** | Pinned `Grey Goose` | `true` | **Match** (pinned + `In Stock`) | **Match** | **No match** (pins different bottle) | **No match** (pins different bottle) |
| **Tito's Mule** | Pinned `Tito's` | `false` | **No match** (pins different bottle) | **No match** (pins different bottle) | **No match** (un-Makeable & `Out of Stock`) | **Match** (`isMakeable: false`, `inStock: false`) |

*Multi-bottle substring example (`?brand=Beefeater` on **Negroni** with generic `Gin`):* Under `makeableOnly=true`, **Match** (`matchedBottles`: `[Beefeater London Dry (inStock: true)]` — `Beefeater 24` is filtered out rather than hiding Negroni). Under `makeableOnly=false`, **Match** (`matchedBottles`: `[Beefeater London Dry (inStock: true), Beefeater 24 (inStock: false)]`).

## Request / Event Schema

### `GET /api/v1/cocktails` Query Parameters

| Parameter | Type | Default | Constraints & Behavior |
| :--- | :--- | :--- | :--- |
| `makeableOnly` | Boolean | `true` | `true` = currently Makeable Cocktails only; `false` = "Show All Cocktails". Non-boolean values → `422 VALIDATION_ERROR`. |
| `q` | String | `null` | Optional trimmed search string (`<= 200` chars per `ADR-004`). Empty or whitespace-only values normalize to `null` (no search filter applied). |
| `brand` | String | `null` | Optional trimmed Stocked Bottle brand query (`<= 120` chars); applies strict `REV-002 [D3]` semantics. Empty or whitespace-only values normalize to `null`. |
| `bottleId` | UUIDv7 | `null` | Optional exact Stocked Bottle filter; applies strict `REV-002 [D3]` semantics. Malformed UUID → `422 VALIDATION_ERROR`; valid nonexistent UUID → `200 OK` with `items: []` (`pagination.total: 0`). |
| `ingredientId` | UUIDv7 (repeatable) | `[]` | Filter to Cocktails referencing any listed Canonical Ingredient (OR within `ingredientId`, AND with other parameters). Malformed UUID → `422 VALIDATION_ERROR`; valid nonexistent UUID(s) → `200 OK` with `items: []`. |
| `baseSpirit` | String (repeatable) | `[]` | Normalized server-side via `trim().toLowerCase()` (e.g., `?baseSpirit=Gin&baseSpirit=bourbon` normalizes to `["gin", "bourbon"]` rather than rejecting uppercase input; empty/whitespace elements ignored; OR within parameter, AND across dimensions). |
| `flavorProfile` | String (repeatable) | `[]` | Normalized server-side via `trim().toLowerCase()` (empty/whitespace elements ignored; OR within parameter, AND across dimensions). |
| `tag` | String (repeatable) | `[]` | Normalized server-side via `trim().toLowerCase()` (empty/whitespace elements ignored; OR within parameter, AND across dimensions). |
| `sort` | Enum | `name` | Allowlist: `name`, `-name`, `rating`, `-rating`, `createdAt`, `-createdAt`, `updatedAt`, `-updatedAt`. Unknown keys → `422 VALIDATION_ERROR`. Rating sorts place unrated (`null`) Cocktails last (`NULLS LAST`) with tie-break `reviewCount DESC, name ASC`. |
| `limit` | Integer | `50` | Range `1–100`; values outside range or non-integers → `422 VALIDATION_ERROR` (never clamped, `ADR-004`). |
| `offset` | Integer | `0` | Minimum `0`; negative or non-integers → `422 VALIDATION_ERROR`. |

### `GET /api/v1/ingredients` and `GET /api/v1/bottles` Query Parameters

- **`GET /api/v1/ingredients`:** `q` (`<= 200` chars, empty/whitespace-only normalizes to `null`; matches ingredient `name` or child bottle `brandName`), `category` (repeatable enum from `DOM-004`, normalized via `trim().toLowerCase()`), `inStock` (optional boolean matching `effectiveInStock`), `includeBottles` (boolean, default `false`), `sort` (`name`, `-name`, `category`, `-updatedAt`; default `name`), `limit` (`1–100`, default `50`), `offset` (`>= 0`, default `0`).
- **`GET /api/v1/bottles`:** `q` (`<= 200` chars, empty/whitespace-only normalizes to `null`; matches `brandName` or `note`), `ingredientId` (optional UUIDv7; malformed → `422 VALIDATION_ERROR`, valid nonexistent UUID → `200 OK` with `items: []`), `inStock` (optional boolean), `sort` (`brandName`, `-brandName`, `-updatedAt`; default `brandName`), `limit` (`1–100`, default `50`), `offset` (`>= 0`, default `0`).

## Response / Ack Schema

### `GET /api/v1/cocktails` (`200 OK`)

```json
{
  "items": [
    {
      "id": "01941f2a-7b3c-7d10-8e2f-1a2b3c4d5e6f",
      "name": "Negroni",
      "description": "Equal parts gin, sweet vermouth, and bitter aperitivo stirred over ice.",
      "baseSpirit": "gin",
      "flavorProfiles": ["bitter", "herbal"],
      "tags": ["classic", "stirred"],
      "isMakeable": true,
      "missingRequiredItems": [],
      "photoCount": 2,
      "heroPhoto": {
        "id": "01941f2b-1234-7a00-9abc-001122334455",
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
        }
      },
      "aggregateRating": {
        "averageRating": 4.6,
        "reviewCount": 8
      },
      "matchedBottles": [],
      "createdAt": "2026-12-10T18:30:00Z",
      "updatedAt": "2026-12-16T21:15:00Z"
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

- **`matchedBottles[]` Item Schema & Population Rules (`REV-002 [D3]`):**
  - Each element of `matchedBottles[]` conforms to:

    ```json
    {
      "id": "01941e10-0001-7000-8000-000000000001",
      "ingredientId": "01941e00-0001-7000-8000-000000000001",
      "brandName": "Beefeater London Dry",
      "inStock": true,
      "note": "classic juniper-forward",
      "isPinned": false
    }
    ```

    where `id` (`UUIDv7`), `ingredientId` (`UUIDv7`), `brandName` (`string`), `inStock` (`boolean`), `note` (`string | null`), and `isPinned` (`boolean`: `true` iff `EXISTS r IN C.recipeItems: r.pinnedBottleId === B.id`).
  - **When populated:** Populated whenever `brand`, `bottleId`, or a brand-matching `q` query matches at least one Stocked Bottle on `C`—on **both** `makeableOnly=true` (filtered to `B.inStock === true` matches) and `makeableOnly=false` (all matching bottles regardless of `B.inStock`), ordered deterministically by `inStock DESC, brandName ASC, id ASC`. Always serialized as `[]` when no `brand`, `bottleId`, or brand-matching `q` bottle match applies.

### `GET /api/v1/cocktails/{cocktailId}` (`200 OK`)

```json
{
  "id": "01941f2a-7b3c-7d10-8e2f-1a2b3c4d5e6f",
  "name": "Negroni",
  "description": "Equal parts gin, sweet vermouth, and bitter aperitivo stirred over ice.",
  "preparationSteps": [
    "Combine all liquid ingredients in a mixing glass filled with ice.",
    "Stir 25-30 seconds until well chilled and diluted.",
    "Strain over a large cube in a rocks glass and express an orange peel."
  ],
  "preparationNotes": "Serve in a chilled double old fashioned glass.",
  "attribution": "Classic",
  "baseSpirit": "gin",
  "flavorProfiles": ["bitter", "herbal"],
  "tags": ["classic", "stirred"],
  "isMakeable": true,
  "missingRequiredItems": [],
  "recipeItems": [
    {
      "id": "01941f2a-9001-7000-8000-000000000001",
      "displayOrder": 0,
      "quantity": 1,
      "unit": "oz",
      "preparationNote": null,
      "isRequired": true,
      "isSatisfied": true,
      "ingredient": {
        "id": "01941e00-0001-7000-8000-000000000001",
        "name": "Gin",
        "category": "spirit",
        "stockMode": "bottle_derived",
        "inStock": true
      },
      "pinnedBottle": null,
      "availableBottles": [
        {
          "id": "01941e10-0001-7000-8000-000000000001",
          "brandName": "Monkey 47",
          "inStock": true,
          "note": "botanical, floral"
        },
        {
          "id": "01941e10-0002-7000-8000-000000000002",
          "brandName": "Beefeater London Dry",
          "inStock": true,
          "note": "classic juniper-forward"
        }
      ]
    }
  ],
  "photos": [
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
  ],
  "aggregateRating": {
    "averageRating": 4.6,
    "reviewCount": 8
  },
  "createdAt": "2026-12-10T18:30:00Z",
  "updatedAt": "2026-12-16T21:15:00Z"
}
```

- When a `RecipeItem` has `pinnedBottle != null`, `pinnedBottle` carries `{ id, brandName, inStock, note }` and `availableBottles` is `[]` (only that pinned bottle applies). When `pinnedBottle === null`, `availableBottles` lists all currently `In Stock` Stocked Bottles under `ingredient.id` ordered by `brandName ASC` (with optional preference/allergen `note` per `FLW-002`).
- `aggregateRating` is a **strictly non-null** object `{ "averageRating": number | null, "reviewCount": integer }` sourced from `CTR-005` over `visible` Reviews only (when a Cocktail has `0` visible Reviews, it serializes as `{ "averageRating": null, "reviewCount": 0 }` and the UI displays `"Be the first to rate!"` per `glossary.md`). If PostgreSQL fails while fetching `aggregateRating`, the server fails closed with `503 SERVICE_UNAVAILABLE` rather than emitting `aggregateRating: null`.
- **Co-Host / `admin` `totalReviewCount` Field (`REV-004 [D6]`):** On `GET /api/v1/cocktails/{cocktailId}` only, when the caller is `COHOST_BROWSER` or `API_TOKEN (admin)`, the response additionally includes `"totalReviewCount": <integer>` (counting both `visible` and `hidden` Reviews via `CTR-005` `getCocktailTotalReviewCount`) so the Co-Host deletion dialog and `admin` API Clients can pass `?expectedReviewCount=<n>` to `CTR-004` `DELETE /api/v1/cocktails/{cocktailId}`. This field is **omitted** for Bar Guests (`GUEST_PASS`) and `read`/`write` API Tokens so hidden-Review existence is never leaked (`NFR-001`).
- When a Cocktail has `0` photos, `heroPhoto` is `null`, `photoCount` is `0`, and `photos` is `[]`.
- Each `missingRequiredItems` entry has `{ "recipeItemId", "ingredientId", "ingredientName", "pinnedBottleId", "pinnedBottleName", "reason": "ingredient_out_of_stock" | "pinned_bottle_out_of_stock" }`.

### `GET /api/v1/ingredients`, `GET /api/v1/ingredients/{ingredientId}`, and `GET /api/v1/bottles` (`200 OK`)

- **Ingredient list item (`GET /api/v1/ingredients`, wrapped in `{ items, pagination }`):**
  `{ id, name, category, stockMode, directInStock, inStock, bottleCount, inStockBottleCount, referencingCocktailCount, bottles: StockedBottleSummary[] | null, createdAt, updatedAt }`, where each `StockedBottleSummary` is `{ id, brandName, inStock, note, pinnedCocktailCount, createdAt, updatedAt }`.
  - When `includeBottles=false` (default), **`bottles` is `null`** (never `[]`, avoiding conflict with `bottleCount > 0`).
  - When `includeBottles=true`, **`bottles` is an array** of child bottles ordered by `brandName ASC, id ASC` (`[]` when `bottleCount === 0`).
- **Single ingredient resource (`GET /api/v1/ingredients/{ingredientId}`):** Same fields as above with `bottles` always populated as an array `StockedBottleSummary[]` (`[]` when `bottleCount === 0`).
- **Bottle list item (`GET /api/v1/bottles`, wrapped in `{ items, pagination }`):** `{ id, ingredientId, ingredientName, ingredientCategory, brandName, inStock, note, pinnedCocktailCount, createdAt, updatedAt }`.

## Error & Failure Contract

All non-2xx responses use the standard `ADR-004` JSON error envelope `{ "error": { "code", "message", "retryable", "requestId", "details" } }` and `Cache-Control: no-store`.

| Code / Condition | Meaning | Retryable |
| :--- | :--- | :---: |
| `400 BAD_REQUEST` | Malformed UUID path parameter or unparseable query string syntax. | `false` |
| `401 AUTH_REQUIRED` | No valid Guest Pass, Co-Host session, or API Token presented (including non-allowlisted Google user without an active Guest Pass). | `false` |
| `401 GUEST_PASS_EXPIRED` / `GUEST_PASS_REVOKED` | Guest Pass exceeded 24h TTL or invalidated by a House Code rotation (`Access Epoch` mismatch). | `false` |
| `401 COHOST_SESSION_EXPIRED` | Co-Host session exceeded bounded lifetime or invalidated by deployment sign-out-all (`ADR-002`). | `false` |
| `401 DISPLAY_SESSION_REVOKED` / `DISPLAY_SESSION_EXPIRED` / `DISPLAY_SESSION_INVALID` | Revoked or idle-expired Promotion Display Session (evaluated before scope check per `REV-002 [D5]`). | `false` |
| `401 API_TOKEN_INVALID` / `API_TOKEN_EXPIRED` / `API_TOKEN_REVOKED` | Missing, malformed, expired, or revoked `Authorization: Bearer` API Token (`NFR-001`). | `false` |
| `403 FORBIDDEN_SCOPE` | Active, valid Promotion Display Session attempted to read a Catalog Viewer endpoint (`REV-002 [D5]`; display client must **not** wipe cached slides). | `false` |
| `404 NOT_FOUND` | Requested `cocktailId` or `ingredientId` does not exist (never returned in place of `401` on unauthenticated calls). | `false` |
| `422 VALIDATION_ERROR` | Invalid query parameter (`limit` outside `1–100`, negative `offset`, `q` > `200` chars, unknown `sort` key, invalid boolean). `details.fields` lists offending parameters. | `false` |
| `429 RATE_LIMITED` | Per-token read quota (`120 req/min`, burst `30`) or invalid-token IP lockout exceeded; includes `Retry-After` header. | `true` |
| `500 INTERNAL_ERROR` / `503 SERVICE_UNAVAILABLE` / `504 GATEWAY_TIMEOUT` | Unexpected server failure or transient PostgreSQL unavailability/timeout. | `true` |

## Compatibility & Versioning

- **Major Versioning (`ADR-004`):** Served under `/api/v1/`. Adding optional query parameters, new optional sort keys, or additive JSON response fields is backward-compatible within `v1` (clients MUST ignore unknown fields). Removing fields, changing types, or altering `REV-002 [D3]` brand-search matching semantics requires `/api/v2/`.
- **OpenAPI 3.1 Publication (`REV-004 [D4]`):** Every route, query schema, response schema, and error code in `CTR-003` is generated from shared Zod schemas and published in the gated `GET /api/v1/openapi.json` document (`ADR-001`, `ADR-004`).
- **Media Delivery Coordination (`ADR-003`):** `CTR-003` emits only Home Bar's relative gated media paths (`/api/v1/media/cocktails/{photoId}/{variant}`) and never exposes private Cloudflare R2 URLs or raw Google avatar URLs (`NFR-001`).
