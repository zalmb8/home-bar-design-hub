---
id: DOM-004
type: dom
title: "Canonical Ingredient, Stocked Bottle, and Makeable State"
altitude: logical
status: approved
owner: "@zalmb8"
updated: 2026-12-19
links:
  parent: [CMP-002]
  governed_by: [NFR-003, NFR-004, ADR-001, ADR-004]
---

# DOM-004: Canonical Ingredient, Stocked Bottle, and Makeable State

## Overview

Owns the bar's normalized ingredient taxonomy (**Canonical Ingredient**), specific brand/bottle records (**Stocked Bottle**), binary **On-Hand Inventory** state, and the authoritative **Makeable** derivation function (`CMP-002`). All persisted records live in PostgreSQL 16+ via Drizzle ORM (`ADR-001`) and serialize cleanly into portable JSON exports (`NFR-004`).

This model enforces `conceptual-domain.md` Rules 1 and 2 without possibility of parent/child stock contradiction: a Canonical Ingredient's availability is toggled directly when it has `0` Stocked Bottles, strictly derived from its Stocked Bottles whenever `>= 1` exist, and reverted conservatively to direct `Out of Stock` if its last unpinned Stocked Bottle is deleted.

## Logical Attributes

### Canonical Ingredient (`canonical_ingredients`)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUIDv7 | Yes | Immutable primary identifier (`ADR-004`) |
| `name` | String (`1–100`) | Yes | Trimmed non-empty (e.g., `"Vodka"`, `"Green Chartreuse"`, `"Angostura Bitters"`); unique case-insensitively (`UNIQUE (LOWER(TRIM(name)))`); `pg_trgm` GIN-indexed |
| `category` | Enum | Yes | One of: `spirit`, `liqueur`, `fortified_wine`, `mixer`, `juice`, `syrup`, `bitters`, `garnish`, `other` |
| `directInStock` | Boolean | Yes | Default `false`; authoritative **only** when the ingredient has `0` Stocked Bottles. Forced to `false` when the first Stocked Bottle is added and when the last Stocked Bottle is deleted (`conceptual-domain.md` Rule 2) |
| `createdAt` | Timestamp (UTC) | Yes | Immutable creation timestamp (`TIMESTAMPTZ`) |
| `updatedAt` | Timestamp (UTC) | Yes | Updated on ingredient rename, category change, direct stock toggle, or child bottle mutation (`TIMESTAMPTZ`) |

*Derived Canonical Ingredient Projections (computed on read, never stored redundantly):*

- `bottleCount`: `INTEGER` — count of child `stocked_bottles` rows for this ingredient.
- `inStockBottleCount`: `INTEGER` — count of child `stocked_bottles` rows with `in_stock = true`.
- `stockMode`: Enum — `"direct"` when `bottleCount == 0`; `"bottle_derived"` when `bottleCount >= 1`.
- `effectiveInStock`: Boolean — `directInStock` when `bottleCount == 0`; `inStockBottleCount >= 1` when `bottleCount >= 1`.

### Stocked Bottle (`stocked_bottles`)

| Attribute | Logical Type | Required | Constraints / Notes |
| :--- | :--- | :--- | :--- |
| `id` | UUIDv7 | Yes | Immutable primary identifier |
| `ingredientId` | UUIDv7 | Yes | Immutable after creation; FK → `canonical_ingredients.id` (`ON DELETE RESTRICT`); composite unique key `UNIQUE (id, ingredient_id)` supports `DOM-003` `RecipeItem` pinned-bottle FK |
| `brandName` | String (`1–120`) | Yes | Trimmed non-empty specific brand/expression (e.g., `"Grey Goose"`, `"Tito's"`, `"Empress 1908 Gin"`); unique case-insensitively within parent (`UNIQUE (ingredient_id, LOWER(TRIM(brand_name)))`); `pg_trgm` GIN-indexed |
| `inStock` | Boolean | Yes | Default `true` on creation unless caller specifies `false`; binary `In Stock` / `Out of Stock` flag |
| `note` | String (`1–200`) | No | Nullable short preference, base-grain, tasting, or allergen cue (e.g., `"wheat-based"`, `"corn-based"`, `"smoky"`) |
| `createdAt` | Timestamp (UTC) | Yes | Immutable creation timestamp (`TIMESTAMPTZ`) |
| `updatedAt` | Timestamp (UTC) | Yes | Updated on brand edit, note edit, or stock toggle (`TIMESTAMPTZ`) |

## Relationships & Cardinality

- `CanonicalIngredient` **1 : 0..N** `StockedBottle` — Each Stocked Bottle belongs to exactly one immutable Canonical Ingredient (`ON DELETE RESTRICT`).
- `CanonicalIngredient` **1 : 0..N** `RecipeItem` (`DOM-003`) — Referenced by Cocktail recipes (`ON DELETE RESTRICT`, preventing silent deletion of an ingredient still used by any Cocktail).
- `StockedBottle` **1 : 0..N** `RecipeItem` (`DOM-003`) — Optionally pinned by Recipe Items belonging to the same Canonical Ingredient (`ON DELETE RESTRICT`, preventing silent deletion of a pinned bottle).

