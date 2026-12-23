---
id: STR-019
type: str
title: "Implement Live Makeable Computation, Brand-Name Search Semantics, and CTR-003 In-Process Projections"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-004]
  implements: [CMP-002, CTR-003, DOM-003, DOM-004]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-003, ADR-004]
  verified_by: [VER-004]
  informed_by: [RFC-001]
---

# STR-019: Implement Live Makeable Computation, Brand-Name Search Semantics, and CTR-003 In-Process Projections

## Goal

Implement the authoritative on-read Makeable computation and deterministic `REV-002 [D3]` brand-name search engine (`src/modules/catalog/makeable.ts`), together with all five typed in-process `CTR-003` read and export projections (`src/modules/catalog/projections.ts`) consumed by `CMP-001`, `CMP-003`, `CMP-004`, and `CMP-005` inside `home-bar-app`.

## Scope

**In Scope:**

- Pure domain evaluators and reusable PostgreSQL/Drizzle SQL predicate builders in `home-bar-app:src/modules/catalog/makeable.ts` for:
  - Live on-read `effectiveInStock(I)`, `stockMode(I)`, `itemSatisfied(r)`, `isMakeable(C)`, and `missingRequiredItems(C)` (`DOM-004` Invariant 5 & 6 — zero denormalized stock flags).
  - Deterministic `REV-002 [D3]` per-`RecipeItem` `matchesBottle(C, B)` cross-bottle exclusion predicate, existential `In Stock` bottle quantifier under `makeableOnly=true`, stock-independent matching under `makeableOnly=false`, combined free-text `q` SQL predicate (using `pg_trgm`-indexed `ILIKE` with proper wildcard escaping), and deterministic `matchedBottles[]` projection.
- All five `CTR-003` in-process TypeScript service projections in `home-bar-app:src/modules/catalog/projections.ts`:
  - `cocktailExists(cocktailId, txOrDb?)` (`CMP-001` `/enter/qr`)
  - `getCocktailSummary(cocktailId, txOrDb?)` (`CMP-003` Reviews & Moderation)
  - `listMakeableCocktailsWithHeroAndKeyIngredients(opts?, txOrDb?)` (`CMP-004` Promotion Deck/Preview & `CMP-005` Display avatar eligibility) with the reconciled `REV-009 [G2]` `keyIngredients[]` derivation rule (pinned `StockedBottle.brandName` else `CanonicalIngredient.name`, capped at top `6`)
  - `getMediaEligibility(photoId, txOrDb?)` (`CMP-005` gated `/api/v1/media/cocktails/*`)
  - `getCatalogExportProjection(txOrDb?)` (`CMP-005` orphan sweeper & `POST /api/v1/admin/export` `data.json`)

**Out of Scope:**

- Drizzle schema definitions and migrations (owned by `STR-018`).
- External HTTP `/api/v1/*` Route Handlers, pagination/filter HTTP parsing, and `CTR-005` `aggregateRating` hydration (owned by `STR-020`).
- Catalog and inventory mutation transactions (owned by `STR-021`, `STR-022`).

## Target Files / Modules

- `home-bar-app:src/modules/catalog/makeable.ts` — Pure evaluators (`computeEffectiveInStock`, `computeItemSatisfied`, `computeCocktailMakeableState`, `matchesBottle`, `computeMatchedBottles`, `escapeLikePattern`) and Drizzle SQL builders (`ingredientEffectiveInStockSql`, `cocktailIsMakeableSql`, `cocktailMatchesBottleFilterSql`, `cocktailMatchesFreeTextSql`).
- `home-bar-app:src/modules/catalog/projections.ts` — Exports `cocktailExists`, `getCocktailSummary`, `getCocktailSummaries`, `listMakeableCocktailsWithHeroAndKeyIngredients`, `getMediaEligibility`, `getCatalogExportProjection`, and all associated TypeScript interfaces.

## Implementation Details