## Business Invariants

1. **No Contradictory Parent/Child Stock State (`conceptual-domain.md` Rule 2):** When `bottleCount >= 1`, `CanonicalIngredient.effectiveInStock` is strictly derived as `EXISTS (SELECT 1 FROM stocked_bottles WHERE ingredient_id = I.id AND in_stock = true)`. Direct stock toggles (`PUT /api/v1/ingredients/{ingredientId}/stock` or `PATCH` supplying `inStock`) are **rejected** (`422 VALIDATION_ERROR`) while `bottleCount >= 1` (whereas `PATCH` `name` and `category` edits remain permitted regardless of `bottleCount`).
2. **Last-Bottle Deletion Conservative Revert (`conceptual-domain.md` Rule 2):** Deleting a Stocked Bottle acquires `SELECT id FROM canonical_ingredients WHERE id = $1 FOR UPDATE` inside a single PostgreSQL transaction, verifies the bottle is not pinned by any `RecipeItem`, deletes the bottle, and if the remaining `bottleCount` drops to `0`, atomically sets `canonical_ingredients.direct_in_stock = false` (`DirectOutOfStock`) so the ingredient never remains silently `In Stock` with zero bottles on hand.
3. **Immutable Bottle Parentage:** `StockedBottle.ingredientId` cannot be reassigned in place after creation, guaranteeing `RecipeItem`'s `(pinned_bottle_id, ingredient_id)` invariant can never be violated by a reparenting mutation.
4. **Referential Deletion Protection (`FLW-001`, `FLW-005`):**
   - A `CanonicalIngredient` cannot be deleted while referenced by any `RecipeItem` OR while it still owns child `StockedBottle` rows (`409 REFERENCE_CONFLICT`, listing referencing Cocktails and bottle count).
   - A `StockedBottle` cannot be deleted while pinned by any `RecipeItem` (`409 REFERENCE_CONFLICT`, listing referencing Cocktails). Unpinned bottles may be deleted freely by Co-Hosts or `write`+ API Clients.
5. **Authoritative On-Read Makeable Computation (`conceptual-domain.md` Rule 1):** `isMakeable` is never stored as a mutable denormalized flag that can drift from On-Hand Inventory. It is computed deterministically from authoritative `recipe_items`, `canonical_ingredients`, and `stocked_bottles` rows inside the read query:

   ```text
   effectiveInStock(I) :=
     IF COUNT(b IN stocked_bottles WHERE b.ingredientId = I.id) == 0 THEN
       I.directInStock
     ELSE
       EXISTS(b IN stocked_bottles WHERE b.ingredientId = I.id AND b.inStock = true)

   itemSatisfied(r) :=
     IF r.isRequired == false THEN
       true
     ELSE IF r.pinnedBottleId != null THEN
       stocked_bottles[r.pinnedBottleId].inStock == true
     ELSE
       effectiveInStock(canonical_ingredients[r.ingredientId]) == true

   isMakeable(C) :=
     COUNT(r IN recipe_items WHERE r.cocktailId = C.id) >= 1
     AND FORALL r IN recipe_items(C): itemSatisfied(r)
   ```

6. **Optional Recipe Items Never Disqualify Makeable:** A Recipe Item with `isRequired = false` (such as an optional garnish) evaluates `itemSatisfied(r) = true` regardless of whether its Canonical Ingredient or pinned Stocked Bottle is `In Stock` or `Out of Stock`.
7. **Immediate Visibility & Promotion Mode Freshness (`NFR-003`):** Because `isMakeable` and `effectiveInStock` are evaluated live against PostgreSQL, every committed stock toggle or bottle mutation takes effect immediately on the next Catalog Viewer load (`FLW-002`) and reaches paired Promotion Mode displays on their next `30s` conditional check-in (`<= 60s` per `NFR-003`, `ADR-004`).

## State Machine

### Canonical Ingredient Stock Mode

```mermaid
stateDiagram-v2
    [*] --> DirectOutOfStock : createIngredient(inStock=false)
    [*] --> DirectInStock : createIngredient(inStock=true)
    DirectOutOfStock --> DirectInStock : setDirectStock(true)
    DirectInStock --> DirectOutOfStock : setDirectStock(false)
    DirectOutOfStock --> BottleDerivedInStock : addFirstBottle(inStock=true)
    DirectInStock --> BottleDerivedInStock : addFirstBottle(inStock=true)
    DirectOutOfStock --> BottleDerivedOutOfStock : addFirstBottle(inStock=false)
    DirectInStock --> BottleDerivedOutOfStock : addFirstBottle(inStock=false)
    BottleDerivedOutOfStock --> BottleDerivedInStock : setBottleStock(true) / addBottle(inStock=true)
    BottleDerivedInStock --> BottleDerivedInStock : setBottleStock() / addBottle() / deleteBottle() [inStockBottleCount >= 1]
    BottleDerivedInStock --> BottleDerivedOutOfStock : setBottleStock(false) / deleteBottle() [bottles >= 1, inStock == 0]
    BottleDerivedOutOfStock --> BottleDerivedOutOfStock : addBottle(inStock=false) / deleteBottle() [bottles >= 1, inStock == 0]
    BottleDerivedInStock --> DirectOutOfStock : deleteLastBottle()
    BottleDerivedOutOfStock --> DirectOutOfStock : deleteLastBottle()
    DirectOutOfStock --> [*] : deleteIngredient()
    DirectInStock --> [*] : deleteIngredient()
```

### Stocked Bottle Availability

```mermaid
stateDiagram-v2
    [*] --> InStock : createBottle(inStock=true)
    [*] --> OutOfStock : createBottle(inStock=false)
    InStock --> OutOfStock : setBottleStock(false)
    OutOfStock --> InStock : setBottleStock(true)
    InStock --> [*] : deleteBottle() [unpinned]
    OutOfStock --> [*] : deleteBottle() [unpinned]
```

## Transition Rules

| From | To | Trigger | Guard Condition |
| :--- | :--- | :--- | :--- |
| `[*]` | `DirectOutOfStock` / `DirectInStock` | `createIngredient()` | Valid trimmed `name` (case-insensitively unique) and valid `category`; `directInStock` defaults to `false`. |
| `DirectOutOfStock` | `DirectInStock` | `setDirectStock(true)` | Lock parent `canonical_ingredients` row (`FOR UPDATE`); `bottleCount == 0`. |
| `DirectInStock` | `DirectOutOfStock` | `setDirectStock(false)` | Lock parent `canonical_ingredients` row (`FOR UPDATE`); `bottleCount == 0`. |
| `Direct*` | `BottleDerivedInStock` | `addFirstBottle(inStock=true)` | Lock parent `canonical_ingredients` row; `bottleCount == 0`; valid unique `brandName` under parent; insert bottle (`inStock = true`) and set `directInStock = false` atomically. |
| `Direct*` | `BottleDerivedOutOfStock` | `addFirstBottle(inStock=false)` | Lock parent `canonical_ingredients` row; `bottleCount == 0`; valid unique `brandName` under parent; insert bottle (`inStock = false`) and set `directInStock = false` atomically. |
| `BottleDerivedOutOfStock` | `BottleDerivedInStock` | `setBottleStock(true)` / `addBottle(inStock=true)` | Lock parent `canonical_ingredients` row (`FOR UPDATE`); after mutation `inStockBottleCount >= 1`. |
| `BottleDerivedInStock` | `BottleDerivedInStock` | `setBottleStock()` / `addBottle()` / `deleteBottle()` | Lock parent `canonical_ingredients` row (`FOR UPDATE`); deleted bottle (if any) is unpinned; after mutation `bottleCount >= 1` AND `inStockBottleCount >= 1`. |
| `BottleDerivedInStock` | `BottleDerivedOutOfStock` | `setBottleStock(false)` / `deleteBottle()` | Lock parent `canonical_ingredients` row (`FOR UPDATE`); deleted bottle (if any) is unpinned; remaining `bottleCount >= 1` AND `inStockBottleCount == 0`. |
| `BottleDerivedOutOfStock` | `BottleDerivedOutOfStock` | `addBottle(inStock=false)` / `deleteBottle()` | Lock parent `canonical_ingredients` row (`FOR UPDATE`); deleted bottle (if any) is unpinned; after mutation `bottleCount >= 1` AND `inStockBottleCount == 0`. |
| `BottleDerived*` | `DirectOutOfStock` | `deleteLastBottle()` | Lock parent `canonical_ingredients` row; target bottle is unpinned by all `RecipeItem`s; deleting it leaves `bottleCount == 0`; atomically set `canonical_ingredients.direct_in_stock = false` (`conceptual-domain.md` Rule 2). |
| `Direct*` | `[*]` | `deleteIngredient()` | Lock parent `canonical_ingredients` row; `bottleCount == 0` AND `0` `RecipeItem` rows reference `ingredientId`. |
| `StockedBottle.InStock` ↔ `OutOfStock` | `OutOfStock` / `InStock` | `setBottleStock(bool)` | Target bottle exists; updates `inStock` and `updatedAt` (and parent `updatedAt`), immediately recalculating parent `effectiveInStock` and affected Cocktails' `isMakeable`. |
| `StockedBottle.*` | `[*]` | `deleteBottle()` | Target bottle is referenced by `0` `RecipeItem.pinnedBottleId` rows; triggers `deleteLastBottle()` parent rule if last child. |