1. **Authoritative Live On-Read Makeable Engine (`src/modules/catalog/makeable.ts`, `DOM-004` Invariants 5–6):**
   - Pure TypeScript evaluators (used both for detail hydration and unit verification):
     - `computeEffectiveInStock(directInStock: boolean, bottles: ReadonlyArray<{ inStock: boolean }>): { stockMode: "direct" | "bottle_derived"; effectiveInStock: boolean; bottleCount: number; inStockBottleCount: number }`:
       - When `bottles.length === 0`: `stockMode = "direct"`, `effectiveInStock = directInStock`.
       - When `bottles.length >= 1`: `stockMode = "bottle_derived"`, `effectiveInStock = bottles.some((b) => b.inStock)`.
     - `computeItemSatisfied(item: { isRequired: boolean; pinnedBottleId: string | null }, ingredientEffectiveInStock: boolean, pinnedBottleInStock: boolean | null): boolean`:
       - If `!item.isRequired`, return `true` (optional items NEVER disqualify Makeable).
       - If `item.pinnedBottleId !== null`, return `pinnedBottleInStock === true`.
       - Otherwise return `ingredientEffectiveInStock === true`.
     - `computeCocktailMakeableState(items)`:
       - `isMakeable = items.length >= 1 && items.every((i) => i.isSatisfied)`.
       - `missingRequiredItems`: for every item ordered by `displayOrder ASC, id ASC` where `item.isRequired && !item.isSatisfied`, emit:
         ```ts
         export interface MissingRequiredItem {
           recipeItemId: string;
           ingredientId: string;
           ingredientName: string;
           pinnedBottleId: string | null;
           pinnedBottleName: string | null;
           reason: "ingredient_out_of_stock" | "pinned_bottle_out_of_stock";
         }
         ```
         with `reason = item.pinnedBottleId !== null ? "pinned_bottle_out_of_stock" : "ingredient_out_of_stock"`.
   - Equivalent SQL predicate builders for PostgreSQL queries (so `GET /api/v1/cocktails` filtering, `COUNT(*)`, and pagination run authoritatively inside PostgreSQL with zero in-memory full-table scans):
     - `ingredientEffectiveInStockSql(ingredientIdExpr, directInStockExpr)`:
       ```sql
       (CASE
         WHEN EXISTS (SELECT 1 FROM stocked_bottles sb WHERE sb.ingredient_id = <ingredientIdExpr>)
         THEN EXISTS (SELECT 1 FROM stocked_bottles sb WHERE sb.ingredient_id = <ingredientIdExpr> AND sb.in_stock = true)
         ELSE <directInStockExpr>
       END)
       ```
     - `cocktailIsMakeableSql(cocktailIdExpr)`:
       ```sql
       (
         EXISTS (SELECT 1 FROM recipe_items ri0 WHERE ri0.cocktail_id = <cocktailIdExpr>)
         AND NOT EXISTS (
           SELECT 1
           FROM recipe_items ri
           INNER JOIN canonical_ingredients ci ON ci.id = ri.ingredient_id
           LEFT JOIN stocked_bottles pb ON pb.id = ri.pinned_bottle_id
           WHERE ri.cocktail_id = <cocktailIdExpr>
             AND ri.is_required = true
             AND NOT (
               CASE
                 WHEN ri.pinned_bottle_id IS NOT NULL THEN COALESCE(pb.in_stock, false)
                 ELSE <ingredientEffectiveInStockSql(ci.id, ci.direct_in_stock)>
               END
             )
         )
       )
       ```

2. **Deterministic `REV-002 [D3]` Brand-Name Search & `matchedBottles[]` Engine (`src/modules/catalog/makeable.ts`, `CTR-003`):**
   - `escapeLikePattern(raw: string): string`: escapes `\`, `%`, `_` for parameterized PostgreSQL `ILIKE ... ESCAPE '\'` queries so user punctuation (e.g., `"Tito's"`, `"100%"`, `"non_alcoholic"`) matches literally and safely.
   - **Per-`RecipeItem` Structural Predicate (`matchesBottle(C, B)`):**
     ```ts
     export function matchesBottle(
       recipeItems: ReadonlyArray<{ ingredientId: string; pinnedBottleId: string | null }>,
       bottle: { id: string; ingredientId: string },
     ): boolean {
       return recipeItems.some(
         (r) =>
           r.pinnedBottleId === bottle.id ||
           (r.ingredientId === bottle.ingredientId && r.pinnedBottleId === null),
       );
     }
     ```
     - Supports Cocktails with multiple `RecipeItem`s referencing the same `CanonicalIngredient` (e.g., split base or garnish float).
     - Enforces **per-item cross-bottle exclusion**: if every `RecipeItem` on `C` referencing `B.ingredientId` pins a *different* bottle (`r.pinnedBottleId !== null && r.pinnedBottleId !== B.id`), `matchesBottle(C, B)` is strictly `false`.
   - **SQL Builder `cocktailMatchesBottleFilterSql(cocktailIdExpr, { brand, bottleId, makeableOnly })`:**
     - Matches `stocked_bottles b` where:
       - If `bottleId` is set: `b.id = $bottleId`.
       - If `brand` is set: `b.brand_name ILIKE '%' || $escapedBrand || '%' ESCAPE '\'`.
       - If `makeableOnly === true`: **`AND b.in_stock = true`** (existential quantifier: at least one matching bottle is `In Stock` — never requiring *all* substring-matching bottles to be `In Stock`, so `"Beefeater London Dry" (inStock: true)` still matches `?brand=Beefeater` even when `"Beefeater 24"` is `Out of Stock`; if ALL matching bottles are `Out of Stock`, returns zero matches even if `C` is Makeable via another bottle).
       - Structural join inside `EXISTS`:
         ```sql
         EXISTS (
           SELECT 1 FROM recipe_items r
           WHERE r.cocktail_id = <cocktailIdExpr>
             AND (r.pinned_bottle_id = b.id OR (r.ingredient_id = b.ingredient_id AND r.pinned_bottle_id IS NULL))
         )
         ```
   - **Combined Free-Text `q` SQL Builder (`cocktailMatchesFreeTextSql(cocktailAlias, q, makeableOnly)`):**
     - `C` matches `q` iff `q` (`ILIKE '%' || escapedQ || '%' ESCAPE '\'`) hits ANY of:
       1. `c.name`, `c.description`, `c.attribution`, `c.base_spirit`
       2. `EXISTS (SELECT 1 FROM unnest(c.flavor_profiles) fp WHERE fp ILIKE ...)`
       3. `EXISTS (SELECT 1 FROM unnest(c.tags) t WHERE t ILIKE ...)`
       4. `EXISTS (SELECT 1 FROM recipe_items r JOIN canonical_ingredients ci ON ci.id = r.ingredient_id WHERE r.cocktail_id = c.id AND ci.name ILIKE ...)`
       5. `cocktailMatchesBottleFilterSql(c.id, { brand: q, makeableOnly })` *(applies the exact `REV-002 [D3]` stock rule when `q` hits a Stocked Bottle `brandName`!)*
   - **`matchedBottles[]` Projection (`computeMatchedBottles`):**
     ```ts
     export interface MatchedBottleItem {
       id: string;
       ingredientId: string;
       brandName: string;
       inStock: boolean;
       note: string | null;
       isPinned: boolean;
     }
     ```
     - Populated whenever `brand`, `bottleId`, or a brand-matching `q` query matches `>= 1` Stocked Bottle `B` on `C` satisfying `matchesBottle(C, B)` (and `B.inStock === true` when `makeableOnly === true`; all matching bottles regardless of `B.inStock` when `makeableOnly === false`).
     - When multiple bottle query parameters are supplied simultaneously (e.g., `brand` AND `bottleId`), `matchedBottles[]` includes only bottles satisfying the combined bottle predicates (intersection). `q` is not a bottle predicate: bottles whose `brandName` matches `q` are added to that set (union, deduplicated), and without `brand`/`bottleId` the set is the `q` brand-name matches alone. Every entry still satisfies `matchesBottle(C, B)` and the `makeableOnly` stock rule.
     - `isPinned = recipeItems.some((r) => r.pinnedBottleId === b.id)`.
     - Deduplicated by `b.id` and ordered deterministically by `inStock DESC, brandName ASC, id ASC`.
     - Always `[]` when no `brand`, `bottleId`, or brand-matching `q` bottle match applies.

3. **All Five `CTR-003` In-Process Projections (`src/modules/catalog/projections.ts`):**
   - Every function accepts an optional `txOrDb: DbExecutor = db` so callers (including `CMP-005`'s `REPEATABLE READ READ ONLY` export transaction in `STR-017`) can execute inside their transaction cleanly.
   - **1. `cocktailExists(cocktailId: string, txOrDb?: DbExecutor): Promise<boolean>`** (`CMP-001`):
     - Executes `SELECT 1 FROM cocktails WHERE id = $1 LIMIT 1` and returns `rows.length > 0`.
   - **2. `getCocktailSummary(cocktailId: string, txOrDb?: DbExecutor): Promise<{ id: string; name: string } | null>`** (`CMP-003`):
     - Executes `SELECT id, name FROM cocktails WHERE id = $1 LIMIT 1` and returns `{ id, name }` or `null`.
     - Batch companion `getCocktailSummaries(cocktailIds: string[], txOrDb?: DbExecutor): Promise<Map<string, { id: string; name: string }>>`: one `WHERE id = ANY($1::uuid[])` query over deduplicated IDs; empty input returns an empty `Map` without querying. `STR-028` uses it to hydrate moderation pages without an `N+1`.
   - **3. `listMakeableCocktailsWithHeroAndKeyIngredients(opts?: { includeCocktailIds?: string[] }, txOrDb?: DbExecutor): Promise<PromotionCandidateCocktail[]>`** (`CMP-004`, `CMP-005`):
     ```ts
     export interface PromotionCandidateHeroPhoto {
       photoId: string;
       displayUrl: string; // "/api/v1/media/cocktails/{photoId}/display"
       thumbUrl: string;   // "/api/v1/media/cocktails/{photoId}/thumb"
       width: number;      // displayWidth
       height: number;     // displayHeight
     }

     export interface PromotionCandidateCocktail {
       cocktailId: string;
       name: string;
       description: string | null;
       tags: string[];
       isMakeable: boolean;
       heroPhoto: PromotionCandidateHeroPhoto | null;
       keyIngredients: string[];
     }
     ```
     - Queries every Cocktail where `(cocktailIsMakeableSql(c.id) AND EXISTS (SELECT 1 FROM cocktail_photos p WHERE p.cocktail_id = c.id AND p.is_hero = true))` **OR** `c.id = ANY($includeCocktailIds)` (when non-empty), ordered deterministically by `c.name ASC, c.id ASC`.
     - Computes exact `isMakeable` and joins `cocktail_photos WHERE is_hero = true` (null when `NoPhotos` on an `includeCocktailIds` row so `CMP-004` can surface `NOT_MAKEABLE` / `NO_HERO_PHOTO` reasons).
     - **Exact `keyIngredients[]` derivation (`CTR-003`, `REV-009 [G2]`):**
       1. Filter Cocktail's `recipe_items` strictly to `isRequired === true`.
       2. Order by `displayOrder ASC, id ASC`.
       3. Project `pinnedBottle.brandName` when `pinnedBottleId !== null`, else `canonicalIngredient.name`.
       4. Deduplicate case-sensitively (trimmed string) while preserving first occurrence.
       5. Cap at the top `6` entries (`slice(0, 6)`).
   - **4. `getMediaEligibility(photoId: string, txOrDb?: DbExecutor): Promise<CocktailPhotoMediaEligibility | null>`** (`CMP-005` `STR-016`):
     ```ts
     export interface MediaVariantDescriptor {
       key: string;       // "cocktails/{cocktailId}/{photoId}/{variant}.webp"
       width: number;
       height: number;
       byteSize: number;
       mimeType: "image/webp";
     }

     export interface CocktailPhotoMediaEligibility {
       photoId: string;
       cocktailId: string;
       isHero: boolean;
       isMakeable: boolean;
       variants: {
         thumb: MediaVariantDescriptor;
         detail: MediaVariantDescriptor;
         display: MediaVariantDescriptor;
       };
     }
     ```
     - Single indexed query on `cocktail_photos` (`WHERE id = $1`) computing live `cocktailIsMakeableSql(cocktail_photos.cocktail_id)`. Returns `null` if `photoId` does not exist.
   - **5. `getCatalogExportProjection(txOrDb?: DbExecutor): Promise<CatalogExportProjection>`** (`CMP-005` `STR-015` & `STR-017`):
     - Queries all five tables with explicit allowlisted column projection (never raw spread) and deterministic ordering:
       - `canonicalIngredients`: ordered `id ASC` (`{ id, name, category, directInStock, createdAt, updatedAt }`).
       - `stockedBottles`: ordered `id ASC` (`{ id, ingredientId, brandName, inStock, note, createdAt, updatedAt }`).
       - `cocktails`: ordered `id ASC` (`{ id, name, description, preparationSteps, preparationNotes, attribution, baseSpirit, flavorProfiles, tags, createdAt, updatedAt }`).
       - `recipeItems`: ordered `cocktailId ASC, displayOrder ASC, id ASC` (`{ id, cocktailId, ingredientId, pinnedBottleId, quantity: row.quantity !== null ? Number(row.quantity) : null, unit, preparationNote, isRequired, displayOrder }`).
       - `cocktailPhotos`: ordered `cocktailId ASC, displayOrder ASC, id ASC` (`{ id, cocktailId, isHero, displayOrder, altText, mimeType: "image/webp", variants: { thumb, detail, display }, createdAt }` where each variant carries `{ key, width, height, byteSize }` matching `STR-017` and `STR-015`).
     - Formats all timestamps via `formatUtcIso` (`YYYY-MM-DDTHH:MM:SSZ`) and guarantees zero secrets or emails (`NFR-001`, `NFR-004`).

## Acceptance Criteria

- [ ] `effectiveInStock` derives strictly from `directInStock` when `bottleCount === 0` and from `EXISTS(inStock = true)` when `bottleCount >= 1`; optional `RecipeItem`s (`isRequired = false`) never block `isMakeable`.
- [ ] `matchesBottle(C, B)` and the PostgreSQL brand-search SQL builders satisfy 100% of the `CTR-003` Grey Goose / Tito's / Beefeater `REV-002 [D3]` truth table across both `makeableOnly=true` and `makeableOnly=false`.
- [ ] Multi-item Cocktails referencing the same `CanonicalIngredient` twice (one generic `pinnedBottleId: null` and one pinned to Bottle A, or two distinct pinned bottles) obey exact per-`RecipeItem` matching and cross-bottle exclusion.
- [ ] `matchedBottles[]` returns `[]` when no bottle filter/match applies, filters to `inStock: true` under `makeableOnly=true`, returns all matching bottles under `makeableOnly=false`, computes accurate `isPinned`, and sorts deterministically by `inStock DESC, brandName ASC, id ASC`.
- [ ] `listMakeableCocktailsWithHeroAndKeyIngredients` derives `keyIngredients[]` strictly from Required `RecipeItem`s ordered by `displayOrder ASC, id ASC`, using `StockedBottle.brandName` when `pinnedBottleId !== null` else `CanonicalIngredient.name`, deduplicated preserving first occurrence, and capped at `6` entries (`REV-009 [G2]`).
- [ ] `getMediaEligibility(photoId)` returns live `isMakeable`, `isHero`, `cocktailId`, and exact `cocktails/{cocktailId}/{photoId}/{variant}.webp` keys with dimensions/byte sizes, or `null` when absent.
- [ ] `getCatalogExportProjection(tx)` executes cleanly inside a caller-provided `REPEATABLE READ READ ONLY` `DbTransaction`, returning deterministically ordered, schema-aligned collections with numeric `quantity` (`number | null`) and zero secrets/emails.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Cocktail has two `RecipeItem`s for `Gin`: one pinned to `Empress 1908` (`inStock: true`) and one generic `Gin` (`pinnedBottleId: null`) | `?brand=Beefeater` matches via the generic `Gin` item (when Beefeater is `In Stock` under `makeableOnly=true`), while a Cocktail with ONLY pinned `Empress 1908` does NOT match `?brand=Beefeater` in either view. |
| `?brand=Beefeater` matches `Beefeater London Dry` (`inStock: true`) and `Beefeater 24` (`inStock: false`) on Negroni | Under `makeableOnly=true`: Negroni MATCHES with `matchedBottles: [Beefeater London Dry]`; under `makeableOnly=false`: Negroni MATCHES with `[Beefeater London Dry, Beefeater 24]`. |
| `?q=Tito's` on Vodka Martini (`Vodka` generic; `Grey Goose` in stock, `Tito's` out of stock) | Under `makeableOnly=true`: Vodka Martini does NOT match (no `q` text field matches `"Tito's"` and `Tito's` bottle is `Out of Stock`); under `makeableOnly=false`: MATCHES with `matchedBottles: [Tito's (inStock: false)]`. |
| `?q=100%` or `?brand=a_b\c` containing SQL `LIKE` wildcards | `escapeLikePattern` escapes `%`, `_`, `\` so wildcards never trigger match-all queries. |
| Cocktail has 8 Required `RecipeItem`s including two items using `"Vodka"` and one pinned to `"Empress 1908 Gin"` | `keyIngredients[]` uses `"Empress 1908 Gin"` for the pinned item, deduplicates `"Vodka"` preserving first position, and caps output at exact length `6`. |
| `listMakeableCocktailsWithHeroAndKeyIngredients({ includeCocktailIds: [unMakeableId, noPhotoId] })` | Returns both requested IDs alongside eligible Cocktails with accurate `isMakeable: false` and `heroPhoto: null` so `CMP-004` reports exact ineligibility reasons. |
| `cocktailExists(nonexistentUuid)` or `getMediaEligibility(nonexistentUuid)` | Returns `false` / `null` without throwing. |

## Verification

- Story prerequisites: `STR-003`, `STR-018`.
- Verified by `VER-004` (`home-bar-app:tests/catalog/makeable-and-brand-search.test.ts`, Cases `T5`–`T9`, and `home-bar-app:tests/catalog/projections.integration.test.ts`, Cases `T10`–`T11`) executed via `npm run test -- tests/catalog/makeable-and-brand-search.test.ts` and `npm run test:integration -- tests/catalog/projections.integration.test.ts` in `home-bar-app`.
